import Foundation
import AppKit
import UniformTypeIdentifiers
import Combine

// MARK: - Practice Mode

public enum TutorialPracticeMode: String, CaseIterable, Identifiable, Sendable {
    case wait = "Attesa (Wait)"
    case playback = "Riproduzione"

    public var id: String { rawValue }
}

// MARK: - Tutorial Step & Track Choice

public struct TutorialStep: Identifiable, Equatable, Sendable {
    public let id: Int
    public let index: Int
    /// Expected MIDI note numbers (before octave transpose).
    public let notes: Set<UInt8>
    /// Full paired notes (with duration & beats) belonging to this step.
    public let noteDetails: [SMFNote]
    public let tick: UInt64
    public let timestampMs: Double
    public let endMs: Double

    public func transposedNotes(octaveOffset: Int) -> Set<UInt8> {
        let semitones = octaveOffset * 12
        var result: Set<UInt8> = []
        result.reserveCapacity(notes.count)
        for n in notes {
            let shifted = Int(n) + semitones
            if shifted >= 0 && shifted <= 127 {
                result.insert(UInt8(shifted))
            }
        }
        return result
    }
}

public struct TutorialTrackOption: Identifiable, Hashable, Sendable {
    /// `-1` represents All Tracks merged; `>= 0` matches `SMFTrack.id`.
    public let id: Int
    public let label: String
    public let noteCount: Int
}

// MARK: - TutorialEngine (Wait-Mode + Timed Practice Playback)

@MainActor
public final class TutorialEngine: ObservableObject {

    public static let speedPresets: [Double] = [0.25, 0.5, 0.75, 1.0, 1.25]

    // Loaded song & track state
    @Published public private(set) var loadedFileName: String? = nil
    @Published public private(set) var song: SMFFile? = nil
    @Published public private(set) var trackOptions: [TutorialTrackOption] = []
    @Published public var selectedTrackID: Int = -1 {
        didSet {
            guard oldValue != selectedTrackID else { return }
            stopPlaybackInternal(resetPosition: false)
            rebuildSteps(resetProgress: true)
        }
    }

    // Grouping & performance settings
    @Published public var chordToleranceMs: Double = 30.0 {
        didSet {
            guard abs(oldValue - chordToleranceMs) > 0.001 else { return }
            stopPlaybackInternal(resetPosition: false)
            rebuildSteps(resetProgress: false)
        }
    }
    @Published public var transposeOctaves: Int = 0 {
        didSet {
            let clamped = max(-3, min(3, transposeOctaves))
            if transposeOctaves != clamped {
                transposeOctaves = clamped
                return
            }
            releaseAllPlaybackNotes()
            matchedNotes.removeAll()
            onVisualStateChanged?()
        }
    }
    @Published public var showNextStepPreview: Bool = true {
        didSet {
            onVisualStateChanged?()
        }
    }

    // Practice Playback State
    @Published public var practiceMode: TutorialPracticeMode = .wait {
        didSet {
            guard oldValue != practiceMode else { return }
            if practiceMode == .wait && isPlaying {
                pause()
            }
            matchedNotes.removeAll()
            onVisualStateChanged?()
        }
    }
    @Published public private(set) var isPlaying: Bool = false
    @Published public var playbackSpeed: Double = 1.0 {
        didSet {
            let clamped = max(0.25, min(1.5, playbackSpeed))
            if abs(playbackSpeed - clamped) > 0.0001 {
                playbackSpeed = clamped
            }
        }
    }
    @Published public var audioPreviewEnabled: Bool = false {
        didSet {
            onAudioPreviewToggleChanged?(audioPreviewEnabled)
        }
    }
    @Published public private(set) var playheadMs: Double = 0.0
    @Published public private(set) var totalDurationMs: Double = 0.0
    @Published public private(set) var activePlaybackNotes: Set<UInt8> = []

    // Parsed notes & step state machine
    @Published public private(set) var trackNotes: [SMFNote] = []
    /// Maps `SMFNote.id` -> `TutorialStep.index` for O(1) highlight lookup in Sheet Music & Piano Roll.
    @Published public private(set) var noteToStepIndex: [Int: Int] = [:]
    @Published public private(set) var steps: [TutorialStep] = []
    @Published public private(set) var currentStepIndex: Int = 0
    @Published public private(set) var matchedNotes: Set<UInt8> = []
    @Published public private(set) var heldNotes: Set<UInt8> = []
    @Published public private(set) var isCompleted: Bool = false
    @Published public private(set) var loadError: String? = nil

