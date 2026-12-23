import Foundation
import IOKit
import IOKit.hid
import SwiftUI
import os

// MARK: - Komplete Kontrol MK2 Hardware Models

public enum KKModel: Int, CaseIterable, Identifiable, Codable, Sendable {
    case s49 = 0x1610
    case s61 = 0x1620
    case s88 = 0x1630

    public var id: Int { rawValue }

    public var productID: Int { rawValue }

    public var keyCount: Int {
        switch self {
        case .s49: return 49
        case .s61: return 61
        case .s88: return 88
        }
    }

    /// Base MIDI note for key index 0 (S49/S61 start at C2 = 36, S88 starts at A0 = 21).
    public var baseMIDINote: UInt8 {
        switch self {
        case .s49, .s61: return 36
        case .s88: return 21
        }
    }

    public var midiNoteRange: ClosedRange<UInt8> {
        let start = baseMIDINote
        let end = UInt8(Int(baseMIDINote) + keyCount - 1)
        return start...end
    }

    public var displayName: String {
        switch self {
        case .s49: return "Komplete Kontrol S49 MK2"
        case .s61: return "Komplete Kontrol S61 MK2"
        case .s88: return "Komplete Kontrol S88 MK2"
        }
    }

    public var shortName: String {
        switch self {
        case .s49: return "S49 MK2"
        case .s61: return "S61 MK2"
        case .s88: return "S88 MK2"
        }
    }

    public func keyIndex(for midiNote: UInt8) -> Int? {
        let idx = Int(midiNote) - Int(baseMIDINote)
        guard idx >= 0 && idx < keyCount else { return nil }
        return idx
    }

    public func midiNote(forKeyIndex index: Int) -> UInt8? {
        guard index >= 0 && index < keyCount else { return nil }
        return UInt8(Int(baseMIDINote) + index)
    }
}

// MARK: - NI MK2 Light Guide Color Palette & Brightness

/// Native Instruments Komplete Kontrol MK2 16-color palette (plus White at hardware index 17).
/// Each Light Guide key byte encodes `(colorIndex << 2) | brightness` (or `0x00` when off).
public enum KKColor: UInt8, CaseIterable, Identifiable, Codable, Sendable {
    case red = 1
    case orange = 2
    case lightOrange = 3
    case warmYellow = 4
    case yellow = 5
    case lime = 6
    case green = 7
    case mint = 8
    case cyan = 9
    case turquoise = 10
    case blue = 11
    case plum = 12
    case violet = 13
    case purple = 14
    case magenta = 15
    case fuchsia = 16
    case white = 17

    public var id: UInt8 { rawValue }

    public var displayName: String {
        switch self {
        case .red: return "Red"
        case .orange: return "Orange"
        case .lightOrange: return "Light Orange"
        case .warmYellow: return "Warm Yellow"
        case .yellow: return "Yellow"
        case .lime: return "Lime"
        case .green: return "Green"
        case .mint: return "Mint"
        case .cyan: return "Cyan"
        case .turquoise: return "Turquoise"
        case .blue: return "Blue"
        case .plum: return "Plum"
        case .violet: return "Violet"
        case .purple: return "Purple"
        case .magenta: return "Magenta"
        case .fuchsia: return "Fuchsia"
        case .white: return "White"
        }
    }

    /// Calibrated SwiftUI color for on-screen Light Guide mirroring.
    public var swiftUIColor: Color {
        switch self {
        case .red: return Color(red: 1.00, green: 0.18, blue: 0.18)
        case .orange: return Color(red: 1.00, green: 0.45, blue: 0.08)
        case .lightOrange: return Color(red: 1.00, green: 0.65, blue: 0.15)
        case .warmYellow: return Color(red: 1.00, green: 0.82, blue: 0.18)
        case .yellow: return Color(red: 0.96, green: 0.96, blue: 0.22)
        case .lime: return Color(red: 0.62, green: 0.96, blue: 0.18)
        case .green: return Color(red: 0.14, green: 0.92, blue: 0.34)
        case .mint: return Color(red: 0.18, green: 0.96, blue: 0.68)
        case .cyan: return Color(red: 0.12, green: 0.88, blue: 0.98)
        case .turquoise: return Color(red: 0.14, green: 0.68, blue: 1.00)
        case .blue: return Color(red: 0.22, green: 0.44, blue: 1.00)
        case .plum: return Color(red: 0.46, green: 0.30, blue: 1.00)
        case .violet: return Color(red: 0.68, green: 0.28, blue: 1.00)
        case .purple: return Color(red: 0.84, green: 0.24, blue: 0.96)
        case .magenta: return Color(red: 0.98, green: 0.22, blue: 0.72)
        case .fuchsia: return Color(red: 1.00, green: 0.18, blue: 0.46)
        case .white: return Color(red: 0.96, green: 0.98, blue: 1.00)
        }
    }
}

