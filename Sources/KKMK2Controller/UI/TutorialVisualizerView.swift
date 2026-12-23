import SwiftUI

/// Synchronized Grand Staff (Spartito) + Piano Roll visualizer for Tutorial Mode.
/// Highlights current step notes (Bright Green / White if matched) and next step notes (Cyan),
/// renders a continuous playhead across both views, auto-scrolls with playback/steps,
/// and supports clicking/scrubbing anywhere to manually jump to any position.
public struct TutorialVisualizerView: View {
    @ObservedObject public var engine: TutorialEngine

    private let gutterWidth: CGFloat = 56
    private let staffHeight: CGFloat = 152
    private let rulerHeight: CGFloat = 18
    private let pianoRollHeight: CGFloat = 132
    private let pixelsPerSecond: CGFloat = 155
    private let leftPad: CGFloat = 34
    private let rightPad: CGFloat = 240
    private let scrollBucketWidth: CGFloat = 24

    @State private var isUserScrubbing: Bool = false
    @State private var lastScrolledBucket: Int = -1

    public init(engine: TutorialEngine) {
        self.engine = engine
    }

    public var body: some View {
        Group {
            if !engine.hasSong {
                emptyPlaceholder
            } else {
                visualizerBody
            }
        }
        .frame(height: staffHeight + rulerHeight + pianoRollHeight + 2)
        .background(Color(white: 0.07))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.white.opacity(0.10), lineWidth: 1)
        )
    }

    // MARK: - Empty State

    private var emptyPlaceholder: some View {
        VStack(spacing: 12) {
            Image(systemName: "music.note.list")
                .font(.system(size: 30, weight: .light))
                .foregroundColor(.cyan.opacity(0.8))

            Text("Spartito & Piano Roll")
                .font(.system(size: 14, weight: .semibold))

            Text("Apri un file Standard MIDI (.mid) oppure carica il brano Demo per visualizzare spartito, piano roll e Light Guide.")
                .font(.system(size: 12))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)

            HStack(spacing: 10) {
                Button {
                    engine.openFilePanel()
                } label: {
                    Label("Apri .mid…", systemImage: "folder.badge.plus")
                }
                .buttonStyle(.borderedProminent)
                .tint(.cyan)

                Button {
                    engine.loadDemoSong()
                } label: {
                    Label("Carica Demo", systemImage: "sparkles")
                }
                .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Synchronized Grand Staff + Piano Roll

    private var visualizerBody: some View {
        let pitchRange = computePitchRange()
        let measureMs = max(500.0, engine.song?.measureDurationMs ?? 2000.0)
        let beatMs = max(125.0, engine.song?.defaultQuarterNoteMs ?? 500.0)

        return GeometryReader { geo in
            let viewportWidth = max(300, geo.size.width - gutterWidth)
            let timelineWidth = max(
                viewportWidth,
                leftPad + CGFloat(engine.totalDurationMs / 1000.0) * pixelsPerSecond + rightPad
            )

            HStack(spacing: 0) {
                // Fixed Left Gutter: Grand Staff Clefs + Piano Roll Pitch Keys
                VStack(spacing: 0) {
                    grandStaffGutter
                        .frame(width: gutterWidth, height: staffHeight)

                    Rectangle()
                        .fill(Color.white.opacity(0.12))
                        .frame(height: 1)

                    Text("BAR")
                        .font(.system(size: 8, weight: .bold, design: .monospaced))
                        .foregroundColor(.secondary)
                        .frame(width: gutterWidth, height: rulerHeight)
                        .background(Color(white: 0.10))

                    Rectangle()
                        .fill(Color.white.opacity(0.12))
                        .frame(height: 1)

                    pianoRollPitchGutter(pitchRange: pitchRange)
                        .frame(width: gutterWidth, height: pianoRollHeight)
                }
                .background(Color(white: 0.085))
                .overlay(alignment: .trailing) {
                    Rectangle()
                        .fill(Color.white.opacity(0.14))
                        .frame(width: 1)
                }

                // Shared Horizontal ScrollView (Spartito + Bar Ruler + Piano Roll strictly locked on X)
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: true) {
                        ZStack(alignment: .topLeading) {
                            VStack(spacing: 0) {
                                // 1. Spartito (Grand Staff)
                                grandStaffCanvas(
                                    width: timelineWidth,
                                    measureMs: measureMs
                                )
                                .frame(width: timelineWidth, height: staffHeight)

                                Rectangle()
                                    .fill(Color.white.opacity(0.12))
                                    .frame(width: timelineWidth, height: 1)

                                // 2. Measure Ruler
                                measureRulerCanvas(
                                    width: timelineWidth,
                                    measureMs: measureMs
                                )
                                .frame(width: timelineWidth, height: rulerHeight)

                                Rectangle()
                                    .fill(Color.white.opacity(0.12))
                                    .frame(width: timelineWidth, height: 1)

                                // 3. Piano Roll
                                pianoRollCanvas(
                                    width: timelineWidth,
                                    pitchRange: pitchRange,
                                    beatMs: beatMs,
                                    measureMs: measureMs
                                )
                                .frame(width: timelineWidth, height: pianoRollHeight)
                            }

                            // 4. Layout-based horizontal scroll buckets (HStack gives real layout frames for ScrollViewReader!)
                            let bucketCount = max(1, Int(ceil(timelineWidth / scrollBucketWidth)))
                            HStack(spacing: 0) {
                                ForEach(0..<bucketCount, id: \.self) { bucket in
                                    Color.clear
                                        .frame(width: scrollBucketWidth, height: 1)
                                        .id(scrollBucketID(bucket))
                                }
                            }
                            .frame(width: timelineWidth, height: 1, alignment: .leading)
                            .allowsHitTesting(false)

                            // 5. Continuous Vertical Playhead across Spartito + Ruler + Piano Roll
                            playheadOverlay(totalHeight: staffHeight + rulerHeight + pianoRollHeight + 2)
                        }
                        .frame(width: timelineWidth, height: staffHeight + rulerHeight + pianoRollHeight + 2, alignment: .topLeading)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                                .onChanged { value in
                                    isUserScrubbing = true
                                    let clickedMs = timeMsForX(value.location.x)
                                    engine.seek(toTimeMs: clickedMs)
                                }
                                .onEnded { _ in
                                    isUserScrubbing = false
                                }
                        )
                    }
                    .onChange(of: engine.currentStepIndex) { _ in
                        scrollToPlayhead(proxy: proxy, animated: true)
                    }
                    .onChange(of: engine.playheadMs) { _ in
                        scrollToPlayhead(proxy: proxy, animated: !engine.isPlaying)
                    }
                    .onChange(of: engine.loadedFileName) { _ in
                        lastScrolledBucket = -1
                        scrollToPlayhead(proxy: proxy, animated: false)
                    }
                }
            }
        }
    }

    // MARK: - Coordinate & Auto-Scroll Helpers

    private func scrollBucketID(_ bucket: Int) -> String {
        "tutorial-scroll-bucket-\(bucket)"
    }

    private func scrollToPlayhead(proxy: ScrollViewProxy, animated: Bool) {
        guard !isUserScrubbing, engine.hasSong else { return }
        let px = xForTimeMs(engine.playheadMs)
        let bucket = max(0, Int(px / scrollBucketWidth))
        guard bucket != lastScrolledBucket else { return }
        lastScrolledBucket = bucket

        if animated {
            withAnimation(.easeOut(duration: 0.20)) {
                proxy.scrollTo(scrollBucketID(bucket), anchor: UnitPoint(x: 0.25, y: 0.5))
            }
        } else {
            proxy.scrollTo(scrollBucketID(bucket), anchor: UnitPoint(x: 0.25, y: 0.5))
        }
    }

    private func xForTimeMs(_ ms: Double) -> CGFloat {
        leftPad + CGFloat(ms / 1000.0) * pixelsPerSecond
    }

    private func timeMsForX(_ x: CGFloat) -> Double {
        let sec = Double((x - leftPad) / pixelsPerSecond)
        return max(0.0, sec * 1000.0)
    }

    private func computePitchRange() -> ClosedRange<Int> {
        let transposed = engine.trackNotes.compactMap { $0.transposed(octaveOffset: engine.transposeOctaves) }.map(Int.init)
        guard let lo = transposed.min(), let hi = transposed.max() else {
            return 48...72
        }
        var minP = max(21, lo - 3)
        var maxP = min(108, hi + 3)
        // Ensure comfortable vertical span of at least 18 semitones
        if maxP - minP < 18 {
            let deficit = 18 - (maxP - minP)
            minP = max(21, minP - deficit / 2)
            maxP = min(108, minP + 18)
        }
        return minP...maxP
    }

    // MARK: - Grand Staff Geometry (Treble + Bass)

    private static let trebleLineYs: [CGFloat] = [34, 42, 50, 58, 66] // F5, D5, B4, G4, E4
    private static let bassLineYs: [CGFloat] = [92, 100, 108, 116, 124] // A3, F3, D3, B2, G2
    private static let diatonicOffsets: [Int] = [0, 0, 1, 1, 2, 3, 3, 4, 4, 5, 5, 6]

    private func diatonicStep(for midiNote: UInt8) -> Int {
        let octave = Int(midiNote) / 12 - 1
        let pc = Int(midiNote % 12)
        return octave * 7 + Self.diatonicOffsets[pc]
    }

    private func staffY(for midiNote: UInt8) -> (y: CGFloat, isTreble: Bool, diatonic: Int) {
        let d = diatonicStep(for: midiNote)
        if midiNote >= 60 {
            // Treble clef: E4 (d=30) sits on bottom line y=66
            let rawY = 66.0 - CGFloat(d - 30) * 4.0
            return (min(max(10.0, rawY), staffHeight - 10.0), true, d)
        } else {
            // Bass clef: A3 (d=26) sits on top line y=92
            let rawY = 92.0 + CGFloat(26 - d) * 4.0
            return (min(max(10.0, rawY), staffHeight - 10.0), false, d)
        }
    }

    // MARK: - Fixed Left Gutters

    private var grandStaffGutter: some View {
        Canvas { ctx, size in
            // Staff lines extending seamlessly into the gutter
            let lineColor = Color.white.opacity(0.24)
            for y in Self.trebleLineYs + Self.bassLineYs {
                var p = Path()
                p.move(to: CGPoint(x: 10, y: y))
                p.addLine(to: CGPoint(x: size.width, y: y))
                ctx.stroke(p, with: .color(lineColor), lineWidth: 1)
            }

            // Grand staff vertical connector bar
            var brace = Path()
            brace.move(to: CGPoint(x: 10, y: Self.trebleLineYs.first!))
            brace.addLine(to: CGPoint(x: 10, y: Self.bassLineYs.last!))
            ctx.stroke(brace, with: .color(Color.white.opacity(0.65)), lineWidth: 2.2)

            // Treble & Bass Clef glyphs
            let trebleGlyph = Text("𝄞")
                .font(.system(size: 40))
                .foregroundColor(.white.opacity(0.88))
            ctx.draw(trebleGlyph, at: CGPoint(x: 31, y: 50), anchor: .center)

            let bassGlyph = Text("𝄢")
                .font(.system(size: 27))
                .foregroundColor(.white.opacity(0.85))
            ctx.draw(bassGlyph, at: CGPoint(x: 30, y: 106), anchor: .center)

            // Compact section label
            let label = Text("SPARTITO")
                .font(.system(size: 7, weight: .bold, design: .monospaced))
                .foregroundColor(.white.opacity(0.45))
            ctx.draw(label, at: CGPoint(x: 6, y: 9), anchor: .leading)
        }
    }

    private func pianoRollPitchGutter(pitchRange: ClosedRange<Int>) -> some View {
        Canvas { ctx, size in
            let count = max(1, pitchRange.upperBound - pitchRange.lowerBound + 1)
            let rowH = size.height / CGFloat(count)

            for pitch in pitchRange {
                let rowFromTop = pitchRange.upperBound - pitch
                let y = CGFloat(rowFromTop) * rowH
                let pc = NoteName.pitchClass(of: UInt8(pitch))
                let isBlack = pc.isBlackKey

                let rowRect = CGRect(x: 0, y: y, width: size.width, height: rowH)
                ctx.fill(
                    Path(rowRect),
                    with: .color(isBlack ? Color(white: 0.08) : Color(white: 0.16))
                )

                // Right mini piano key cap
                let capRect = CGRect(
                    x: size.width - (isBlack ? 10 : 14),
                    y: y + 0.5,
                    width: isBlack ? 10 : 14,
                    height: max(1, rowH - 1)
                )
                ctx.fill(
                    Path(capRect),
                    with: .color(isBlack ? Color.black : Color.white.opacity(0.75))
                )

                if pc == .c || pitch == pitchRange.lowerBound || pitch == pitchRange.upperBound {
                    let lbl = Text(NoteName.formatMIDINote(UInt8(pitch)))
                        .font(.system(size: min(9, max(6.5, rowH * 0.85)), weight: pc == .c ? .bold : .medium, design: .monospaced))
                        .foregroundColor(pc == .c ? .cyan : .secondary)
                    ctx.draw(lbl, at: CGPoint(x: 5, y: y + rowH * 0.5), anchor: .leading)
                }

                // Subtle separator below C rows
                if pc == .c {
                    var sep = Path()
                    sep.move(to: CGPoint(x: 0, y: y + rowH))
                    sep.addLine(to: CGPoint(x: size.width, y: y + rowH))
                    ctx.stroke(sep, with: .color(Color.white.opacity(0.16)), lineWidth: 0.75)
                }
            }
        }
    }

    // MARK: - 1. Grand Staff Canvas

    private func grandStaffCanvas(width: CGFloat, measureMs: Double) -> some View {
        let currentIdx = engine.currentStepIndex
        let completed = engine.isCompleted
        let matched = engine.matchedNotes
        let octaveOffset = engine.transposeOctaves
        let showPreview = engine.showNextStepPreview
        let steps = engine.steps
        let notes = engine.trackNotes
        let stepMap = engine.noteToStepIndex

        return Canvas { ctx, size in
            // Subtle background tint for Current Step & Next Step columns
            if !completed, currentIdx < steps.count {
                let curX = xForTimeMs(steps[currentIdx].timestampMs)
                let band = CGRect(x: curX - 14, y: 0, width: 28, height: size.height)
                ctx.fill(Path(band), with: .color(Color.green.opacity(0.11)))

                if showPreview && currentIdx + 1 < steps.count {
                    let nextX = xForTimeMs(steps[currentIdx + 1].timestampMs)
                    let nextBand = CGRect(x: nextX - 12, y: 0, width: 24, height: size.height)
                    ctx.fill(Path(nextBand), with: .color(Color.cyan.opacity(0.08)))
                }
            }

            // Staff horizontal lines (Treble + Bass)
            let staffLineColor = Color.white.opacity(0.24)
            for y in Self.trebleLineYs + Self.bassLineYs {
                var p = Path()
                p.move(to: CGPoint(x: 0, y: y))
                p.addLine(to: CGPoint(x: size.width, y: y))
                ctx.stroke(p, with: .color(staffLineColor), lineWidth: 1)
            }

            // Measure barlines across both staves
            var barMs = 0.0
            let maxMs = max(engine.totalDurationMs + measureMs, measureMs)
            while barMs <= maxMs {
                let bx = xForTimeMs(barMs)
                if bx >= 0 && bx <= size.width {
                    var barPath = Path()
                    barPath.move(to: CGPoint(x: bx, y: Self.trebleLineYs.first!))
                    barPath.addLine(to: CGPoint(x: bx, y: Self.bassLineYs.last!))
                    ctx.stroke(barPath, with: .color(Color.white.opacity(0.16)), lineWidth: 1)
                }
                barMs += measureMs
            }

            // Render every notehead, ledger line, accidental, and stem
            for smfNote in notes {
                guard let midiNote = smfNote.transposed(octaveOffset: octaveOffset) else { continue }
                let x = xForTimeMs(smfNote.startMs)
                let (y, isTreble, d) = staffY(for: midiNote)
                let stepIdx = stepMap[smfNote.id] ?? -1

                let isCurrent = !completed && (stepIdx == currentIdx)
                let isNext = !completed && showPreview && (stepIdx == currentIdx + 1)
                let isPast = completed || (stepIdx >= 0 && stepIdx < currentIdx)
                let isMatched = isCurrent && matched.contains(midiNote)

                let noteColor: Color
                if isMatched {
                    noteColor = .white
                } else if isCurrent {
                    noteColor = Color(red: 0.14, green: 0.94, blue: 0.36)
                } else if isNext {
                    noteColor = Color(red: 0.12, green: 0.88, blue: 1.0)
                } else if isPast {
                    noteColor = Color.white.opacity(0.36)
                } else {
                    noteColor = Color.white.opacity(0.88)
                }

                // Glow halo behind Current or Next notes
                if isCurrent || isNext {
                    let haloRadius: CGFloat = isCurrent ? 11.5 : 9.0
                    let haloRect = CGRect(x: x - haloRadius, y: y - haloRadius, width: haloRadius * 2, height: haloRadius * 2)
                    ctx.fill(
                        Path(ellipseIn: haloRect),
                        with: .color(noteColor.opacity(isCurrent ? 0.30 : 0.22))
                    )
                }

                // Ledger lines (Middle C4, above Treble F5, below Bass G2)
                let ledgerColor = (isCurrent || isNext) ? noteColor.opacity(0.75) : Color.white.opacity(0.45)
                if isTreble {
                    if d <= 28 {
                        for ld in stride(from: 28, through: d, by: -2) {
                            let ly = 66.0 - CGFloat(ld - 30) * 4.0
                            var lp = Path()
                            lp.move(to: CGPoint(x: x - 8.5, y: ly))
                            lp.addLine(to: CGPoint(x: x + 8.5, y: ly))
                            ctx.stroke(lp, with: .color(ledgerColor), lineWidth: 1.1)
                        }
                    } else if d >= 40 {
                        for ld in stride(from: 40, through: d, by: 2) {
                            let ly = 66.0 - CGFloat(ld - 30) * 4.0
                            var lp = Path()
                            lp.move(to: CGPoint(x: x - 8.5, y: ly))
                            lp.addLine(to: CGPoint(x: x + 8.5, y: ly))
                            ctx.stroke(lp, with: .color(ledgerColor), lineWidth: 1.1)
                        }
                    }
                } else if d <= 16 {
                    for ld in stride(from: 16, through: d, by: -2) {
                        let ly = 92.0 + CGFloat(26 - ld) * 4.0
                        if ly <= size.height - 4 {
                            var lp = Path()
                            lp.move(to: CGPoint(x: x - 8.5, y: ly))
                            lp.addLine(to: CGPoint(x: x + 8.5, y: ly))
                            ctx.stroke(lp, with: .color(ledgerColor), lineWidth: 1.1)
                        }
                    }
                }

                // Sharp accidental for black keys
                if NoteName.pitchClass(of: midiNote).isBlackKey {
                    let sharp = Text("♯")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(noteColor)
                    ctx.draw(sharp, at: CGPoint(x: x - 9.5, y: y - 0.5), anchor: .center)
                }

                // Notehead (tilted oval; hollow for half/whole notes >= 1.75 beats)
                let isWhole = smfNote.durationBeats >= 3.5
                let isHollow = smfNote.durationBeats >= 1.75
                let headRect = CGRect(x: -5.0, y: -3.5, width: 10.0, height: 7.0)
                let headTransform = CGAffineTransform(translationX: x, y: y)
                    .rotated(by: -0.26)
                let headPath = Path(ellipseIn: headRect).applying(headTransform)

                if isHollow {
                    ctx.fill(headPath, with: .color(Color(white: 0.08)))
                    ctx.stroke(headPath, with: .color(noteColor), lineWidth: 1.8)
                } else {
                    ctx.fill(headPath, with: .color(noteColor))
                }

                // Stem (omitted for whole notes)
                if !isWhole {
                    let stemUp = isTreble ? (d < 34) : (d < 22)
                    let stemLen: CGFloat = 23
                    let stemX = stemUp ? (x + 4.4) : (x - 4.4)
                    let stemEndY = stemUp ? (y - stemLen) : (y + stemLen)
                    var stem = Path()
                    stem.move(to: CGPoint(x: stemX, y: y))
                    stem.addLine(to: CGPoint(x: stemX, y: stemEndY))
                    ctx.stroke(stem, with: .color(noteColor.opacity(0.9)), lineWidth: 1.3)

                    // Eighth-note flag for short notes (<= 0.65 beats)
                    if smfNote.durationBeats <= 0.65 {
                        var flag = Path()
                        flag.move(to: CGPoint(x: stemX, y: stemEndY))
                        if stemUp {
                            flag.addQuadCurve(
                                to: CGPoint(x: stemX + 7.0, y: stemEndY + 10.0),
                                control: CGPoint(x: stemX + 7.5, y: stemEndY + 3.0)
                            )
                        } else {
                            flag.addQuadCurve(
                                to: CGPoint(x: stemX + 7.0, y: stemEndY - 10.0),
                                control: CGPoint(x: stemX + 7.5, y: stemEndY - 3.0)
                            )
                        }
                        ctx.stroke(flag, with: .color(noteColor.opacity(0.9)), lineWidth: 1.5)
                    }
                }
            }
        }
    }

    // MARK: - 2. Measure Ruler

    private func measureRulerCanvas(width: CGFloat, measureMs: Double) -> some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.10)))

            var barIndex = 1
            var barMs = 0.0
            let maxMs = max(engine.totalDurationMs + measureMs, measureMs)
            while barMs <= maxMs {
                let bx = xForTimeMs(barMs)
                if bx >= 0 && bx <= size.width {
                    var tick = Path()
                    tick.move(to: CGPoint(x: bx, y: 0))
                    tick.addLine(to: CGPoint(x: bx, y: size.height))
                    ctx.stroke(tick, with: .color(Color.white.opacity(0.22)), lineWidth: 1)

                    let label = Text("\(barIndex)")
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .foregroundColor(.secondary)
                    ctx.draw(label, at: CGPoint(x: bx + 4, y: size.height * 0.5), anchor: .leading)
                }
                barMs += measureMs
                barIndex += 1
            }
        }
    }

    // MARK: - 3. Piano Roll Canvas

    private func pianoRollCanvas(
        width: CGFloat,
        pitchRange: ClosedRange<Int>,
        beatMs: Double,
        measureMs: Double
    ) -> some View {
        let currentIdx = engine.currentStepIndex
        let completed = engine.isCompleted
        let matched = engine.matchedNotes
        let octaveOffset = engine.transposeOctaves
        let showPreview = engine.showNextStepPreview
        let steps = engine.steps
        let notes = engine.trackNotes
        let stepMap = engine.noteToStepIndex

        return Canvas { ctx, size in
            let pitchCount = max(1, pitchRange.upperBound - pitchRange.lowerBound + 1)
            let rowH = size.height / CGFloat(pitchCount)

            // Horizontal semitone grid rows
            for pitch in pitchRange {
                let rowFromTop = pitchRange.upperBound - pitch
                let y = CGFloat(rowFromTop) * rowH
                let pc = NoteName.pitchClass(of: UInt8(pitch))
                let rect = CGRect(x: 0, y: y, width: size.width, height: rowH)
                ctx.fill(
                    Path(rect),
                    with: .color(pc.isBlackKey ? Color(white: 0.055) : Color(white: 0.095))
                )
                if pc == .c {
                    var cLine = Path()
                    cLine.move(to: CGPoint(x: 0, y: y + rowH))
                    cLine.addLine(to: CGPoint(x: size.width, y: y + rowH))
                    ctx.stroke(cLine, with: .color(Color.white.opacity(0.14)), lineWidth: 0.75)
                }
            }

            // Vertical beat & measure grid lines
            var tMs = 0.0
            let maxMs = max(engine.totalDurationMs + measureMs, measureMs)
            while tMs <= maxMs {
                let gx = xForTimeMs(tMs)
                if gx >= 0 && gx <= size.width {
                    let isBar = abs(tMs.truncatingRemainder(dividingBy: measureMs)) < 1.0
                    var vLine = Path()
                    vLine.move(to: CGPoint(x: gx, y: 0))
                    vLine.addLine(to: CGPoint(x: gx, y: size.height))
                    ctx.stroke(
                        vLine,
                        with: .color(isBar ? Color.white.opacity(0.18) : Color.white.opacity(0.06)),
                        lineWidth: isBar ? 1.0 : 0.6
                    )
                }
                tMs += beatMs
            }

            // Subtle column highlights for Current & Next steps
            if !completed, currentIdx < steps.count {
                let curX = xForTimeMs(steps[currentIdx].timestampMs)
                ctx.fill(
                    Path(CGRect(x: curX - 10, y: 0, width: 20, height: size.height)),
                    with: .color(Color.green.opacity(0.08))
                )
                if showPreview && currentIdx + 1 < steps.count {
                    let nextX = xForTimeMs(steps[currentIdx + 1].timestampMs)
                    ctx.fill(
                        Path(CGRect(x: nextX - 9, y: 0, width: 18, height: size.height)),
                        with: .color(Color.cyan.opacity(0.06))
                    )
                }
            }

            // Draw note bars
            for smfNote in notes {
                guard let midiNote = smfNote.transposed(octaveOffset: octaveOffset) else { continue }
                let pitch = Int(midiNote)
                guard pitchRange.contains(pitch) else { continue }

                let rowFromTop = pitchRange.upperBound - pitch
                let x = xForTimeMs(smfNote.startMs)
                let barW = max(12.0, CGFloat(smfNote.durationMs / 1000.0) * pixelsPerSecond - 2.0)
                let y = CGFloat(rowFromTop) * rowH + 1.0
                let barH = max(3.5, rowH - 2.0)
                let barRect = CGRect(x: x, y: y, width: barW, height: barH)
                let corner = min(3.5, barH * 0.4)
                let barPath = Path(roundedRect: barRect, cornerRadius: corner)

                let stepIdx = stepMap[smfNote.id] ?? -1
                let isCurrent = !completed && (stepIdx == currentIdx)
                let isNext = !completed && showPreview && (stepIdx == currentIdx + 1)
                let isPast = completed || (stepIdx >= 0 && stepIdx < currentIdx)
                let isMatched = isCurrent && matched.contains(midiNote)

                let fillColor: Color
                let strokeColor: Color
                if isMatched {
                    fillColor = .white
                    strokeColor = Color.green
                } else if isCurrent {
                    fillColor = Color(red: 0.14, green: 0.92, blue: 0.36)
                    strokeColor = .white.opacity(0.85)
                } else if isNext {
                    fillColor = Color(red: 0.12, green: 0.84, blue: 0.98).opacity(0.88)
                    strokeColor = Color.cyan
                } else if isPast {
                    fillColor = Color.green.opacity(0.24)
                    strokeColor = Color.green.opacity(0.35)
                } else {
                    fillColor = Color(red: 0.28, green: 0.44, blue: 0.82).opacity(0.68)
                    strokeColor = Color.white.opacity(0.22)
                }

                ctx.fill(barPath, with: .color(fillColor))
                ctx.stroke(barPath, with: .color(strokeColor), lineWidth: (isCurrent || isNext) ? 1.3 : 0.6)

                // Note label inside bar when readable
                if barH >= 7.5 && barW >= 24 {
                    let lbl = Text(NoteName.formatMIDINote(midiNote))
                        .font(.system(size: min(9, barH - 1.5), weight: (isCurrent || isNext) ? .bold : .medium, design: .monospaced))
                        .foregroundColor((isCurrent || isMatched || isNext) ? .black : .white.opacity(0.9))
                    ctx.draw(lbl, at: CGPoint(x: x + 4, y: y + barH * 0.5), anchor: .leading)
                }
            }
        }
    }

    // MARK: - Continuous Vertical Playhead

    private func playheadOverlay(totalHeight: CGFloat) -> some View {
        let px = xForTimeMs(engine.playheadMs)
        let headColor: Color = engine.isPlaying ? .orange : .green

        return ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(headColor.opacity(0.92))
                .frame(width: 2, height: totalHeight)
                .shadow(color: headColor.opacity(0.8), radius: 4)
                .offset(x: px - 1, y: 0)

            // Playhead top cap triangle
            Path { p in
                p.move(to: CGPoint(x: px - 6, y: 0))
                p.addLine(to: CGPoint(x: px + 6, y: 0))
                p.addLine(to: CGPoint(x: px, y: 8))
                p.closeSubpath()
            }
            .fill(headColor)
        }
        .allowsHitTesting(false)
    }
}
