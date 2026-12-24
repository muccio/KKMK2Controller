import Foundation

// MARK: - SMF Data Structures

public struct SMFNoteEvent: Equatable, Sendable {
    public let isNoteOn: Bool
    public let tick: UInt64
    public let timestampMs: Double
    public let note: UInt8
    public let velocity: UInt8
    public let channel: UInt8
}

/// Paired MIDI note with start/end timestamps, musical beat duration, track ownership, and disabled state
/// (for Piano Roll, Sheet Music, Playback, and interactive Edit Mode).
public struct SMFNote: Identifiable, Equatable, Sendable {
    public let id: Int
    public var trackID: Int
    public var note: UInt8
    public var velocity: UInt8
    public var channel: UInt8
    public var startTick: UInt64
    public var endTick: UInt64
    public var startMs: Double
    public var endMs: Double
    public var durationBeats: Double
    public var isDisabled: Bool

    public init(
        id: Int,
        trackID: Int = 0,
        note: UInt8,
        velocity: UInt8,
        channel: UInt8 = 0,
        startTick: UInt64 = 0,
        endTick: UInt64 = 480,
        startMs: Double,
        endMs: Double,
        durationBeats: Double = 1.0,
        isDisabled: Bool = false
    ) {
        self.id = id
        self.trackID = trackID
        self.note = note
        self.velocity = velocity
        self.channel = channel
        self.startTick = startTick
        self.endTick = endTick
        self.startMs = startMs
        self.endMs = endMs
        self.durationBeats = durationBeats
        self.isDisabled = isDisabled
    }

    public var durationMs: Double {
        max(30.0, endMs - startMs)
    }

    public func transposed(octaveOffset: Int) -> UInt8? {
        let shifted = Int(note) + (octaveOffset * 12)
        guard shifted >= 0 && shifted <= 127 else { return nil }
        return UInt8(shifted)
    }
}

public struct SMFTrack: Identifiable, Equatable, Sendable {
    public let id: Int
    public var name: String
    public let events: [SMFNoteEvent]
    public var notes: [SMFNote]

    public var noteOnCount: Int {
        notes.count
    }

    public var activeNoteCount: Int {
        notes.reduce(0) { $0 + ($1.isDisabled ? 0 : 1) }
    }
}

public struct SMFFile: Equatable, Sendable {
    public let format: UInt16
    public let ticksPerQuarterNote: UInt16?
    public let numerator: Int
    public let denominator: Int
    public let defaultQuarterNoteMs: Double
    public var tracks: [SMFTrack]

    /// All tracks that contain at least one Note-On event.
    public var playableTracks: [SMFTrack] {
        tracks.filter { $0.noteOnCount > 0 }
    }

    /// Merged Note-On events across all tracks, sorted by timestamp and tick.
    public var mergedNoteOnEvents: [SMFNoteEvent] {
        tracks
            .flatMap { $0.events }
            .filter { $0.isNoteOn }
            .sorted { lhs, rhs in
                if lhs.timestampMs != rhs.timestampMs {
                    return lhs.timestampMs < rhs.timestampMs
                }
                return lhs.tick < rhs.tick
            }
    }

    /// Merged paired notes across all tracks, sorted by start time and pitch, preserving stable note IDs.
    public var mergedNotes: [SMFNote] {
        tracks
            .flatMap { $0.notes }
            .sorted { lhs, rhs in
                if lhs.startMs != rhs.startMs { return lhs.startMs < rhs.startMs }
                if lhs.startTick != rhs.startTick { return lhs.startTick < rhs.startTick }
                return lhs.note < rhs.note
            }
    }

    public var measureDurationMs: Double {
        let beatMs = defaultQuarterNoteMs * (4.0 / Double(max(1, denominator)))
        return beatMs * Double(max(1, numerator))
    }
}

public enum SMFParseError: LocalizedError {
    case fileTooShort
    case invalidHeaderSignature
    case unsupportedFormat(UInt16)
    case unexpectedEOF
    case malformedTrackChunk

    public var errorDescription: String? {
        switch self {
        case .fileTooShort:
            return "MIDI file is too short to contain a valid header."
        case .invalidHeaderSignature:
            return "Invalid MIDI file: missing 'MThd' header signature."
        case .unsupportedFormat(let fmt):
            return "Unsupported SMF format \(fmt) (only Type 0 and Type 1 are supported)."
        case .unexpectedEOF:
            return "Unexpected end of file while reading MIDI data."
        case .malformedTrackChunk:
            return "Malformed 'MTrk' chunk in MIDI file."
        }
    }
}

