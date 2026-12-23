import SwiftUI
import AppKit

/// Interactive real-time piano keyboard + MK2 Light Guide LED strip mirroring the exact
/// key range of the active Komplete Kontrol MK2 model (S49 / S61 / S88).
public struct VirtualKeyboardView: View {
    public let model: KKModel
    public let ledStates: [UInt8: KKLEDState]
    public let pressedRawNotes: Set<UInt8>
    public let activeOutputNotes: Set<UInt8>
    public let latchedNotes: Set<UInt8>
    public let onNoteOn: (UInt8) -> Void
    public let onNoteOff: (UInt8) -> Void
    public let onToggleLatch: (UInt8) -> Void

    @State private var activePointerNote: UInt8? = nil

    private struct KeyLayoutItem: Identifiable {
        let note: UInt8
        let isBlack: Bool
        let x: CGFloat
        let width: CGFloat
        let height: CGFloat
        var id: UInt8 { note }
    }

    public init(
        model: KKModel,
        ledStates: [UInt8: KKLEDState],
        pressedRawNotes: Set<UInt8>,
        activeOutputNotes: Set<UInt8>,
        latchedNotes: Set<UInt8>,
        onNoteOn: @escaping (UInt8) -> Void,
        onNoteOff: @escaping (UInt8) -> Void,
        onToggleLatch: @escaping (UInt8) -> Void
    ) {
        self.model = model
        self.ledStates = ledStates
        self.pressedRawNotes = pressedRawNotes
        self.activeOutputNotes = activeOutputNotes
        self.latchedNotes = latchedNotes
        self.onNoteOn = onNoteOn
        self.onNoteOff = onNoteOff
        self.onToggleLatch = onToggleLatch
    }

    public var body: some View {
        GeometryReader { geo in
            let lightGuideHeight: CGFloat = 24
            let spacing: CGFloat = 6
            let keybedHeight = max(100, geo.size.height - lightGuideHeight - spacing)
            let layout = computeLayout(totalWidth: geo.size.width, keybedHeight: keybedHeight)

            VStack(spacing: spacing) {
                // MK2 Light Guide LED Strip (one LED positioned directly above every key)
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color(white: 0.08))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(Color.white.opacity(0.08), lineWidth: 1)
                        )

                    ForEach(layout.allKeys) { item in
                        lightGuideLED(for: item, stripHeight: lightGuideHeight)
                    }
                }
                .frame(width: geo.size.width, height: lightGuideHeight, alignment: .topLeading)