public enum KKBrightness: UInt8, CaseIterable, Identifiable, Codable, Sendable {
    case off = 0
    case dim = 1
    case medium = 2
    case bright = 3

    public var id: UInt8 { rawValue }

    public var displayName: String {
        switch self {
        case .off: return "Off"
        case .dim: return "Dim"
        case .medium: return "Medium"
        case .bright: return "Bright"
        }
    }

    public var uiOpacity: Double {
        switch self {
        case .off: return 0.0
        case .dim: return 0.35
        case .medium: return 0.70
        case .bright: return 1.0
        }
    }
}

public struct KKLEDState: Equatable, Hashable, Codable, Sendable {
    public var color: KKColor
    public var brightness: KKBrightness

    public static let off = KKLEDState(color: .blue, brightness: .off)

    public init(color: KKColor, brightness: KKBrightness) {
        self.color = color
        self.brightness = brightness
    }

    /// Encodes per-key Light Guide byte as `(colorIndex << 2) | brightness` (0x00 when off).
    public var encodedByte: UInt8 {
        guard brightness != .off else { return 0x00 }
        return (color.rawValue << 2) | brightness.rawValue
    }
}

// MARK: - Hardware Connection Status

public enum KKHIDConnectionState: Equatable, Sendable {
    case connected(KKModel)
    case mockMode(KKModel)
    case error(String)

    public var isHardwareConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    public var badgeText: String {
        switch self {
        case .connected(let model): return "USB HID: \(model.shortName)"
        case .mockMode(let model): return "Mock Mode (\(model.shortName))"
        case .error(let msg): return "HID Error: \(msg)"
        }
    }
}

// MARK: - KKHIDController

/// Manages USB HID communication with Native Instruments Komplete Kontrol MK2 keyboards
/// (S49 / S61 / S88), including Light Guide output report 0x81 (249-byte payload) throttled to ~60Hz,
/// and provides a full MockHIDMode fallback when hardware is disconnected.
public final class KKHIDController: ObservableObject, @unchecked Sendable {

    // NI USB Identifiers & Light Guide Protocol Constants
    public static let vendorID: Int = 0x17CC
    public static let lightGuideReportID: UInt8 = 0x81
    public static let lightGuidePayloadLength: Int = 249
    public static let maxFlushHz: Double = 60.0
    private static let minFlushInterval: TimeInterval = 1.0 / maxFlushHz

    // Published UI state (always updated on MainActor)
    @Published public private(set) var connectionState: KKHIDConnectionState = .mockMode(.s61)
    @Published public private(set) var hardwareModel: KKModel? = nil
    @Published public var mockModel: KKModel = .s61 {
        didSet {
            syncActiveModelOnHIDQueue()
            updatePublishedConnectionState()
        }
    }
    @Published public var forceMockMode: Bool = false {
        didSet {
            syncActiveModelOnHIDQueue()
            updatePublishedConnectionState()
        }
    }
    @Published public private(set) var ledStates: [UInt8: KKLEDState] = [:]
    @Published public private(set) var lastHIDError: String? = nil
    @Published public private(set) var framesSentCount: UInt64 = 0

    /// Currently active keyboard model (physical hardware when connected & not forced mock, otherwise `mockModel`).
    public var activeModel: KKModel {
        if !forceMockMode, let hw = hardwareModel {
            return hw
        }
        return mockModel
    }

    // Internal IOKit & Threading State (accessed exclusively on `hidQueue` or via `stateLock`)
    private let hidQueue = DispatchQueue(label: "com.kkmk2.hid.controller", qos: .userInteractive)
    private var hidManager: IOHIDManager?
    private var matchedDevices: [(device: IOHIDDevice, model: KKModel, maxOutReport: Int)] = []
    private var activeDevice: IOHIDDevice?
    private var activeModelSnapshot: KKModel = .s61
    private var isMockSnapshot: Bool = true

