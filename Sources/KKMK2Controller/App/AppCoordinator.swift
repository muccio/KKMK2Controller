import Foundation
import Combine
import SwiftUI

public enum AppMode: String, CaseIterable, Identifiable, Sendable {
    case scale = "Scale & Quantize"
    case tutorial = "MIDI Tutorial"

    public var id: String { rawValue }
}

@MainActor
public final class AppCoordinator: ObservableObject {

    public let hidController: KKHIDController
    public let midiEngine: MIDIEngine
    public let scaleEngine: ScaleEngine
    public let tutorialEngine: TutorialEngine
    public let audioSynth: PracticeAudioSynth

    @Published public var appMode: AppMode = .scale {
        didSet {
            if oldValue == .tutorial && appMode != .tutorial && tutorialEngine.isPlaying {
                tutorialEngine.pause()
            }
            // In Tutorial mode, default Live MIDI Thru OFF so Kontakt/DAWs listening directly to MK2
            // don't receive doubled notes from both MK2 hardware and "KK MK2 Quantized Out".
            if appMode == .tutorial {
                liveMIDIThruEnabled = false
            } else {
                liveMIDIThruEnabled = (scaleEngine.quantizeMode != .off)
            }
            ledsSuppressed = false
            syncMIDIEngineQuantizer()
            syncLightGuide()
        }
    }

    @Published public var liveMIDIThruEnabled: Bool = true {
        didSet {
            midiEngine.setLiveMIDIThruEnabled(liveMIDIThruEnabled)
        }
    }

    @Published public private(set) var pressedRawNotes: Set<UInt8> = []
    @Published public private(set) var activeOutputNotes: Set<UInt8> = []
    @Published public private(set) var latchedVirtualNotes: Set<UInt8> = []
    @Published public private(set) var lastNoteMonitorText: String = "Ready"
    @Published public private(set) var ledsSuppressed: Bool = false

    private var rawToOutputMap: [UInt8: UInt8] = [:]
    private var cancellables: Set<AnyCancellable> = []

    public init() {
        self.hidController = KKHIDController(defaultMockModel: .s61)
        self.midiEngine = MIDIEngine()
        self.scaleEngine = ScaleEngine()
        self.tutorialEngine = TutorialEngine()
        self.audioSynth = PracticeAudioSynth()
        self.audioSynth.isEnabled = false

        bindEngines()
        midiEngine.setLiveMIDIThruEnabled(liveMIDIThruEnabled)
        syncMIDIEngineQuantizer()
        syncLightGuide()
    }

    private func bindEngines() {
        hidController.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        midiEngine.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        scaleEngine.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        tutorialEngine.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        // Sync quantizer & Light Guide whenever scale parameters change
        Publishers.CombineLatest4(
            scaleEngine.$root,
            scaleEngine.$scale,
            scaleEngine.$quantizeMode,
            scaleEngine.$ledTheme
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _, _, _, _ in
            guard let self else { return }
            self.ledsSuppressed = false
            self.syncMIDIEngineQuantizer()
            self.syncLightGuide()
        }
        .store(in: &cancellables)

        // Re-sync Light Guide whenever active hardware/mock model changes
        Publishers.CombineLatest3(
            hidController.$hardwareModel,
            hidController.$mockModel,
            hidController.$forceMockMode
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _, _, _ in
            self?.syncLightGuide()
        }
        .store(in: &cancellables)

        // Tutorial visual state & playback callbacks
        tutorialEngine.onVisualStateChanged = { [weak self] in
            guard let self else { return }
            self.ledsSuppressed = false
            if self.appMode == .tutorial {
                self.syncLightGuide()
            }
        }

        tutorialEngine.onPlaybackNoteOn = { [weak self] note, velocity in
            guard let self else { return }
            self.midiEngine.emitPlaybackNoteOn(note: note, velocity: velocity)
            if self.tutorialEngine.audioPreviewEnabled {
                self.audioSynth.noteOn(note: note, velocity: velocity)
            }
        }

        tutorialEngine.onPlaybackNoteOff = { [weak self] note in
            guard let self else { return }
            self.midiEngine.emitPlaybackNoteOff(note: note)
            self.audioSynth.noteOff(note: note)
        }

        tutorialEngine.onPlaybackAllNotesOff = { [weak self] in
            self?.audioSynth.allNotesOff()
        }

        tutorialEngine.onAudioPreviewToggleChanged = { [weak self] enabled in
            self?.audioSynth.isEnabled = enabled
        }

        // CoreMIDI asynchronous note event callback (never blocks MIDI IO thread)
        midiEngine.onNoteEvent = { [weak self] event in
            self?.handleMIDINoteEvent(event)
        }
    }

