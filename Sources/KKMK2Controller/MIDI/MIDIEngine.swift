import Foundation
import CoreMIDI
import Combine
import os

// MARK: - MIDI Models

public struct MIDIEndpointInfo: Identifiable, Hashable, Sendable {
    public let id: MIDIUniqueID
    public let endpointRef: MIDIEndpointRef
    public let name: String
    public let manufacturer: String

    public var isKompleteKontrolMK2: Bool {
        let lower = name.lowercased()
        let isKK = lower.contains("komplete kontrol") || lower.contains("kk mk2")
        // Exclude MCU/DAW control port so auto-connect prefers the keybed MIDI port
        let isDAWControl = lower.contains("daw")
        return isKK && !isDAWControl
    }

    public var isKompleteKontrolAny: Bool {
        name.lowercased().contains("komplete kontrol")
    }
}

public struct MIDINoteEvent: Sendable {
    public let isNoteOn: Bool
    public let channel: UInt8
    public let rawNote: UInt8
    public let outputNote: UInt8?   // nil if filtered out
    public let velocity: UInt8
    public let timestamp: MIDITimeStamp
}

// MARK: - Real-Time Protected MIDI State (Zero-Allocation Path)

private struct RealTimeMIDIState: @unchecked Sendable {
    static let tableSize = 16 * 128

    var quantizer: ScaleQuantizer = ScaleQuantizer(root: .c, scale: .major, mode: .nearest)
    var quantizeEnabled: Bool = true
    /// When false, hardware MIDI input is monitored for Light Guide / Tutorial without echoing back out
    /// to "KK MK2 Quantized Out" (prevents double-triggering when Kontakt/DAW already receives MK2 directly).
    var liveMIDIThruEnabled: Bool = true
    var virtualSource: MIDIEndpointRef = 0

    /// Maps `(channel * 128 + rawNote)` -> `-1` (inactive), `-2` (filtered out), or `0...127` (quantized output note).
    var activeNoteMap: [Int16] = [Int16](repeating: -1, count: tableSize)
    /// Reference count per `(channel * 128 + outputNote)` to prevent premature Note-Off when two raw keys quantize to one pitch.
    var outputRefCount: [UInt8] = [UInt8](repeating: 0, count: tableSize)

    @inline(__always)
    static func index(channel: UInt8, note: UInt8) -> Int {
        Int(channel & 0x0F) * 128 + Int(note & 0x7F)
    }
}

// MARK: - MIDIEngine

/// Real-time safe CoreMIDI engine:
/// - Auto-connects to Komplete Kontrol MK2 MIDI input (with manual port selector)
/// - Exposes Virtual MIDI Source "KK MK2 Quantized Out"
/// - Processes Note-On/Note-Off through ScaleQuantizer on CoreMIDI's real-time thread
///   with lock-protected, allocation-free active-note tracking so Note-Offs never hang
/// - Passes CC, Pitch Bend, Aftertouch, Sustain (CC64), Program Change, and SysEx untouched
public final class MIDIEngine: ObservableObject, @unchecked Sendable {

    public static let virtualOutName = "KK MK2 Quantized Out"

    @Published public private(set) var availableSources: [MIDIEndpointInfo] = []
    @Published public private(set) var selectedSourceID: MIDIUniqueID? = nil
    @Published public private(set) var connectedSourceName: String = "Not Connected"
    @Published public private(set) var virtualSourceActive: Bool = false
    @Published public private(set) var midiActivityCounter: UInt64 = 0
    @Published public private(set) var lastError: String? = nil

    /// Delivered asynchronously on the main queue for UI updates, Light Guide sync, and TutorialEngine.
    public var onNoteEvent: (@MainActor @Sendable (MIDINoteEvent) -> Void)?

    // CoreMIDI handles
    private var midiClient: MIDIClientRef = 0
    private var inputPort: MIDIPortRef = 0
    private var virtualSource: MIDIEndpointRef = 0
    private var connectedEndpoint: MIDIEndpointRef = 0

    // Real-time lock protecting note mapping & quantizer config
    private let rtLock = OSAllocatedUnfairLock(initialState: RealTimeMIDIState())

    // Track whether the user manually chose "None" so auto-connect doesn't fight them
    private var userManuallyDisconnected: Bool = false

