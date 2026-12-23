import Foundation
import Combine

// MARK: - Note Name (Pitch Class)

public enum NoteName: Int, CaseIterable, Identifiable, Codable, Sendable {
    case c = 0
    case cSharp = 1
    case d = 2
    case dSharp = 3
    case e = 4
    case f = 5
    case fSharp = 6
    case g = 7
    case gSharp = 8
    case a = 9
    case aSharp = 10
    case b = 11

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .c: return "C"
        case .cSharp: return "C♯"
        case .d: return "D"
        case .dSharp: return "D♯"
        case .e: return "E"
        case .f: return "F"
        case .fSharp: return "F♯"
        case .g: return "G"
        case .gSharp: return "G♯"
        case .a: return "A"
        case .aSharp: return "A♯"
        case .b: return "B"
        }
    }

    public var isBlackKey: Bool {
        switch self {
        case .cSharp, .dSharp, .fSharp, .gSharp, .aSharp:
            return true
        default:
            return false
        }
    }

    public static func pitchClass(of midiNote: UInt8) -> NoteName {
        NoteName(rawValue: Int(midiNote % 12)) ?? .c
    }

    /// Standard MIDI naming where MIDI 60 == C4 and MIDI 36 == C2.
    public static func formatMIDINote(_ midiNote: UInt8) -> String {
        let note = pitchClass(of: midiNote).displayName
        let octave = Int(midiNote / 12) - 1
        return "\(note)\(octave)"
    }
}

// MARK: - Scale Definitions

public enum ScaleType: String, CaseIterable, Identifiable, Codable, Sendable {
    case major = "Major"
    case naturalMinor = "Natural Minor"
    case harmonicMinor = "Harmonic Minor"
    case melodicMinor = "Melodic Minor"
    case dorian = "Dorian"
    case phrygian = "Phrygian"
    case lydian = "Lydian"
    case mixolydian = "Mixolydian"
    case pentatonicMajor = "Pentatonic Major"
    case pentatonicMinor = "Pentatonic Minor"
    case blues = "Blues"
    case wholeTone = "Whole Tone"
    case diminished = "Diminished"
    case chromatic = "Chromatic"

    public var id: String { rawValue }

    /// Semitone intervals relative to root (0..11).
    public var intervals: [Int] {
        switch self {
        case .major:           return [0, 2, 4, 5, 7, 9, 11]
        case .naturalMinor:    return [0, 2, 3, 5, 7, 8, 10]
        case .harmonicMinor:   return [0, 2, 3, 5, 7, 8, 11]
        case .melodicMinor:    return [0, 2, 3, 5, 7, 9, 11]
        case .dorian:          return [0, 2, 3, 5, 7, 9, 10]
        case .phrygian:        return [0, 1, 3, 5, 7, 8, 10]
        case .lydian:          return [0, 2, 4, 6, 7, 9, 11]
        case .mixolydian:      return [0, 2, 4, 5, 7, 9, 10]
        case .pentatonicMajor: return [0, 2, 4, 7, 9]
        case .pentatonicMinor: return [0, 3, 5, 7, 10]
        case .blues:           return [0, 3, 5, 6, 7, 10]
        case .wholeTone:       return [0, 2, 4, 6, 8, 10]
        case .diminished:      return [0, 2, 3, 5, 6, 8, 9, 11]
        case .chromatic:       return [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]
        }
    }

    /// 12-bit bitmask of pitch classes shifted by `root`.
    public func pitchClassMask(root: NoteName) -> UInt16 {
        var mask: UInt16 = 0
        for interval in intervals {
            let pc = (root.rawValue + interval) % 12
            mask |= (1 << pc)
        }
        return mask
    }
}

// MARK: - Quantize Mode

public enum QuantizeMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case off = "Off"
    case nearest = "Nearest"
    case snapUp = "Snap Up"
    case snapDown = "Snap Down"
    case filterOut = "Filter Out"

    public var id: String { rawValue }
}

// MARK: - Real-Time Safe Scale Quantizer (Value Type, Zero Allocation)

public struct ScaleQuantizer: Equatable, Sendable {
    public let root: NoteName
    public let scale: ScaleType
    public let mode: QuantizeMode
    public let pitchClassMask: UInt16

    public init(root: NoteName = .c, scale: ScaleType = .major, mode: QuantizeMode = .off) {
        self.root = root
        self.scale = scale
        self.mode = mode
        self.pitchClassMask = scale.pitchClassMask(root: root)
    }

    @inline(__always)
    public func isRoot(_ note: UInt8) -> Bool {
        Int(note % 12) == root.rawValue
    }