    /// Canonical 249-byte Light Guide payload (indices 0..keyCount-1 represent keys from baseMIDINote).
    private var payloadBuffer = [UInt8](repeating: 0x00, count: KKHIDController.lightGuidePayloadLength)
    /// Logical per-MIDI-note LED state mirror for SwiftUI VirtualKeyboardView.
    private var internalLEDStates: [UInt8: KKLEDState] = [:]

    private var isDirty: Bool = false
    private var lastFlushTime: CFAbsoluteTime = 0
    private var pendingFlushWorkItem: DispatchWorkItem?

    public init(defaultMockModel: KKModel = .s61) {
        self.mockModel = defaultMockModel
        self.activeModelSnapshot = defaultMockModel
        self.connectionState = .mockMode(defaultMockModel)
        startHIDManager()
    }

    deinit {
        stopHIDManager()
    }

    // MARK: - Public Light Guide API

    /// Set a single key LED by MIDI note number. Call `flush()` to transmit to hardware.
    public func setKeyLED(midiNote: UInt8, color: KKColor, brightness: KKBrightness) {
        let state = KKLEDState(color: color, brightness: brightness)
        hidQueue.async { [weak self] in
            guard let self else { return }
            self.applyKeyLEDLocked(midiNote: midiNote, state: state)
        }
    }

    /// Replace the entire Light Guide map (unlisted keys are turned off). Call `flush()` to transmit.
    public func setAllLEDs(_ map: [UInt8: KKLEDState]) {
        hidQueue.async { [weak self] in
            guard let self else { return }
            _ = self.payloadBuffer.withUnsafeMutableBytes { raw in
                raw.initializeMemory(as: UInt8.self, repeating: 0x00)
            }
            self.internalLEDStates.removeAll(keepingCapacity: true)

            let model = self.activeModelSnapshot
            for (note, state) in map {
                guard let idx = model.keyIndex(for: note), idx < Self.lightGuidePayloadLength else { continue }
                let byte = state.encodedByte
                self.payloadBuffer[idx] = byte
                if byte != 0x00 {
                    self.internalLEDStates[note] = state
                }
            }
            self.isDirty = true
        }
    }

    /// Clear all Light Guide LEDs to off. Call `flush()` to transmit (or auto-flushes immediately).
    public func clearLEDs() {
        hidQueue.async { [weak self] in
            guard let self else { return }
            _ = self.payloadBuffer.withUnsafeMutableBytes { raw in
                raw.initializeMemory(as: UInt8.self, repeating: 0x00)
            }
            self.internalLEDStates.removeAll(keepingCapacity: true)
            self.isDirty = true
            self.scheduleOrSendFlushLocked()
        }
    }

    /// Hard hardware reset of the Light Guide: cancels pending throttled flushes, zeroes all 249 LED bytes,
    /// re-sends the 0xA0 init handshake, and immediately transmits a blank 0x81 report to extinguish all keys.
    public func forceResetLEDs() {
        hidQueue.async { [weak self] in
            guard let self else { return }
            self.pendingFlushWorkItem?.cancel()
            self.pendingFlushWorkItem = nil
            _ = self.payloadBuffer.withUnsafeMutableBytes { raw in
                raw.initializeMemory(as: UInt8.self, repeating: 0x00)
            }
            self.internalLEDStates.removeAll(keepingCapacity: true)
            self.isDirty = true
            if !self.isMockSnapshot, let dev = self.activeDevice {
                let initReport: [UInt8] = [0xA0, 0x00, 0x00]
                _ = initReport.withUnsafeBufferPointer { ptr in
                    IOHIDDeviceSetReport(dev, kIOHIDReportTypeOutput, CFIndex(0xA0), ptr.baseAddress!, initReport.count)
                }
            }
            self.performFlushLocked(timestamp: CFAbsoluteTimeGetCurrent())
        }
    }