    public init() {
        setupCoreMIDI()
        refreshSources(allowAutoConnect: true)
    }

    deinit {
        teardownCoreMIDI()
    }

    // MARK: - Configuration Updates (Main Thread -> RT Lock)

    public func updateQuantizer(_ quantizer: ScaleQuantizer, enabled: Bool) {
        rtLock.withLock { state in
            state.quantizer = quantizer
            state.quantizeEnabled = enabled
        }
    }

    public func setLiveMIDIThruEnabled(_ enabled: Bool) {
        let now = mach_absolute_time()
        let (vSrc, notesToRelease): (MIDIEndpointRef, [(channel: UInt8, note: UInt8)]) = rtLock.withLock { state in
            let wasEnabled = state.liveMIDIThruEnabled
            state.liveMIDIThruEnabled = enabled
            if wasEnabled && !enabled {
                var releaseList: [(channel: UInt8, note: UInt8)] = []
                for ch in 0..<16 {
                    for n in 0..<128 {
                        let idx = ch * 128 + n
                        if state.outputRefCount[idx] > 0 {
                            releaseList.append((UInt8(ch), UInt8(n)))
                            state.outputRefCount[idx] = 0
                        }
                        state.activeNoteMap[idx] = -1
                    }
                }
                return (state.virtualSource, releaseList)
            }
            return (state.virtualSource, [])
        }
        guard vSrc != 0 else { return }
        for item in notesToRelease {
            let word = Self.umpChannelVoice(status: 0x80 | item.channel, data1: item.note, data2: 0)
            Self.sendUMPWord(word, to: vSrc, timestamp: now)
        }
    }

    // MARK: - Source Selection & Discovery