// MARK: - Lightweight Native Binary SMF Parser (Type 0 & Type 1)

public enum SMFParser {

    private struct RawNoteEvent {
        let isNoteOn: Bool
        let tick: UInt64
        let note: UInt8
        let velocity: UInt8
        let channel: UInt8
    }

    private struct TempoChange {
        let tick: UInt64
        let microsecondsPerQuarter: UInt32
    }

    private enum TimeDivision {
        case ppqn(UInt16)
        case smpte(framesPerSecond: Double, ticksPerFrame: Double)
    }

    public static func parse(url: URL) throws -> SMFFile {
        let data = try Data(contentsOf: url)
        return try parse(data: data)
    }

    public static func parse(data: Data) throws -> SMFFile {
        let bytes = [UInt8](data)
        guard bytes.count >= 14 else { throw SMFParseError.fileTooShort }

        // Verify 'MThd'
        guard bytes[0] == 0x4D, bytes[1] == 0x54, bytes[2] == 0x68, bytes[3] == 0x64 else {
            throw SMFParseError.invalidHeaderSignature
        }

        let headerLength = Int(readUInt32BE(bytes, at: 4))
        guard headerLength >= 6, bytes.count >= 8 + headerLength else {
            throw SMFParseError.fileTooShort
        }

        let format = readUInt16BE(bytes, at: 8)
        guard format == 0 || format == 1 else {
            throw SMFParseError.unsupportedFormat(format)
        }

        let declaredTrackCount = Int(readUInt16BE(bytes, at: 10))
        let rawDivision = readUInt16BE(bytes, at: 12)

        let division: TimeDivision
        let ppqnOut: UInt16?
        if (rawDivision & 0x8000) == 0 {
            let ppqn = max(1, rawDivision & 0x7FFF)
            division = .ppqn(ppqn)
            ppqnOut = ppqn
        } else {
            let signedFPS = Int8(bitPattern: UInt8((rawDivision >> 8) & 0xFF))
            let fps: Double = (signedFPS == -29) ? 29.97 : Double(abs(Int(signedFPS)))
            let ticksPerFrame = Double(max(1, rawDivision & 0xFF))
            division = .smpte(framesPerSecond: max(1.0, fps), ticksPerFrame: ticksPerFrame)
            ppqnOut = nil
        }

        var cursor = 8 + headerLength
        var rawTracks: [(name: String?, events: [RawNoteEvent])] = []
        rawTracks.reserveCapacity(declaredTrackCount)
        var tempoChanges: [TempoChange] = []
        var timeSigNumerator = 4
        var timeSigDenominator = 4
        var hasTimeSig = false

        while cursor + 8 <= bytes.count {
            let isMTrk = bytes[cursor] == 0x4D && bytes[cursor + 1] == 0x54
                && bytes[cursor + 2] == 0x72 && bytes[cursor + 3] == 0x6B
            let chunkLen = Int(readUInt32BE(bytes, at: cursor + 4))
            cursor += 8

            guard chunkLen >= 0, cursor + chunkLen <= bytes.count else {
                if isMTrk && cursor < bytes.count {
                    let parsed = parseTrackChunk(
                        bytes,
                        start: cursor,
                        end: bytes.count,
                        tempoChanges: &tempoChanges,
                        timeSigNumerator: &timeSigNumerator,
                        timeSigDenominator: &timeSigDenominator,
                        hasTimeSig: &hasTimeSig
                    )
                    rawTracks.append(parsed)
                }
                break
            }

            if isMTrk {
                let parsed = parseTrackChunk(
                    bytes,
                    start: cursor,
                    end: cursor + chunkLen,
                    tempoChanges: &tempoChanges,
                    timeSigNumerator: &timeSigNumerator,
                    timeSigDenominator: &timeSigDenominator,
                    hasTimeSig: &hasTimeSig
                )
                rawTracks.append(parsed)
            }
            cursor += chunkLen
        }

        // Build canonical tempo map for exact tick -> millisecond timestamps
        let tempoConverter = TempoMap(division: division, changes: tempoChanges)
        let defaultQuarterMs = tempoConverter.initialQuarterNoteMs

        var tracks: [SMFTrack] = []
        tracks.reserveCapacity(rawTracks.count)
        var nextGlobalNoteID = 0

        for (index, raw) in rawTracks.enumerated() {
            let name: String
            if let trimmed = raw.name?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                name = trimmed
            } else {
                name = "Track \(index + 1)"
            }

            let timedEvents = raw.events.map { ev in
                SMFNoteEvent(
                    isNoteOn: ev.isNoteOn,
                    tick: ev.tick,
                    timestampMs: tempoConverter.milliseconds(forTick: ev.tick),
                    note: ev.note,
                    velocity: ev.velocity,
                    channel: ev.channel
                )
            }

            let pairedNotes = pairNoteEvents(
                timedEvents,
                trackID: index,
                startingID: &nextGlobalNoteID,
                ppqn: ppqnOut,
                defaultQuarterMs: defaultQuarterMs
            )

            tracks.append(SMFTrack(id: index, name: name, events: timedEvents, notes: pairedNotes))
        }