                // Keybed (white keys underneath, black keys overlaid)
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color(white: 0.05))

                    ForEach(layout.whiteKeys) { item in
                        whiteKeyView(item)
                    }
                    ForEach(layout.blackKeys) { item in
                        blackKeyView(item)
                    }
                }
                .frame(width: geo.size.width, height: keybedHeight, alignment: .topLeading)
                .clipped()
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { value in
                            handlePointerChanged(at: value.location, layout: layout)
                        }
                        .onEnded { _ in
                            handlePointerEnded()
                        }
                )
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
    }

    // MARK: - Key Layout Calculation

    private struct KeyboardLayout {
        let whiteKeys: [KeyLayoutItem]
        let blackKeys: [KeyLayoutItem]
        let allKeys: [KeyLayoutItem]
    }

    private func computeLayout(totalWidth: CGFloat, keybedHeight: CGFloat) -> KeyboardLayout {
        let range = model.midiNoteRange
        let whiteNotes = range.filter { !NoteName.pitchClass(of: $0).isBlackKey }
        let whiteCount = max(1, whiteNotes.count)
        let whiteWidth = totalWidth / CGFloat(whiteCount)
        let blackWidth = whiteWidth * 0.62
        let blackHeight = keybedHeight * 0.62

        var whiteItems: [KeyLayoutItem] = []
        var blackItems: [KeyLayoutItem] = []
        var allItems: [KeyLayoutItem] = []

        whiteItems.reserveCapacity(whiteCount)
        allItems.reserveCapacity(range.count)

        var whiteIndex = 0
        for note in range {
            let pc = NoteName.pitchClass(of: note)
            if !pc.isBlackKey {
                let x = CGFloat(whiteIndex) * whiteWidth
                let item = KeyLayoutItem(
                    note: note,
                    isBlack: false,
                    x: x,
                    width: whiteWidth,
                    height: keybedHeight
                )
                whiteItems.append(item)
                allItems.append(item)
                whiteIndex += 1
            } else {
                // Position black key centered on the divider after the previous white key
                let offsetFactor: CGFloat
                switch pc {
                case .cSharp, .fSharp: offsetFactor = -0.06
                case .dSharp, .aSharp: offsetFactor = 0.06
                default: offsetFactor = 0.0
                }
                let centerX = CGFloat(whiteIndex) * whiteWidth + (offsetFactor * whiteWidth)
                let x = centerX - (blackWidth * 0.5)
                let item = KeyLayoutItem(
                    note: note,
                    isBlack: true,
                    x: x,
                    width: blackWidth,
                    height: blackHeight
                )
                blackItems.append(item)
                allItems.append(item)
            }
        }

        return KeyboardLayout(whiteKeys: whiteItems, blackKeys: blackItems, allKeys: allItems)
    }

    // MARK: - Light Guide LED Rendering

    @ViewBuilder
    private func lightGuideLED(for item: KeyLayoutItem, stripHeight: CGFloat) -> some View {
        let state = ledStates[item.note]
        let isLit = (state?.brightness ?? .off) != .off
        let ledWidth = max(3, min(item.width * (item.isBlack ? 0.68 : 0.52), 14))
        let ledHeight: CGFloat = item.isBlack ? 7 : 9
        let centerX = item.x + item.width * 0.5
        let yPos: CGFloat = item.isBlack ? 4 : (stripHeight - ledHeight - 4)

        RoundedRectangle(cornerRadius: 2.5)
            .fill(isLit ? state!.color.swiftUIColor.opacity(state!.brightness.uiOpacity) : Color.white.opacity(0.08))
            .overlay(
                RoundedRectangle(cornerRadius: 2.5)
                    .stroke(isLit ? Color.white.opacity(0.45 * state!.brightness.uiOpacity) : Color.clear, lineWidth: 0.5)
            )
            .shadow(
                color: isLit ? state!.color.swiftUIColor.opacity(0.85 * state!.brightness.uiOpacity) : .clear,
                radius: state?.brightness == .bright ? 6 : 3
            )
            .frame(width: ledWidth, height: ledHeight)
            .position(x: centerX, y: yPos + ledHeight * 0.5)
    }

    // MARK: - Piano Key Views

    @ViewBuilder
    private func whiteKeyView(_ item: KeyLayoutItem) -> some View {
        let isPressed = pressedRawNotes.contains(item.note)
        let isOutput = activeOutputNotes.contains(item.note)
        let isLatched = latchedNotes.contains(item.note)
        let led = ledStates[item.note]
        let isLit = (led?.brightness ?? .off) != .off
        let isC = NoteName.pitchClass(of: item.note) == .c

        ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 3)
                .fill(
                    LinearGradient(
                        colors: isPressed
                            ? [Color(white: 0.72), Color(white: 0.84)]
                            : [Color(white: 0.96), Color(white: 0.87)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

            // Subtle Light Guide tint wash at bottom edge of white key
            if isLit, let led {
                RoundedRectangle(cornerRadius: 3)
                    .fill(led.color.swiftUIColor.opacity(isPressed ? 0.42 : 0.20 * led.brightness.uiOpacity))
            }

            if isOutput && !isPressed {
                // Visual cue when another key quantized onto this pitch
                RoundedRectangle(cornerRadius: 3)
                    .stroke(Color.cyan, lineWidth: 2)
            }

            RoundedRectangle(cornerRadius: 3)
                .stroke(Color.black.opacity(0.65), lineWidth: 0.75)

            VStack(spacing: 2) {
                if isLatched {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 5, height: 5)
                }
                if isC || isPressed || item.note == model.baseMIDINote {
                    Text(NoteName.formatMIDINote(item.note))
                        .font(.system(size: model == .s88 ? 7 : 9, weight: isPressed ? .bold : .medium, design: .monospaced))
                        .foregroundColor(isPressed ? .black : Color.black.opacity(0.55))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
            }
            .padding(.bottom, 5)
        }
        .frame(width: max(4, item.width - 0.5), height: item.height)
        .offset(x: item.x, y: isPressed ? 2 : 0)
    }

    @ViewBuilder
    private func blackKeyView(_ item: KeyLayoutItem) -> some View {
        let isPressed = pressedRawNotes.contains(item.note)
        let isOutput = activeOutputNotes.contains(item.note)
        let isLatched = latchedNotes.contains(item.note)
        let led = ledStates[item.note]
        let isLit = (led?.brightness ?? .off) != .off

        ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 2.5)
                .fill(
                    LinearGradient(
                        colors: isPressed
                            ? [Color(white: 0.25), Color(white: 0.14)]
                            : [Color(white: 0.18), Color(white: 0.06)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

            if isLit, let led {
                RoundedRectangle(cornerRadius: 2.5)
                    .fill(led.color.swiftUIColor.opacity(isPressed ? 0.55 : 0.30 * led.brightness.uiOpacity))
            }

            if isOutput && !isPressed {
                RoundedRectangle(cornerRadius: 2.5)
                    .stroke(Color.cyan, lineWidth: 1.5)
            } else {
                RoundedRectangle(cornerRadius: 2.5)
                    .stroke(Color.black, lineWidth: 0.75)
            }

            if isLatched {
                Circle()
                    .fill(Color.orange)
                    .frame(width: 4, height: 4)
                    .padding(.bottom, 5)
            }
        }
        .shadow(color: Color.black.opacity(0.45), radius: 2, x: 0, y: 2)
        .frame(width: max(3, item.width), height: item.height)
        .offset(x: item.x, y: isPressed ? 2 : 0)
    }

    // MARK: - Hit Testing & Pointer Handling

    private func hitTest(point: CGPoint, layout: KeyboardLayout) -> UInt8? {
        // Black keys sit on top — test them first
        for key in layout.blackKeys {
            let rect = CGRect(x: key.x, y: 0, width: key.width, height: key.height)
            if rect.contains(point) {
                return key.note
            }
        }
        for key in layout.whiteKeys {
            let rect = CGRect(x: key.x, y: 0, width: key.width, height: key.height)
            if rect.contains(point) {
                return key.note
            }
        }
        return nil
    }

    private func handlePointerChanged(at location: CGPoint, layout: KeyboardLayout) {
        let hit = hitTest(point: location, layout: layout)
        guard hit != activePointerNote else { return }

        let shiftHeld = NSEvent.modifierFlags.contains(.shift)

        if shiftHeld {
            // Shift-click toggles latched notes for easy multi-note chord testing without hardware
            if let note = hit, activePointerNote == nil {
                activePointerNote = note
                onToggleLatch(note)
            }
            return
        }

        if let prev = activePointerNote, !latchedNotes.contains(prev) {
            onNoteOff(prev)
        }
        activePointerNote = hit
        if let next = hit {
            onNoteOn(next)
        }
    }

    private func handlePointerEnded() {
        if let prev = activePointerNote {
            if !latchedNotes.contains(prev) {
                onNoteOff(prev)
            }
            activePointerNote = nil
        }
    }
}