    /// Synchronous best-effort LED wipe for clean app termination.
    public func clearLEDsSynchronously() {
        hidQueue.sync {
            pendingFlushWorkItem?.cancel()
            pendingFlushWorkItem = nil
            _ = payloadBuffer.withUnsafeMutableBytes { raw in
                raw.initializeMemory(as: UInt8.self, repeating: 0x00)
            }
            internalLEDStates.removeAll(keepingCapacity: true)
            if !isMockSnapshot, let device = activeDevice {
                var report = [UInt8](repeating: 0x00, count: Self.lightGuidePayloadLength + 1)
                report[0] = Self.lightGuideReportID
                _ = report.withUnsafeBufferPointer { ptr in
                    IOHIDDeviceSetReport(
                        device,
                        kIOHIDReportTypeOutput,
                        CFIndex(Self.lightGuideReportID),
                        ptr.baseAddress!,
                        report.count
                    )
                }
            }
        }
    }

    /// Flush buffered LED changes to the USB HID device (and UI mirror), throttled to ~60Hz max.
    public func flush() {
        hidQueue.async { [weak self] in
            guard let self else { return }
            self.scheduleOrSendFlushLocked()
        }
    }

    // MARK: - Internal Buffer & Throttled Flush (hidQueue only)

    private func applyKeyLEDLocked(midiNote: UInt8, state: KKLEDState) {
        let model = activeModelSnapshot
        guard let idx = model.keyIndex(for: midiNote), idx < Self.lightGuidePayloadLength else {
            return
        }
        let encoded = state.encodedByte
        if payloadBuffer[idx] != encoded {
            payloadBuffer[idx] = encoded
            isDirty = true
        }
        if encoded == 0x00 {
            internalLEDStates.removeValue(forKey: midiNote)
        } else {
            internalLEDStates[midiNote] = state
        }
    }