        return SMFFile(
            format: format,
            ticksPerQuarterNote: ppqnOut,
            numerator: timeSigNumerator,
            denominator: timeSigDenominator,
            defaultQuarterNoteMs: defaultQuarterMs,
            tracks: tracks
        )
    }

    // MARK: - Pair Note-On / Note-Off Events into Durations

    private static func pairNoteEvents(
        _ events: [SMFNoteEvent],
        trackID: Int,
        startingID: inout Int,
        ppqn: UInt16?,
        defaultQuarterMs: Double
    ) -> [SMFNote] {
        // FIFO queue per (channel << 8 | note) so overlapping same-pitch notes pair accurately
        var activeQueues: [UInt16: [SMFNoteEvent]] = [:]
        var completed: [SMFNote] = []
        completed.reserveCapacity(events.count / 2)

        let ppqnD = Double(ppqn ?? 480)

        for ev in events {
            let key = (UInt16(ev.channel) << 8) | UInt16(ev.note)
            if ev.isNoteOn {
                activeQueues[key, default: []].append(ev)
            } else {
                if var queue = activeQueues[key], !queue.isEmpty {
                    let start = queue.removeFirst()
                    activeQueues[key] = queue
                    let endTick = max(start.tick, ev.tick)
                    let endMs = max(start.timestampMs + 30.0, ev.timestampMs)
                    let beats: Double
                    if ppqn != nil {
                        beats = max(0.125, Double(endTick - start.tick) / ppqnD)
                    } else {
                        beats = max(0.125, (endMs - start.timestampMs) / max(100.0, defaultQuarterMs))
                    }
                    completed.append(SMFNote(
                        id: 0,
                        trackID: trackID,
                        note: start.note,
                        velocity: start.velocity,
                        channel: start.channel,
                        startTick: start.tick,
                        endTick: endTick,
                        startMs: start.timestampMs,
                        endMs: endMs,
                        durationBeats: beats,
                        isDisabled: false
                    ))
                }
            }
        }

        // Flush any unclosed Note-On events with a quarter-note fallback duration
        for (_, queue) in activeQueues {
            for start in queue {
                let fallbackEndMs = start.timestampMs + defaultQuarterMs
                let fallbackEndTick = start.tick + UInt64(ppqn ?? 480)
                completed.append(SMFNote(
                    id: 0,
                    trackID: trackID,
                    note: start.note,
                    velocity: start.velocity,
                    channel: start.channel,
                    startTick: start.tick,
                    endTick: fallbackEndTick,
                    startMs: start.timestampMs,
                    endMs: fallbackEndMs,
                    durationBeats: 1.0,
                    isDisabled: false
                ))
            }
        }

        completed.sort { lhs, rhs in
            if lhs.startMs != rhs.startMs { return lhs.startMs < rhs.startMs }
            if lhs.startTick != rhs.startTick { return lhs.startTick < rhs.startTick }
            return lhs.note < rhs.note
        }

        return completed.map { n in
            defer { startingID += 1 }
            return SMFNote(
                id: startingID,
                trackID: trackID,
                note: n.note,
                velocity: n.velocity,
                channel: n.channel,
                startTick: n.startTick,
                endTick: n.endTick,
                startMs: n.startMs,
                endMs: n.endMs,
                durationBeats: n.durationBeats,
                isDisabled: n.isDisabled
            )
        }
    }

    // MARK: - Track Chunk Parsing

    private static func parseTrackChunk(
        _ bytes: [UInt8],
        start: Int,
        end: Int,
        tempoChanges: inout [TempoChange],
        timeSigNumerator: inout Int,
        timeSigDenominator: inout Int,
        hasTimeSig: inout Bool
    ) -> (name: String?, events: [RawNoteEvent]) {
        var pos = start
        var absoluteTick: UInt64 = 0
        var runningStatus: UInt8 = 0
        var trackName: String? = nil
        var events: [RawNoteEvent] = []

        while pos < end {
            guard let delta = readVLQ(bytes, pos: &pos, end: end) else { break }
            absoluteTick &+= delta
            guard pos < end else { break }

            let peek = bytes[pos]
            let status: UInt8
            if peek >= 0x80 {
                status = peek
                pos += 1
                if status < 0xF0 {
                    runningStatus = status
                } else if status == 0xF0 || status == 0xF7 {
                    runningStatus = 0
                }
            } else {
                guard runningStatus >= 0x80 else { break }
                status = runningStatus
            }

            if status == 0xFF {
                // Meta Event
                guard pos < end else { break }
                let metaType = bytes[pos]
                pos += 1
                guard let metaLenU64 = readVLQ(bytes, pos: &pos, end: end) else { break }
                let metaLen = Int(metaLenU64)
                guard pos + metaLen <= end else { break }

                switch metaType {
                case 0x03:
                    // Sequence / Track Name
                    let slice = Data(bytes[pos..<(pos + metaLen)])
                    if let utf8 = String(data: slice, encoding: .utf8) ?? String(data: slice, encoding: .isoLatin1) {
                        if trackName == nil {
                            trackName = utf8
                        }
                    }
                case 0x51:
                    // Set Tempo (3 bytes big-endian microseconds per quarter note)
                    if metaLen == 3 {
                        let uspq = (UInt32(bytes[pos]) << 16)
                            | (UInt32(bytes[pos + 1]) << 8)
                            | UInt32(bytes[pos + 2])
                        if uspq > 0 {
                            tempoChanges.append(TempoChange(tick: absoluteTick, microsecondsPerQuarter: uspq))
                        }
                    }
                case 0x58:
                    // Time Signature (num, denom power of 2, clocks, 32nds)
                    if metaLen >= 2 && !hasTimeSig {
                        let num = Int(bytes[pos])
                        let denomPow = Int(bytes[pos + 1])
                        if num > 0 && denomPow <= 6 {
                            timeSigNumerator = num
                            timeSigDenominator = 1 << denomPow
                            hasTimeSig = true
                        }
                    }
                case 0x2F:
                    // End of Track
                    return (trackName, events)
                default:
                    break
                }
                pos += metaLen

            } else if status == 0xF0 || status == 0xF7 {
                // SysEx Event
                guard let sysexLen = readVLQ(bytes, pos: &pos, end: end) else { break }
                let len = Int(sysexLen)
                guard pos + len <= end else { break }
                pos += len

            } else {
                // MIDI 1.0 Channel Voice Event
                let kind = status & 0xF0
                let channel = status & 0x0F

                switch kind {
                case 0x80:
                    guard pos + 2 <= end else { return (trackName, events) }
                    let note = bytes[pos] & 0x7F
                    let vel = bytes[pos + 1] & 0x7F
                    pos += 2
                    events.append(RawNoteEvent(isNoteOn: false, tick: absoluteTick, note: note, velocity: vel, channel: channel))

                case 0x90:
                    guard pos + 2 <= end else { return (trackName, events) }
                    let note = bytes[pos] & 0x7F
                    let vel = bytes[pos + 1] & 0x7F
                    pos += 2
                    events.append(RawNoteEvent(isNoteOn: vel > 0, tick: absoluteTick, note: note, velocity: vel, channel: channel))

                case 0xA0, 0xB0, 0xE0:
                    guard pos + 2 <= end else { return (trackName, events) }
                    pos += 2

                case 0xC0, 0xD0:
                    guard pos + 1 <= end else { return (trackName, events) }
                    pos += 1

                default:
                    return (trackName, events)
                }
            }
        }

        return (trackName, events)
    }

    // MARK: - Tempo Map (Tick -> Milliseconds)

    private struct TempoMap {
        private struct Segment {
            let startTick: UInt64
            let startMs: Double
            let msPerTick: Double
        }

        private let segments: [Segment]
        let initialQuarterNoteMs: Double

        init(division: TimeDivision, changes: [TempoChange]) {
            switch division {
            case .smpte(let fps, let ticksPerFrame):
                let msPerTick = 1000.0 / (fps * ticksPerFrame)
                self.segments = [Segment(startTick: 0, startMs: 0.0, msPerTick: msPerTick)]
                self.initialQuarterNoteMs = 500.0

            case .ppqn(let ppqn):
                let ppqnD = Double(ppqn)
                let defaultUSPQ: UInt32 = 500_000 // 120 BPM

                let sorted = changes.sorted { $0.tick < $1.tick }
                var normalized: [TempoChange] = []
                for change in sorted {
                    if let last = normalized.last, last.tick == change.tick {
                        normalized[normalized.count - 1] = change
                    } else {
                        normalized.append(change)
                    }
                }

                if normalized.first?.tick != 0 {
                    normalized.insert(TempoChange(tick: 0, microsecondsPerQuarter: defaultUSPQ), at: 0)
                }

                self.initialQuarterNoteMs = Double(normalized[0].microsecondsPerQuarter) / 1000.0

                var built: [Segment] = []
                built.reserveCapacity(normalized.count)
                var currentMs = 0.0

                for i in 0..<normalized.count {
                    let cur = normalized[i]
                    if i > 0 {
                        let prev = built[i - 1]
                        let deltaTicks = Double(cur.tick - prev.startTick)
                        currentMs = prev.startMs + deltaTicks * prev.msPerTick
                    }
                    let msPerTick = (Double(cur.microsecondsPerQuarter) / 1000.0) / ppqnD
                    built.append(Segment(startTick: cur.tick, startMs: currentMs, msPerTick: msPerTick))
                }
                self.segments = built
            }
        }

        func milliseconds(forTick tick: UInt64) -> Double {
            guard !segments.isEmpty else { return 0.0 }
            var lo = 0
            var hi = segments.count - 1
            while lo < hi {
                let mid = (lo + hi + 1) / 2
                if segments[mid].startTick <= tick {
                    lo = mid
                } else {
                    hi = mid - 1
                }
            }
            let seg = segments[lo]
            return seg.startMs + Double(tick - seg.startTick) * seg.msPerTick
        }
    }

    // MARK: - Binary Readers

    private static func readUInt16BE(_ bytes: [UInt8], at offset: Int) -> UInt16 {
        (UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1])
    }

    private static func readUInt32BE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
    }

    private static func readVLQ(_ bytes: [UInt8], pos: inout Int, end: Int) -> UInt64? {
        var value: UInt64 = 0
        for _ in 0..<4 {
            guard pos < end else { return nil }
            let b = bytes[pos]
            pos += 1
            value = (value << 7) | UInt64(b & 0x7F)
            if (b & 0x80) == 0 {
                return value
            }
        }
        return value
    }

    // MARK: - Built-In Demo SMF Generator (Treble & Bass Grand Staff Etude)

    /// Generates a valid Type-1 Standard MIDI File in memory (Right Hand melody & chords + Left Hand bass)
    /// and parses it through `SMFParser.parse(data:)`.
    public static func makeDemoSMFData() -> Data {
        func encodeVLQ(_ value: UInt32) -> [UInt8] {
            var buffer: [UInt8] = [UInt8(value & 0x7F)]
            var v = value >> 7
            while v > 0 {
                buffer.insert(UInt8((v & 0x7F) | 0x80), at: 0)
                v >>= 7
            }
            return buffer
        }

        func appendUInt16BE(_ out: inout [UInt8], _ val: UInt16) {
            out.append(UInt8((val >> 8) & 0xFF))
            out.append(UInt8(val & 0xFF))
        }

        func appendUInt32BE(_ out: inout [UInt8], _ val: UInt32) {
            out.append(UInt8((val >> 24) & 0xFF))
            out.append(UInt8((val >> 16) & 0xFF))
            out.append(UInt8((val >> 8) & 0xFF))
            out.append(UInt8(val & 0xFF))
        }

        func buildTrack(name: String, tempoUSPQ: UInt32?, chords: [([UInt8], UInt32)]) -> [UInt8] {
            var body: [UInt8] = []
            let nameBytes = Array(name.utf8)
            body.append(contentsOf: [0x00, 0xFF, 0x03])
            body.append(contentsOf: encodeVLQ(UInt32(nameBytes.count)))
            body.append(contentsOf: nameBytes)

            if let uspq = tempoUSPQ {
                // 4/4 Time Signature
                body.append(contentsOf: [0x00, 0xFF, 0x58, 0x04, 0x04, 0x02, 0x18, 0x08])
                // Set Tempo
                body.append(contentsOf: [
                    0x00, 0xFF, 0x51, 0x03,
                    UInt8((uspq >> 16) & 0xFF),
                    UInt8((uspq >> 8) & 0xFF),
                    UInt8(uspq & 0xFF)
                ])
            }

            for (notes, duration) in chords {
                for n in notes {
                    body.append(contentsOf: encodeVLQ(0))
                    body.append(contentsOf: [0x90, n, 96])
                }
                for (i, n) in notes.enumerated() {
                    body.append(contentsOf: encodeVLQ(i == 0 ? duration : 0))
                    body.append(contentsOf: [0x80, n, 0])
                }
            }

            body.append(contentsOf: [0x00, 0xFF, 0x2F, 0x00])

            var chunk: [UInt8] = [0x4D, 0x54, 0x72, 0x6B] // 'MTrk'
            appendUInt32BE(&chunk, UInt32(body.count))
            chunk.append(contentsOf: body)
            return chunk
        }

        let ppqn: UInt16 = 480
        let q = UInt32(ppqn)
        let e = q / 2

        // Bar 1-4: Musical C Major Etude (100 BPM -> 600,000 us/quarter)
        let rhChords: [([UInt8], UInt32)] = [
            // Bar 1: C Major arpeggio + triad
            ([60], q),              // C4
            ([64], q),              // E4
            ([67], q),              // G4
            ([72], q),              // C5
            // Bar 2: F Major + G Major
            ([65, 69, 72], q * 2),  // F Major triad (half)
            ([67, 71, 74], q * 2),  // G Major triad (half)
            // Bar 3: Melodic phrase with accidentals (F#)
            ([76], q),              // E5
            ([74], e),              // D5
            ([72], e),              // C5
            ([71], q),              // B4
            ([69], q),              // A4
            // Bar 4: Cadence F -> G7 -> C
            ([65, 69], q),          // F4 + A4
            ([67, 71], q),          // G4 + B4
            ([60, 64, 67, 72], q * 2) // C Major chord (half)
        ]

        let lhNotes: [([UInt8], UInt32)] = [
            // Bar 1
            ([48], q * 2),          // C3
            ([55], q * 2),          // G3
            // Bar 2
            ([53], q * 2),          // F3
            ([55], q * 2),          // G3
            // Bar 3
            ([57], q * 2),          // A3
            ([52], q * 2),          // E3
            // Bar 4
            ([53], q),              // F3
            ([55], q),              // G3
            ([48, 55], q * 2)       // C3 + G3
        ]

        var out: [UInt8] = [0x4D, 0x54, 0x68, 0x64] // 'MThd'
        appendUInt32BE(&out, 6)
        appendUInt16BE(&out, 1) // Type 1
        appendUInt16BE(&out, 2) // 2 tracks
        appendUInt16BE(&out, ppqn)

        out.append(contentsOf: buildTrack(name: "Right Hand (Treble)", tempoUSPQ: 600_000, chords: rhChords))
        out.append(contentsOf: buildTrack(name: "Left Hand (Bass)", tempoUSPQ: nil, chords: lhNotes))
        return Data(out)
    }
}