    public func refreshSources(allowAutoConnect: Bool = false) {
        let count = MIDIGetNumberOfSources()
        var discovered: [MIDIEndpointInfo] = []
        discovered.reserveCapacity(count)

        for i in 0..<count {
            let endpoint = MIDIGetSource(i)
            guard endpoint != 0 else { continue }
            // Never list our own virtual output as an input source to avoid feedback loops
            if endpoint == virtualSource { continue }

            let name = Self.stringProperty(of: endpoint, key: kMIDIPropertyDisplayName)
                ?? Self.stringProperty(of: endpoint, key: kMIDIPropertyName)
                ?? "MIDI Source \(i + 1)"
            if name == Self.virtualOutName { continue }

            let manufacturer = Self.stringProperty(of: endpoint, key: kMIDIPropertyManufacturer) ?? ""
            let uid = Self.intProperty(of: endpoint, key: kMIDIPropertyUniqueID) ?? MIDIUniqueID(endpoint)

            discovered.append(MIDIEndpointInfo(
                id: uid,
                endpointRef: endpoint,
                name: name,
                manufacturer: manufacturer
            ))
        }

        let currentSelectedID = selectedSourceID

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.availableSources = discovered

            // Verify existing connection still exists
            if let currentID = currentSelectedID {
                if let match = discovered.first(where: { $0.id == currentID }) {
                    if match.endpointRef != self.connectedEndpoint {
                        self.connect(to: match)
                    }
                    return
                } else {
                    self.disconnectCurrentSource(manual: false)
                }
            }

            // Auto-connect to Komplete Kontrol MK2 if available and user hasn't manually disconnected
            if allowAutoConnect && !self.userManuallyDisconnected {
                if let mk2 = discovered.first(where: { $0.isKompleteKontrolMK2 })
                    ?? discovered.first(where: { $0.isKompleteKontrolAny }) {
                    self.connect(to: mk2)
                }
            }
        }
    }

    public func selectSource(id: MIDIUniqueID?) {
        guard let id else {
            disconnectCurrentSource(manual: true)
            return
        }
        userManuallyDisconnected = false
        if let info = availableSources.first(where: { $0.id == id }) {
            connect(to: info)
        }
    }

    private func connect(to source: MIDIEndpointInfo) {
        if connectedEndpoint != 0 {
            MIDIPortDisconnectSource(inputPort, connectedEndpoint)
            connectedEndpoint = 0
        }

        let status = MIDIPortConnectSource(inputPort, source.endpointRef, nil)
        if status == noErr {
            connectedEndpoint = source.endpointRef
            selectedSourceID = source.id
            connectedSourceName = source.name
            lastError = nil
        } else {
            selectedSourceID = nil
            connectedSourceName = "Connection Failed"
            lastError = "MIDIPortConnectSource error: \(status)"
        }
    }

    private func disconnectCurrentSource(manual: Bool) {
        if manual {
            userManuallyDisconnected = true
        }
        if connectedEndpoint != 0 {
            MIDIPortDisconnectSource(inputPort, connectedEndpoint)
            connectedEndpoint = 0
        }
        selectedSourceID = nil
        connectedSourceName = "Virtual Keyboard Only"
    }

    // MARK: - Virtual Keyboard Input Injection (Same Pipeline as Hardware MIDI)

    public func injectVirtualNoteOn(note: UInt8, velocity: UInt8 = 100, channel: UInt8 = 0) {
        let clampedNote = note & 0x7F
        let clampedVel = max(1, velocity & 0x7F)
        let ch = channel & 0x0F
        let now = mach_absolute_time()
        handleNoteOnRealTime(channel: ch, rawNote: clampedNote, velocity: clampedVel, timestamp: now, forceEmitToVirtualOut: true)
    }

    public func injectVirtualNoteOff(note: UInt8, velocity: UInt8 = 0, channel: UInt8 = 0) {
        let clampedNote = note & 0x7F
        let clampedVel = velocity & 0x7F
        let ch = channel & 0x0F
        let now = mach_absolute_time()
        handleNoteOffRealTime(channel: ch, rawNote: clampedNote, velocity: clampedVel, timestamp: now, forceEmitToVirtualOut: true)
    }

    /// Direct Tutorial Playback output to the Virtual MIDI Source ("KK MK2 Quantized Out"),
    /// bypassing Wait-Mode input callbacks to avoid feedback loops.
    public func emitPlaybackNoteOn(note: UInt8, velocity: UInt8 = 96, channel: UInt8 = 0) {
        let vSrc = rtLock.withLock { $0.virtualSource }
        guard vSrc != 0 else { return }
        let word = Self.umpChannelVoice(status: 0x90 | (channel & 0x0F), data1: note & 0x7F, data2: max(1, velocity & 0x7F))
        Self.sendUMPWord(word, to: vSrc, timestamp: mach_absolute_time())
    }

    public func emitPlaybackNoteOff(note: UInt8, channel: UInt8 = 0) {
        let vSrc = rtLock.withLock { $0.virtualSource }
        guard vSrc != 0 else { return }
        let word = Self.umpChannelVoice(status: 0x80 | (channel & 0x0F), data1: note & 0x7F, data2: 0)
        Self.sendUMPWord(word, to: vSrc, timestamp: mach_absolute_time())
    }

    /// Panic: sends Note-Off for every tracked active output note + CC 123 (All Notes Off) on all channels.
    public func allNotesOff() {
        let now = mach_absolute_time()

        let (vSrc, notesToRelease): (MIDIEndpointRef, [(channel: UInt8, note: UInt8)]) = rtLock.withLock { state in
            var releaseList: [(channel: UInt8, note: UInt8)] = []
            for ch in 0..<16 {
                for n in 0..<128 {
                    let idx = ch * 128 + n
                    if state.outputRefCount[idx] > 0 {
                        releaseList.append((UInt8(ch), UInt8(n)))
                        state.outputRefCount[idx] = 0
                    }
                    state.activeNoteMap[idx] = -1
                }
            }
            return (state.virtualSource, releaseList)
        }

        guard vSrc != 0 else { return }

        for item in notesToRelease {
            let word = Self.umpChannelVoice(status: 0x80 | item.channel, data1: item.note, data2: 0)
            Self.sendUMPWord(word, to: vSrc, timestamp: now)
        }
        for ch: UInt8 in 0..<16 {
            // CC 123 = All Notes Off, CC 64 = Sustain Off
            let cc123 = Self.umpChannelVoice(status: 0xB0 | ch, data1: 123, data2: 0)
            let cc64 = Self.umpChannelVoice(status: 0xB0 | ch, data1: 64, data2: 0)
            Self.sendUMPWord(cc64, to: vSrc, timestamp: now)
            Self.sendUMPWord(cc123, to: vSrc, timestamp: now)
        }
    }

    // MARK: - CoreMIDI Setup & Teardown

    private func setupCoreMIDI() {
        let clientStatus = MIDIClientCreateWithBlock("KKMK2Controller.Client" as CFString, &midiClient) { [weak self] notificationPtr in
            let msgID = notificationPtr.pointee.messageID
            if msgID == .msgSetupChanged || msgID == .msgObjectAdded || msgID == .msgObjectRemoved {
                self?.refreshSources(allowAutoConnect: true)
            }
        }
        guard clientStatus == noErr else {
            lastError = "MIDIClientCreate failed (\(clientStatus))"
            return
        }

        // Virtual MIDI Source ("KK MK2 Quantized Out") using MIDI 1.0 UMP protocol (auto-bridged for all DAWs)
        let sourceStatus = MIDISourceCreateWithProtocol(
            midiClient,
            Self.virtualOutName as CFString,
            ._1_0,
            &virtualSource
        )
        if sourceStatus == noErr {
            rtLock.withLock { state in
                state.virtualSource = virtualSource
            }
            DispatchQueue.main.async { [weak self] in
                self?.virtualSourceActive = true
            }
        } else {
            lastError = "MIDISourceCreateWithProtocol failed (\(sourceStatus))"
        }

        // Real-Time MIDI Input Port
        let portStatus = MIDIInputPortCreateWithProtocol(
            midiClient,
            "KKMK2Controller.InputPort" as CFString,
            ._1_0,
            &inputPort
        ) { [weak self] eventListPtr, _ in
            self?.processIncomingEventList(eventListPtr)
        }
        if portStatus != noErr {
            lastError = "MIDIInputPortCreateWithProtocol failed (\(portStatus))"
        }
    }

    private func teardownCoreMIDI() {
        allNotesOff()
        if connectedEndpoint != 0 && inputPort != 0 {
            MIDIPortDisconnectSource(inputPort, connectedEndpoint)
        }
        if inputPort != 0 {
            MIDIPortDispose(inputPort)
            inputPort = 0
        }
        if virtualSource != 0 {
            MIDIEndpointDispose(virtualSource)
            virtualSource = 0
        }
        if midiClient != 0 {
            MIDIClientDispose(midiClient)
            midiClient = 0
        }
    }

    // MARK: - Real-Time MIDI Callback (CoreMIDI IO Thread — NO UI/Main-Thread Blocking!)

    private func processIncomingEventList(_ eventListPtr: UnsafePointer<MIDIEventList>) {
        let numPackets = Int(eventListPtr.pointee.numPackets)
        guard numPackets > 0 else { return }

        // Read virtualSource & thru flag once without holding lock across packet traversal
        let (vSrc, thruEnabled) = rtLock.withLock { ($0.virtualSource, $0.liveMIDIThruEnabled) }

        withUnsafePointer(to: eventListPtr.pointee.packet) { firstPacketPtr in
            var packetPtr = firstPacketPtr
            for _ in 0..<numPackets {
                let timestamp = packetPtr.pointee.timeStamp
                let wordCount = Int(packetPtr.pointee.wordCount)

                withUnsafeBytes(of: packetPtr.pointee.words) { rawBuf in
                    let words = rawBuf.bindMemory(to: UInt32.self)
                    var i = 0
                    while i < wordCount {
                        let w0 = words[i]
                        let messageType = (w0 >> 28) & 0x0F
                        let msgWords = Self.umpWordCount(forMessageType: messageType)

                        if messageType == 0x2 {
                            // MIDI 1.0 Channel Voice message (single 32-bit UMP word)
                            let status = UInt8((w0 >> 16) & 0xFF)
                            let kind = status & 0xF0
                            let channel = status & 0x0F
                            let data1 = UInt8((w0 >> 8) & 0x7F)
                            let data2 = UInt8(w0 & 0x7F)

                            switch kind {
                            case 0x90:
                                if data2 > 0 {
                                    handleNoteOnRealTime(
                                        channel: channel,
                                        rawNote: data1,
                                        velocity: data2,
                                        timestamp: timestamp
                                    )
                                } else {
                                    // Note-On with velocity 0 is MIDI Note-Off
                                    handleNoteOffRealTime(
                                        channel: channel,
                                        rawNote: data1,
                                        velocity: 0,
                                        timestamp: timestamp
                                    )
                                }
                            case 0x80:
                                handleNoteOffRealTime(
                                    channel: channel,
                                    rawNote: data1,
                                    velocity: data2,
                                    timestamp: timestamp
                                )
                            default:
                                // CC (incl. Sustain CC64), Pitch Bend, Poly/Channel Aftertouch, Program Change:
                                // Pass through completely untouched when Live MIDI Thru is enabled.
                                if thruEnabled && vSrc != 0 {
                                    Self.sendUMPWord(w0, to: vSrc, timestamp: timestamp)
                                }
                            }
                        } else {
                            // System Common, System Real-Time, SysEx, etc.: pass through when Live MIDI Thru is enabled.
                            if thruEnabled && vSrc != 0 && i + msgWords <= wordCount {
                                Self.sendUMPWords(words, offset: i, count: msgWords, to: vSrc, timestamp: timestamp)
                            }
                        }

                        i += max(1, msgWords)
                    }
                }

                packetPtr = UnsafePointer(MIDIEventPacketNext(packetPtr))
            }
        }
    }

    private func handleNoteOnRealTime(
        channel: UInt8,
        rawNote: UInt8,
        velocity: UInt8,
        timestamp: MIDITimeStamp,
        forceEmitToVirtualOut: Bool = false
    ) {
        let (vSrc, shouldEmit, preemptiveOffNote, emitOnNote): (MIDIEndpointRef, Bool, UInt8?, UInt8?) = rtLock.withLock { state in
            let emitAllowed = forceEmitToVirtualOut || state.liveMIDIThruEnabled
            var preOff: UInt8? = nil
            var emitOn: UInt8? = nil
            let idx = RealTimeMIDIState.index(channel: channel, note: rawNote)

            // If this physical key already had an active mapped note, cleanly release it first
            let existing = state.activeNoteMap[idx]
            if existing >= 0 {
                let prevOut = UInt8(existing)
                let outIdx = RealTimeMIDIState.index(channel: channel, note: prevOut)
                if state.outputRefCount[outIdx] > 0 {
                    state.outputRefCount[outIdx] -= 1
                    if state.outputRefCount[outIdx] == 0 {
                        preOff = prevOut
                    }
                }
                state.activeNoteMap[idx] = -1
            }

            let quantized: UInt8?
            if state.quantizeEnabled {
                quantized = state.quantizer.quantize(note: rawNote)
            } else {
                quantized = rawNote
            }

            if let outNote = quantized {
                if emitAllowed {
                    state.activeNoteMap[idx] = Int16(outNote)
                    let outIdx = RealTimeMIDIState.index(channel: channel, note: outNote)
                    state.outputRefCount[outIdx] = state.outputRefCount[outIdx] &+ 1
                }
                emitOn = outNote
            } else {
                if emitAllowed {
                    state.activeNoteMap[idx] = -2
                }
                emitOn = nil
            }
            return (state.virtualSource, emitAllowed, preOff, emitOn)
        }

        if shouldEmit && vSrc != 0 {
            if let offNote = preemptiveOffNote {
                let offWord = Self.umpChannelVoice(status: 0x80 | channel, data1: offNote, data2: 0)
                Self.sendUMPWord(offWord, to: vSrc, timestamp: timestamp)
            }
            if let onNote = emitOnNote {
                let onWord = Self.umpChannelVoice(status: 0x90 | channel, data1: onNote, data2: velocity)
                Self.sendUMPWord(onWord, to: vSrc, timestamp: timestamp)
            }
        }

        let event = MIDINoteEvent(
            isNoteOn: true,
            channel: channel,
            rawNote: rawNote,
            outputNote: emitOnNote,
            velocity: velocity,
            timestamp: timestamp
        )
        notifyUIAsync(event)
    }

    private func handleNoteOffRealTime(
        channel: UInt8,
        rawNote: UInt8,
        velocity: UInt8,
        timestamp: MIDITimeStamp,
        forceEmitToVirtualOut: Bool = false
    ) {
        let (vSrc, shouldEmit, emitOffNote, mappedOutputForUI): (MIDIEndpointRef, Bool, UInt8?, UInt8?) = rtLock.withLock { state in
            let emitAllowed = forceEmitToVirtualOut || state.liveMIDIThruEnabled
            var emitOff: UInt8? = nil
            var mappedUI: UInt8? = nil
            let idx = RealTimeMIDIState.index(channel: channel, note: rawNote)
            let mapped = state.activeNoteMap[idx]
            state.activeNoteMap[idx] = -1

            if mapped >= 0 {
                let outNote = UInt8(mapped)
                mappedUI = outNote
                let outIdx = RealTimeMIDIState.index(channel: channel, note: outNote)
                if state.outputRefCount[outIdx] > 0 {
                    state.outputRefCount[outIdx] -= 1
                }
                if state.outputRefCount[outIdx] == 0 {
                    emitOff = outNote
                }
            } else if mapped == -2 {
                emitOff = nil
                mappedUI = nil
            } else {
                if !state.quantizeEnabled {
                    if emitAllowed {
                        emitOff = rawNote
                    }
                    mappedUI = rawNote
                }
            }
            return (state.virtualSource, emitAllowed || emitOff != nil, emitOff, mappedUI)
        }

        if shouldEmit && vSrc != 0, let offNote = emitOffNote {
            let offWord = Self.umpChannelVoice(status: 0x80 | channel, data1: offNote, data2: velocity)
            Self.sendUMPWord(offWord, to: vSrc, timestamp: timestamp)
        }

        let event = MIDINoteEvent(
            isNoteOn: false,
            channel: channel,
            rawNote: rawNote,
            outputNote: mappedOutputForUI,
            velocity: velocity,
            timestamp: timestamp
        )
        notifyUIAsync(event)
    }

    private func notifyUIAsync(_ event: MIDINoteEvent) {
        let handler = self.onNoteEvent
        DispatchQueue.main.async { [weak self] in
            self?.midiActivityCounter &+= 1
            handler?(event)
        }
    }

    // MARK: - UMP Helpers (Stack-Allocated, Zero Heap Allocation)

    @inline(__always)
    private static func umpChannelVoice(status: UInt8, data1: UInt8, data2: UInt8) -> UInt32 {
        (UInt32(0x2) << 28) | (UInt32(status) << 16) | (UInt32(data1 & 0x7F) << 8) | UInt32(data2 & 0x7F)
    }

    @inline(__always)
    private static func umpWordCount(forMessageType mt: UInt32) -> Int {
        switch mt {
        case 0x0, 0x1, 0x2, 0x6, 0x7: return 1
        case 0x3, 0x4, 0x8, 0x9, 0xA: return 2
        case 0xB, 0xC: return 3
        case 0x5, 0xD, 0xE, 0xF: return 4
        default: return 1
        }
    }

    private static func sendUMPWord(_ word: UInt32, to source: MIDIEndpointRef, timestamp: MIDITimeStamp) {
        var eventList = MIDIEventList()
        let packet = MIDIEventListInit(&eventList, ._1_0)
        var w = word
        MIDIEventListAdd(&eventList, MemoryLayout<MIDIEventList>.size, packet, timestamp, 1, &w)
        MIDIReceivedEventList(source, &eventList)
    }

    private static func sendUMPWords(
        _ buffer: UnsafeBufferPointer<UInt32>,
        offset: Int,
        count: Int,
        to source: MIDIEndpointRef,
        timestamp: MIDITimeStamp
    ) {
        guard count > 0, let base = buffer.baseAddress else { return }
        var eventList = MIDIEventList()
        let packet = MIDIEventListInit(&eventList, ._1_0)
        MIDIEventListAdd(&eventList, MemoryLayout<MIDIEventList>.size, packet, timestamp, count, base.advanced(by: offset))
        MIDIReceivedEventList(source, &eventList)
    }

    // MARK: - CoreMIDI Property Helpers

    private static func stringProperty(of object: MIDIObjectRef, key: CFString) -> String? {
        var param: Unmanaged<CFString>?
        let status = MIDIObjectGetStringProperty(object, key, &param)
        guard status == noErr, let cfStr = param?.takeRetainedValue() else { return nil }
        return cfStr as String
    }

    private static func intProperty(of object: MIDIObjectRef, key: CFString) -> Int32? {
        var value: Int32 = 0
        let status = MIDIObjectGetIntegerProperty(object, key, &value)
        guard status == noErr else { return nil }
        return value
    }
}