    private func scheduleOrSendFlushLocked() {
        let now = CFAbsoluteTimeGetCurrent()
        let elapsed = now - lastFlushTime

        if elapsed >= Self.minFlushInterval {
            pendingFlushWorkItem?.cancel()
            pendingFlushWorkItem = nil
            performFlushLocked(timestamp: now)
        } else if pendingFlushWorkItem == nil {
            let delay = max(0.001, Self.minFlushInterval - elapsed)
            let item = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.pendingFlushWorkItem = nil
                self.performFlushLocked(timestamp: CFAbsoluteTimeGetCurrent())
            }
            pendingFlushWorkItem = item
            hidQueue.asyncAfter(deadline: .now() + delay, execute: item)
        }
    }

    private func performFlushLocked(timestamp: CFAbsoluteTime) {
        guard isDirty else { return }
        isDirty = false
        lastFlushTime = timestamp

        let uiSnapshot = internalLEDStates
        var hidErrorMsg: String? = nil
        var sentToHardware = false

        if !isMockSnapshot, let device = activeDevice {
            // Construct Report ID 0x81 + 249-byte payload = 250 bytes total.
            var report = [UInt8](repeating: 0x00, count: Self.lightGuidePayloadLength + 1)
            report[0] = Self.lightGuideReportID
            report.replaceSubrange(1...Self.lightGuidePayloadLength, with: payloadBuffer)

            let result = report.withUnsafeBufferPointer { ptr -> IOReturn in
                guard let base = ptr.baseAddress else { return kIOReturnBadArgument }
                return IOHIDDeviceSetReport(
                    device,
                    kIOHIDReportTypeOutput,
                    CFIndex(Self.lightGuideReportID),
                    base,
                    report.count
                )
            }

            if result == kIOReturnSuccess {
                sentToHardware = true
            } else if result == kIOReturnExclusiveAccess {
                hidErrorMsg = "HID interface busy (stop NIHardwareAgent to unlock Light Guide)"
            } else {
                hidErrorMsg = String(format: "IOHIDDeviceSetReport failed (0x%08X)", UInt32(bitPattern: result))
            }
        }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.ledStates = uiSnapshot
            if sentToHardware {
                self.framesSentCount &+= 1
                self.lastHIDError = nil
            } else if let hidErrorMsg {
                self.lastHIDError = hidErrorMsg
            }
        }
    }

    // MARK: - IOHIDManager Lifecycle

    private func startHIDManager() {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        self.hidManager = manager

        // Match VID 0x17CC and MK2 PIDs: S49 (0x1610), S61 (0x1620), S88 (0x1630)
        let matchingDicts: [[String: Any]] = KKModel.allCases.map { model in
            [
                kIOHIDVendorIDKey as String: Self.vendorID,
                kIOHIDProductIDKey as String: model.productID
            ]
        }
        IOHIDManagerSetDeviceMatchingMultiple(manager, matchingDicts as CFArray)

        let context = Unmanaged.passUnretained(self).toOpaque()

        IOHIDManagerRegisterDeviceMatchingCallback(manager, { ctx, _, _, device in
            guard let ctx else { return }
            let controller = Unmanaged<KKHIDController>.fromOpaque(ctx).takeUnretainedValue()
            controller.handleDeviceConnected(device)
        }, context)

        IOHIDManagerRegisterDeviceRemovalCallback(manager, { ctx, _, _, device in
            guard let ctx else { return }
            let controller = Unmanaged<KKHIDController>.fromOpaque(ctx).takeUnretainedValue()
            controller.handleDeviceRemoved(device)
        }, context)

        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)

        let openResult = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        if openResult != kIOReturnSuccess {
            let msg: String
            if openResult == kIOReturnNotPermitted {
                msg = "USB HID access denied (check Input Monitoring / sandbox entitlements)"
            } else {
                msg = String(format: "IOHIDManagerOpen failed (0x%08X)", UInt32(bitPattern: openResult))
            }
            DispatchQueue.main.async { [weak self] in
                self?.lastHIDError = msg
            }
        }
    }

    private func stopHIDManager() {
        if let manager = hidManager {
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
            hidManager = nil
        }
    }

    private func handleDeviceConnected(_ device: IOHIDDevice) {
        guard let pidNumber = IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? NSNumber,
              let model = KKModel(rawValue: pidNumber.intValue) else {
            return
        }

        let maxOutReport = (IOHIDDeviceGetProperty(device, kIOHIDMaxOutputReportSizeKey as CFString) as? NSNumber)?.intValue ?? 0

        hidQueue.async { [weak self] in
            guard let self else { return }
            if !self.matchedDevices.contains(where: { $0.device === device }) {
                self.matchedDevices.append((device: device, model: model, maxOutReport: maxOutReport))
            }
            self.selectBestDeviceLocked()
        }
    }

    private func handleDeviceRemoved(_ device: IOHIDDevice) {
        hidQueue.async { [weak self] in
            guard let self else { return }
            self.matchedDevices.removeAll { $0.device === device }
            self.selectBestDeviceLocked()
        }
    }

    /// MK2 exposes multiple USB HID interfaces; prefer the NHL/Light Guide interface
    /// whose max output report size supports the 249-byte Light Guide report.
    private func selectBestDeviceLocked() {
        let best = matchedDevices.max { lhs, rhs in
            let lhsValid = lhs.maxOutReport >= Self.lightGuidePayloadLength
            let rhsValid = rhs.maxOutReport >= Self.lightGuidePayloadLength
            if lhsValid != rhsValid { return !lhsValid && rhsValid }
            return lhs.maxOutReport < rhs.maxOutReport
        }

        activeDevice = best?.device
        let detectedModel = best?.model

        if detectedModel != nil {
            // Send minimal MK2 HID initialization handshake (Report ID 0xA0) if supported.
            if let dev = best?.device {
                let initReport: [UInt8] = [0xA0, 0x00, 0x00]
                _ = initReport.withUnsafeBufferPointer { ptr in
                    IOHIDDeviceSetReport(dev, kIOHIDReportTypeOutput, CFIndex(0xA0), ptr.baseAddress!, initReport.count)
                }
            }
            isDirty = true
            scheduleOrSendFlushLocked()
        }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.hardwareModel = detectedModel
            if detectedModel != nil {
                self.lastHIDError = nil
            }
            self.syncActiveModelOnHIDQueue()
            self.updatePublishedConnectionState()
        }
    }

    private func syncActiveModelOnHIDQueue() {
        let model = activeModel
        let mock = forceMockMode || (hardwareModel == nil)
        hidQueue.async { [weak self] in
            guard let self else { return }
            self.activeModelSnapshot = model
            self.isMockSnapshot = mock
            self.isDirty = true
            self.scheduleOrSendFlushLocked()
        }
    }

    private func updatePublishedConnectionState() {
        if !forceMockMode, let hw = hardwareModel {
            connectionState = .connected(hw)
        } else {
            connectionState = .mockMode(mockModel)
        }
    }
}