// MARK: - Native Standard MIDI File (Type 1) Binary Writer

public enum SMFWriter {

    /// Encodes an edited `SMFFile` into a Standard MIDI File (Type 1) binary buffer.
    /// Disabled notes are omitted by default so the exported `.mid` reflects the cleaned performance.
    public static func encode(file: SMFFile, excludeDisabled: Bool = true) -> Data {
        let ppqn: UInt16 = file.ticksPerQuarterNote ?? 480
        let quarterMs = max(100.0, file.defaultQuarterNoteMs)
        let uspq = UInt32(max(100_000, min(2_000_000, (quarterMs * 1000.0).rounded())))
        let msToTicks = Double(ppqn) / quarterMs

        func encodeVLQ(_ value: UInt64) -> [UInt8] {
            var buffer: [UInt8] = [UInt8(value & 0x7F)]
            var v = value >> 7
            while v > 0 {
                buffer.insert(UInt8((v & 0x7F) | 0x80), at: 0)
                v >>= 7
            }
            return buffer
        }

        func appendUInt16BE(_ out: inout [UInt8], _ val: UInt16) {
            out.append(UInt8((val >> 8) & 0xFF))
            out.append(UInt8(val & 0xFF))
        }

        func appendUInt32BE(_ out: inout [UInt8], _ val: UInt32) {
            out.append(UInt8((val >> 24) & 0xFF))
            out.append(UInt8((val >> 16) & 0xFF))
            out.append(UInt8((val >> 8) & 0xFF))
            out.append(UInt8(val & 0xFF))
        }

        let exportTracks = file.tracks.filter { track in
            let notes = excludeDisabled ? track.notes.filter { !$0.isDisabled } : track.notes
            return !notes.isEmpty
        }

        let tracksToWrite = exportTracks.isEmpty ? file.tracks : exportTracks

        var out: [UInt8] = [0x4D, 0x54, 0x68, 0x64] // 'MThd'
        appendUInt32BE(&out, 6)
        appendUInt16BE(&out, 1) // SMF Type 1
        appendUInt16BE(&out, UInt16(tracksToWrite.count))
        appendUInt16BE(&out, ppqn)

        for (idx, track) in tracksToWrite.enumerated() {
            var body: [UInt8] = []

            // Track name meta event
            let nameBytes = Array(track.name.utf8)
            body.append(contentsOf: [0x00, 0xFF, 0x03])
            body.append(contentsOf: encodeVLQ(UInt64(nameBytes.count)))
            body.append(contentsOf: nameBytes)

            // Write time signature & tempo in Track 0
            if idx == 0 {
                let denomPow = UInt8(max(0, min(6, Int(log2(Double(max(1, file.denominator))).rounded()))))
                body.append(contentsOf: [0x00, 0xFF, 0x58, 0x04, UInt8(max(1, min(32, file.numerator))), denomPow, 0x18, 0x08])
                body.append(contentsOf: [
                    0x00, 0xFF, 0x51, 0x03,
                    UInt8((uspq >> 16) & 0xFF),
                    UInt8((uspq >> 8) & 0xFF),
                    UInt8(uspq & 0xFF)
                ])
            }

            let notes = excludeDisabled ? track.notes.filter { !$0.isDisabled } : track.notes

            struct TimedMsg {
                let tick: UInt64
                let isNoteOn: Bool
                let channel: UInt8
                let note: UInt8
                let velocity: UInt8
            }

            var msgs: [TimedMsg] = []
            msgs.reserveCapacity(notes.count * 2)
            for n in notes {
                let sTick = UInt64(max(0.0, (n.startMs * msToTicks).rounded()))
                let eTick = max(sTick + 1, UInt64(max(0.0, (n.endMs * msToTicks).rounded())))
                msgs.append(TimedMsg(tick: sTick, isNoteOn: true, channel: n.channel & 0x0F, note: n.note & 0x7F, velocity: max(1, n.velocity & 0x7F)))
                msgs.append(TimedMsg(tick: eTick, isNoteOn: false, channel: n.channel & 0x0F, note: n.note & 0x7F, velocity: 0))
            }

            // Sort by tick; Note-Off before Note-On on identical ticks to avoid overlapping same-pitch cuts
            msgs.sort { lhs, rhs in
                if lhs.tick != rhs.tick { return lhs.tick < rhs.tick }
                if lhs.isNoteOn != rhs.isNoteOn { return !lhs.isNoteOn }
                return lhs.note < rhs.note
            }

            var prevTick: UInt64 = 0
            for m in msgs {
                let delta = m.tick >= prevTick ? (m.tick - prevTick) : 0
                prevTick = m.tick
                body.append(contentsOf: encodeVLQ(delta))
                let status: UInt8 = (m.isNoteOn ? 0x90 : 0x80) | m.channel
                body.append(contentsOf: [status, m.note, m.velocity])
            }

            // End of Track
            body.append(contentsOf: [0x00, 0xFF, 0x2F, 0x00])

            var chunk: [UInt8] = [0x4D, 0x54, 0x72, 0x6B] // 'MTrk'
            appendUInt32BE(&chunk, UInt32(body.count))
            chunk.append(contentsOf: body)
            out.append(contentsOf: chunk)
        }

        return Data(out)
    }
}