    // Callbacks wired by AppCoordinator
    public var onVisualStateChanged: (() -> Void)?
    public var onPlaybackNoteOn: ((UInt8, UInt8) -> Void)?
    public var onPlaybackNoteOff: ((UInt8) -> Void)?
    public var onPlaybackAllNotesOff: (() -> Void)?
    public var onAudioPreviewToggleChanged: ((Bool) -> Void)?

    // Internal Playback Scheduler
    private var playbackTimer: Timer?
    private var lastTickTimestamp: CFAbsoluteTime = 0
    private var nextNoteTriggerIndex: Int = 0
    private var activeScheduledEnds: [(note: UInt8, endMs: Double)] = []
    private var isFirstPlaybackFrame: Bool = false

    public init() {}

    deinit {
        playbackTimer?.invalidate()
    }

    // MARK: - Computed Helpers

    public var hasSong: Bool {
        !steps.isEmpty
    }

    public var currentStep: TutorialStep? {
        guard !isCompleted, currentStepIndex >= 0, currentStepIndex < steps.count else { return nil }
        return steps[currentStepIndex]
    }

    public var nextStep: TutorialStep? {
        guard !isCompleted, currentStepIndex + 1 < steps.count else { return nil }
        return steps[currentStepIndex + 1]
    }

    public var currentExpectedNotes: Set<UInt8> {
        currentStep?.transposedNotes(octaveOffset: transposeOctaves) ?? []
    }

    public var nextExpectedNotes: Set<UInt8> {
        nextStep?.transposedNotes(octaveOffset: transposeOctaves) ?? []
    }

    public var progressFraction: Double {
        guard !steps.isEmpty else { return 0 }
        if isCompleted { return 1.0 }
        if isPlaying && totalDurationMs > 0 {
            return min(1.0, max(0.0, playheadMs / totalDurationMs))
        }
        return Double(currentStepIndex) / Double(steps.count)
    }

    public var progressLabel: String {
        guard !steps.isEmpty else { return "Nessun MIDI caricato" }
        if isCompleted {
            return "Completato (\(steps.count) / \(steps.count))"
        }
        return "Step \(currentStepIndex + 1) / \(steps.count)"
    }

    public var formattedPlayheadTime: String {
        Self.formatTime(ms: playheadMs)
    }

    public var formattedTotalTime: String {
        Self.formatTime(ms: totalDurationMs)
    }

    public static func formatTime(ms: Double) -> String {
        let clamped = max(0, ms)
        let totalSeconds = Int(clamped / 1000.0)
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        let tenths = Int((clamped.truncatingRemainder(dividingBy: 1000.0)) / 100.0)
        return String(format: "%d:%02d.%d", minutes, seconds, tenths)
    }

    // MARK: - Loading MIDI Files

    public func openFilePanel() {
        let panel = NSOpenPanel()
        panel.title = "Open Standard MIDI File"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType.midi]