    private func syncMIDIEngineQuantizer() {
        let quantizeEnabled = (appMode == .scale) && (scaleEngine.quantizeMode != .off)
        midiEngine.updateQuantizer(scaleEngine.quantizer, enabled: quantizeEnabled)
    }

    // MARK: - MIDI Event Handling (Main Actor UI + Tutorial Sync)

    private func handleMIDINoteEvent(_ event: MIDINoteEvent) {
        if event.isNoteOn {
            pressedRawNotes.insert(event.rawNote)
            if let outNote = event.outputNote {
                rawToOutputMap[event.rawNote] = outNote
                let rawName = NoteName.formatMIDINote(event.rawNote)
                let outName = NoteName.formatMIDINote(outNote)
                if outNote != event.rawNote {
                    lastNoteMonitorText = "\(rawName) → \(outName) (vel \(event.velocity))"
                } else {
                    lastNoteMonitorText = "\(rawName) (vel \(event.velocity))"
                }
            } else {
                rawToOutputMap.removeValue(forKey: event.rawNote)
                lastNoteMonitorText = "\(NoteName.formatMIDINote(event.rawNote)) (Filtered)"
            }
        } else {
            pressedRawNotes.remove(event.rawNote)
            rawToOutputMap.removeValue(forKey: event.rawNote)
        }

        activeOutputNotes = Set(rawToOutputMap.values)

        if appMode == .tutorial {
            tutorialEngine.handleMIDIInput(isNoteOn: event.isNoteOn, rawNote: event.rawNote)
        } else if !ledsSuppressed {
            syncLightGuide()
        }
    }

    // MARK: - Virtual Keyboard Interaction

    public func virtualKeyDown(_ note: UInt8) {
        midiEngine.injectVirtualNoteOn(note: note, velocity: 100, channel: 0)
    }

    public func virtualKeyUp(_ note: UInt8) {
        midiEngine.injectVirtualNoteOff(note: note, velocity: 0, channel: 0)
    }

    public func toggleVirtualKeyLatch(_ note: UInt8) {
        if latchedVirtualNotes.contains(note) {
            latchedVirtualNotes.remove(note)
            virtualKeyUp(note)
        } else {
            latchedVirtualNotes.insert(note)
            virtualKeyDown(note)
        }
    }

    public func releaseAllLatchedVirtualNotes() {
        let notes = latchedVirtualNotes
        latchedVirtualNotes.removeAll()
        for note in notes {
            virtualKeyUp(note)
        }
    }

    // MARK: - Light Guide Orchestration

    public func syncLightGuide() {
        guard !ledsSuppressed else { return }
        let range = hidController.activeModel.midiNoteRange

        let ledMap: [UInt8: KKLEDState]
        switch appMode {
        case .scale:
            ledMap = scaleEngine.computeLEDMap(
                for: range,
                pressedRawNotes: pressedRawNotes,
                activeOutputNotes: activeOutputNotes
            )
        case .tutorial:
            ledMap = tutorialEngine.computeLEDMap(for: range)
        }

        hidController.setAllLEDs(ledMap)
        hidController.flush()
    }

    public func clearLEDs() {
        ledsSuppressed = true
        hidController.forceResetLEDs()
    }

    public func resetLEDs() {
        ledsSuppressed = true
        latchedVirtualNotes.removeAll()
        pressedRawNotes.removeAll()
        activeOutputNotes.removeAll()
        rawToOutputMap.removeAll()
        tutorialEngine.clearHeldNotes()
        hidController.forceResetLEDs()
        lastNoteMonitorText = "LED Reset"
    }

    public func restoreLEDs() {
        ledsSuppressed = false
        syncLightGuide()
    }

    public func panicAllNotesOff() {
        if tutorialEngine.isPlaying {
            tutorialEngine.pause()
        }
        latchedVirtualNotes.removeAll()
        pressedRawNotes.removeAll()
        activeOutputNotes.removeAll()
        rawToOutputMap.removeAll()
        tutorialEngine.clearHeldNotes()
        midiEngine.allNotesOff()
        audioSynth.allNotesOff()
        lastNoteMonitorText = "All Notes Off"
        syncLightGuide()
    }
}