    @inline(__always)
    public func isInScale(_ note: UInt8) -> Bool {
        let pc = Int(note % 12)
        return (pitchClassMask & (1 << pc)) != 0
    }

    /// Quantizes an incoming MIDI note (0...127) without heap allocation.
    /// Returns `nil` when `mode == .filterOut` and the note is outside the scale.
    public func quantize(note: UInt8, mode overrideMode: QuantizeMode? = nil) -> UInt8? {
        let activeMode = overrideMode ?? self.mode
        guard activeMode != .off else { return note }
        guard note <= 127 else { return nil }

        if isInScale(note) {
            return note
        }

        switch activeMode {
        case .off:
            return note

        case .filterOut:
            return nil

        case .snapUp:
            if let up = findNearestUp(from: Int(note)) {
                return up
            }
            return findNearestDown(from: Int(note)) ?? note

        case .snapDown:
            if let down = findNearestDown(from: Int(note)) {
                return down
            }
            return findNearestUp(from: Int(note)) ?? note

        case .nearest:
            let n = Int(note)
            for delta in 1...11 {
                let down = n - delta
                let up = n + delta
                let downValid = down >= 0 && isInScale(UInt8(down))
                let upValid = up <= 127 && isInScale(UInt8(up))
                if downValid && upValid {
                    // Consistent deterministic tie-break: snap down
                    return UInt8(down)
                } else if downValid {
                    return UInt8(down)
                } else if upValid {
                    return UInt8(up)
                }
            }
            return note
        }
    }

    private func findNearestUp(from note: Int) -> UInt8? {
        guard note < 127 else { return nil }
        for candidate in (note + 1)...127 {
            if isInScale(UInt8(candidate)) {
                return UInt8(candidate)
            }
        }
        return nil
    }

    private func findNearestDown(from note: Int) -> UInt8? {
        guard note > 0 else { return nil }
        for candidate in stride(from: note - 1, through: 0, by: -1) {
            if isInScale(UInt8(candidate)) {
                return UInt8(candidate)
            }
        }
        return nil
    }
}

// MARK: - LED Theme for Scale Mode

public struct ScaleLEDTheme: Equatable, Codable, Sendable {
    public var rootColor: KKColor = .orange
    public var rootBrightness: KKBrightness = .bright

    public var inScaleColor: KKColor = .blue
    public var inScaleBrightness: KKBrightness = .medium

    public var outOfScaleColor: KKColor = .red
    public var outOfScaleBrightness: KKBrightness = .off

    public var pressedColor: KKColor = .white
    public var pressedBrightness: KKBrightness = .bright

    public init() {}
}

// MARK: - Observable ScaleEngine

public final class ScaleEngine: ObservableObject {
    @Published public var root: NoteName = .c
    @Published public var scale: ScaleType = .major
    @Published public var quantizeMode: QuantizeMode = .nearest
    @Published public var ledTheme: ScaleLEDTheme = ScaleLEDTheme()

    public init() {}

    public var quantizer: ScaleQuantizer {
        ScaleQuantizer(root: root, scale: scale, mode: quantizeMode)
    }

    /// Computes Light Guide LED states across a keyboard's MIDI note range,
    /// highlighting Root notes, In-Scale notes, Out-of-Scale notes, and Active/Pressed notes.
    public func computeLEDMap(
        for range: ClosedRange<UInt8>,
        pressedRawNotes: Set<UInt8>,
        activeOutputNotes: Set<UInt8>
    ) -> [UInt8: KKLEDState] {
        let q = quantizer
        var map: [UInt8: KKLEDState] = [:]
        map.reserveCapacity(range.count)

        for note in range {
            if activeOutputNotes.contains(note) || pressedRawNotes.contains(note) {
                // If pressed raw note was filtered out, show dim red feedback instead of bright pressed
                if pressedRawNotes.contains(note) && !activeOutputNotes.contains(note) && quantizeMode == .filterOut && !q.isInScale(note) {
                    map[note] = KKLEDState(color: .red, brightness: .dim)
                } else {
                    map[note] = KKLEDState(color: ledTheme.pressedColor, brightness: ledTheme.pressedBrightness)
                }
            } else if q.isRoot(note) {
                map[note] = KKLEDState(color: ledTheme.rootColor, brightness: ledTheme.rootBrightness)
            } else if q.isInScale(note) {
                map[note] = KKLEDState(color: ledTheme.inScaleColor, brightness: ledTheme.inScaleBrightness)
            } else if ledTheme.outOfScaleBrightness != .off {
                map[note] = KKLEDState(color: ledTheme.outOfScaleColor, brightness: ledTheme.outOfScaleBrightness)
            }
        }
        return map
    }
}