        if panel.runModal() == .OK, let url = panel.url {
            loadMIDIFile(from: url)
        }
    }

    public func loadMIDIFile(from url: URL) {
        do {
            let parsed = try SMFParser.parse(url: url)
            applyParsedSong(parsed, fileName: url.lastPathComponent)
        } catch {
            loadError = error.localizedDescription
        }
    }

    public func loadDemoSong() {
        do {
            let data = SMFParser.makeDemoSMFData()
            let parsed = try SMFParser.parse(data: data)
            applyParsedSong(parsed, fileName: "Demo — C Major Etude.mid")
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func applyParsedSong(_ parsed: SMFFile, fileName: String) {
        stopPlaybackInternal(resetPosition: true)
        loadError = nil
        song = parsed
        loadedFileName = fileName

        let playable = parsed.playableTracks
        var options: [TutorialTrackOption] = []
        let totalNotes = parsed.mergedNotes.count
        options.append(TutorialTrackOption(id: -1, label: "All Tracks (Merged)", noteCount: totalNotes))

        for track in playable {
            options.append(TutorialTrackOption(
                id: track.id,
                label: "\(track.name) (\(track.noteOnCount) notes)",
                noteCount: track.noteOnCount
            ))
        }
        trackOptions = options

        // Default to All Tracks when both hands exist so Grand Staff shows Treble + Bass together!
        if playable.count > 1 {
            selectedTrackID = -1
        } else if playable.count == 1 {
            selectedTrackID = playable[0].id
        } else {
            selectedTrackID = -1
        }
        rebuildSteps(resetProgress: true)
    }

    // MARK: - Step Grouping (Chord Tolerance)

    private func rebuildSteps(resetProgress: Bool) {
        guard let song else {
            trackNotes = []
            noteToStepIndex = [:]
            steps = []
            currentStepIndex = 0
            playheadMs = 0
            totalDurationMs = 0
            matchedNotes.removeAll()
            isCompleted = false
            onVisualStateChanged?()
            return
        }

        let notes: [SMFNote]
        if selectedTrackID == -1 {
            notes = song.mergedNotes
        } else if let track = song.tracks.first(where: { $0.id == selectedTrackID }) {
            notes = track.notes
        } else {
            notes = []
        }

        trackNotes = notes
        totalDurationMs = notes.map(\.endMs).max() ?? 0.0

        let (grouped, idMap) = Self.groupIntoSteps(notes: notes, chordToleranceMs: chordToleranceMs)
        steps = grouped
        noteToStepIndex = idMap

        if resetProgress || grouped.isEmpty {
            currentStepIndex = 0
            playheadMs = grouped.first?.timestampMs ?? 0.0
            isCompleted = false
        } else {
            currentStepIndex = min(currentStepIndex, max(0, grouped.count - 1))
            playheadMs = grouped[currentStepIndex].timestampMs
            isCompleted = false
        }
        matchedNotes.removeAll()
        onVisualStateChanged?()
    }

    /// Groups simultaneous paired notes within `chordToleranceMs` into ordered `[TutorialStep]`.
    public static func groupIntoSteps(notes: [SMFNote], chordToleranceMs: Double) -> ([TutorialStep], [Int: Int]) {
        guard !notes.isEmpty else { return ([], [:]) }
        let tolerance = max(0.0, chordToleranceMs)

        var result: [TutorialStep] = []
        var noteToStep: [Int: Int] = [:]
        noteToStep.reserveCapacity(notes.count)

        var anchorMs = notes[0].startMs
        var anchorTick = notes[0].startTick
        var maxEndMs = notes[0].endMs
        var currentNotes: Set<UInt8> = [notes[0].note]
        var currentDetails: [SMFNote] = [notes[0]]
        noteToStep[notes[0].id] = 0

        for note in notes.dropFirst() {
            if (note.startMs - anchorMs) <= tolerance {
                currentNotes.insert(note.note)
                currentDetails.append(note)
                maxEndMs = max(maxEndMs, note.endMs)
                noteToStep[note.id] = result.count
            } else {
                result.append(TutorialStep(
                    id: result.count,
                    index: result.count,
                    notes: currentNotes,
                    noteDetails: currentDetails,
                    tick: anchorTick,
                    timestampMs: anchorMs,
                    endMs: maxEndMs
                ))
                anchorMs = note.startMs
                anchorTick = note.startTick
                maxEndMs = note.endMs
                currentNotes = [note.note]
                currentDetails = [note]
                noteToStep[note.id] = result.count
            }
        }

        result.append(TutorialStep(
            id: result.count,
            index: result.count,
            notes: currentNotes,
            noteDetails: currentDetails,
            tick: anchorTick,
            timestampMs: anchorMs,
            endMs: maxEndMs
        ))

        return (result, noteToStep)
    }

    // MARK: - Transport & Manual Seek Controls

    public func togglePlayPause() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    public func play() {
        guard hasSong else { return }
        if practiceMode != .playback {
            practiceMode = .playback
        }
        if isCompleted || playheadMs >= totalDurationMs {
            currentStepIndex = 0
            playheadMs = steps.first?.timestampMs ?? 0.0
            isCompleted = false
        }

        releaseAllPlaybackNotes()
        // Position trigger index at first note with startMs >= playheadMs
        nextNoteTriggerIndex = trackNotes.firstIndex(where: { $0.startMs >= playheadMs - 0.5 }) ?? trackNotes.count
        isFirstPlaybackFrame = true
        lastTickTimestamp = CFAbsoluteTimeGetCurrent()
        isPlaying = true

        playbackTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.advancePlaybackTick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        playbackTimer = timer
        onVisualStateChanged?()
    }

    public func pause() {
        stopPlaybackInternal(resetPosition: false)
    }

    public func stop() {
        stopPlaybackInternal(resetPosition: true)
    }

    private func stopPlaybackInternal(resetPosition: Bool) {
        playbackTimer?.invalidate()
        playbackTimer = nil
        isPlaying = false
        releaseAllPlaybackNotes()
        if resetPosition {
            currentStepIndex = 0
            playheadMs = steps.first?.timestampMs ?? 0.0
            isCompleted = false
            matchedNotes.removeAll()
        }
        onVisualStateChanged?()
    }

    public func reset() {
        stopPlaybackInternal(resetPosition: true)
    }

    public func stepPrevious() {
        guard !steps.isEmpty else { return }
        let target: Int
        if isCompleted {
            target = steps.count - 1
        } else {
            target = max(0, currentStepIndex - 1)
        }
        seek(toStep: target)
    }

    public func stepNext() {
        guard !steps.isEmpty else { return }
        if currentStepIndex + 1 < steps.count {
            seek(toStep: currentStepIndex + 1)
        } else {
            stopPlaybackInternal(resetPosition: false)
            isCompleted = true
            playheadMs = totalDurationMs
            matchedNotes.removeAll()
            onVisualStateChanged?()
        }
    }

    /// Manually jumps directly to a specific step (from scrubber, buttons, or clicking a note).
    public func seek(toStep index: Int) {
        guard !steps.isEmpty else { return }
        let clamped = max(0, min(steps.count - 1, index))
        let wasPlaying = isPlaying

        releaseAllPlaybackNotes()
        currentStepIndex = clamped
        playheadMs = steps[clamped].timestampMs
        isCompleted = false
        matchedNotes.removeAll()

        if wasPlaying {
            nextNoteTriggerIndex = trackNotes.firstIndex(where: { $0.startMs >= playheadMs - 0.5 }) ?? trackNotes.count
            isFirstPlaybackFrame = true
            lastTickTimestamp = CFAbsoluteTimeGetCurrent()
        }

        onVisualStateChanged?()
    }

    /// Manually jumps to a timestamp in milliseconds (clicking anywhere on Sheet Music or Piano Roll).
    public func seek(toTimeMs ms: Double) {
        guard !steps.isEmpty else { return }
        let clampedMs = max(0.0, min(totalDurationMs, ms))

        // Find closest step to the clicked timestamp
        var bestIdx = 0
        var bestDist = Double.greatestFiniteMagnitude
        for (idx, step) in steps.enumerated() {
            let dist = abs(step.timestampMs - clampedMs)
            if dist < bestDist {
                bestDist = dist
                bestIdx = idx
            }
        }
        seek(toStep: bestIdx)
    }

    public func clearHeldNotes() {
        heldNotes.removeAll()
        onVisualStateChanged?()
    }

    // MARK: - Timed Playback Loop (60Hz)

    private func advancePlaybackTick() {
        guard isPlaying else { return }

        let now = CFAbsoluteTimeGetCurrent()
        let realDeltaMs = max(0.0, min(100.0, (now - lastTickTimestamp) * 1000.0))
        lastTickTimestamp = now

        let prevMs = playheadMs
        let newMs = min(totalDurationMs + 120.0, playheadMs + realDeltaMs * playbackSpeed)
        playheadMs = newMs

        var visualsDirty = false

        // 1. Release any playback notes whose endMs has elapsed
        if !activeScheduledEnds.isEmpty {
            var remaining: [(note: UInt8, endMs: Double)] = []
            remaining.reserveCapacity(activeScheduledEnds.count)
            for item in activeScheduledEnds {
                if item.endMs <= newMs {
                    activePlaybackNotes.remove(item.note)
                    onPlaybackNoteOff?(item.note)
                    visualsDirty = true
                } else {
                    remaining.append(item)
                }
            }
            activeScheduledEnds = remaining
        }

        // 2. Trigger new Note-Ons in [prevMs, newMs] (inclusive on first frame after play/seek)
        let lowerBound = isFirstPlaybackFrame ? (prevMs - 0.5) : prevMs
        isFirstPlaybackFrame = false

        while nextNoteTriggerIndex < trackNotes.count {
            let n = trackNotes[nextNoteTriggerIndex]
            if n.startMs > newMs {
                break
            }
            if n.startMs >= lowerBound {
                if let transposed = n.transposed(octaveOffset: transposeOctaves) {
                    activePlaybackNotes.insert(transposed)
                    activeScheduledEnds.append((note: transposed, endMs: n.endMs))
                    onPlaybackNoteOn?(transposed, n.velocity)
                    visualsDirty = true
                }
            }
            nextNoteTriggerIndex += 1
        }

        // 3. Synchronize `currentStepIndex` with current playheadMs
        if !steps.isEmpty {
            var newStepIdx = currentStepIndex
            while newStepIdx + 1 < steps.count && steps[newStepIdx + 1].timestampMs <= newMs + 1.0 {
                newStepIdx += 1
            }
            if newStepIdx != currentStepIndex {
                currentStepIndex = newStepIdx
                visualsDirty = true
            }
        }

        // 4. Finish cleanly when past end of song
        if newMs >= totalDurationMs && activeScheduledEnds.isEmpty {
            stopPlaybackInternal(resetPosition: false)
            isCompleted = true
            playheadMs = totalDurationMs
            onVisualStateChanged?()
            return
        }

        if visualsDirty {
            onVisualStateChanged?()
        }
    }

    private func releaseAllPlaybackNotes() {
        let sounding = activePlaybackNotes
        activePlaybackNotes.removeAll()
        activeScheduledEnds.removeAll()
        for note in sounding {
            onPlaybackNoteOff?(note)
        }
        if !sounding.isEmpty {
            onPlaybackAllNotesOff?()
        }
    }

    // MARK: - Wait-Mode & Live Play-Along MIDI Input Handler

    /// Processes raw incoming MIDI Note-On / Note-Off events in Tutorial mode.
    /// In Wait mode, advances to the next step ONLY when all notes in `currentStep` have been played.
    public func handleMIDIInput(isNoteOn: Bool, rawNote: UInt8) {
        if isNoteOn {
            heldNotes.insert(rawNote)

            guard practiceMode == .wait, !isCompleted, !steps.isEmpty else {
                onVisualStateChanged?()
                return
            }

            let expected = currentExpectedNotes
            if expected.isEmpty {
                advanceStepInWaitMode()
                return
            }

            if expected.contains(rawNote) {
                matchedNotes.insert(rawNote)
                if expected.isSubset(of: matchedNotes) {
                    advanceStepInWaitMode()
                    return
                }
            }
        } else {
            heldNotes.remove(rawNote)
        }

        onVisualStateChanged?()
    }

    private func advanceStepInWaitMode() {
        matchedNotes.removeAll()
        if currentStepIndex + 1 < steps.count {
            currentStepIndex += 1
            playheadMs = steps[currentStepIndex].timestampMs
        } else {
            isCompleted = true
            playheadMs = totalDurationMs
        }
        onVisualStateChanged?()
    }

    // MARK: - Light Guide LED Computation

    public func computeLEDMap(for range: ClosedRange<UInt8>) -> [UInt8: KKLEDState] {
        var map: [UInt8: KKLEDState] = [:]

        // 1. Optional next-step lookahead preview (Dim Cyan)
        if showNextStepPreview && !isCompleted {
            for note in nextExpectedNotes where range.contains(note) {
                map[note] = KKLEDState(color: .cyan, brightness: .dim)
            }
        }

        let expected = currentExpectedNotes

        if practiceMode == .playback {
            // In Play Mode: highlight current step & actively sounding notes in Bright Green
            if !isCompleted {
                for note in expected where range.contains(note) {
                    map[note] = KKLEDState(color: .green, brightness: .bright)
                }
                for note in activePlaybackNotes where range.contains(note) {
                    map[note] = KKLEDState(color: .green, brightness: .bright)
                }
            }
            // User live play-along feedback: White if matching expected/sounding, Orange otherwise
            for note in heldNotes where range.contains(note) {
                if expected.contains(note) || activePlaybackNotes.contains(note) {
                    map[note] = KKLEDState(color: .white, brightness: .bright)
                } else {
                    map[note] = KKLEDState(color: .orange, brightness: .bright)
                }
            }
        } else {
            // Wait Mode: Bright Green expected, Bright White matched, Bright Red wrong press
            if !isCompleted {
                for note in expected where range.contains(note) {
                    if matchedNotes.contains(note) {
                        map[note] = KKLEDState(color: .white, brightness: .bright)
                    } else {
                        map[note] = KKLEDState(color: .green, brightness: .bright)
                    }
                }
            }
            for note in heldNotes where range.contains(note) {
                if isCompleted {
                    map[note] = KKLEDState(color: .mint, brightness: .bright)
                } else if !expected.contains(note) {
                    map[note] = KKLEDState(color: .red, brightness: .bright)
                }
            }
        }

        return map
    }
}
