import SwiftUI
import CoreMIDI

public struct ContentView: View {
    @ObservedObject public var coordinator: AppCoordinator
    @ObservedObject private var scaleEngine: ScaleEngine
    @ObservedObject private var tutorialEngine: TutorialEngine

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        self._scaleEngine = ObservedObject(wrappedValue: coordinator.scaleEngine)
        self._tutorialEngine = ObservedObject(wrappedValue: coordinator.tutorialEngine)
    }

    public var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider().background(Color.white.opacity(0.12))

            if let hidError = coordinator.hidController.lastHIDError {
                hidWarningBanner(hidError)
            }

            if coordinator.appMode == .tutorial {
                TutorialVisualizerView(engine: tutorialEngine)
                    .padding(.horizontal, 16)
                    .padding(.top, 10)

                if tutorialEngine.isEditMode && tutorialEngine.hasSong {
                    tutorialEditToolbar
                        .padding(.horizontal, 16)
                        .padding(.top, 6)
                }
            }

            keyboardSection
                .padding(.horizontal, 16)
                .padding(.top, coordinator.appMode == .tutorial ? 8 : 12)
                .padding(.bottom, 8)

            Divider().background(Color.white.opacity(0.12))

            bottomPanel
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(Color(white: 0.11))
        }
        .background(Color(white: 0.09))
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack(spacing: 12) {
            // Connection status badge + Mock model / override menu
            Menu {
                Section("Mock / Preview Keyboard Model") {
                    ForEach(KKModel.allCases) { model in
                        Button {
                            coordinator.hidController.mockModel = model
                        } label: {
                            HStack {
                                Text("\(model.shortName) (\(model.keyCount) keys)")
                                if coordinator.hidController.mockModel == model {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
                if coordinator.hidController.hardwareModel != nil {
                    Divider()
                    Toggle("Force Mock Mode", isOn: Binding(
                        get: { coordinator.hidController.forceMockMode },
                        set: { coordinator.hidController.forceMockMode = $0 }
                    ))
                }
            } label: {
                HStack(spacing: 7) {
                    Circle()
                        .fill(coordinator.hidController.connectionState.isHardwareConnected ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)
                        .shadow(
                            color: coordinator.hidController.connectionState.isHardwareConnected ? .green : .orange,
                            radius: 4
                        )
                    Text(coordinator.hidController.connectionState.badgeText)
                        .font(.system(size: 12, weight: .semibold))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color(white: 0.16))
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(Color.white.opacity(0.10), lineWidth: 1)
                )
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            // MIDI Input Picker
            HStack(spacing: 6) {
                Text("MIDI In:")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.secondary)

                Picker("", selection: Binding<MIDIUniqueID?>(
                    get: { coordinator.midiEngine.selectedSourceID },
                    set: { coordinator.midiEngine.selectSource(id: $0) }
                )) {
                    Text("Virtual Keyboard Only").tag(MIDIUniqueID?.none)
                    ForEach(coordinator.midiEngine.availableSources) { src in
                        Text(src.name).tag(Optional(src.id))
                    }
                }
                .labelsHidden()
                .frame(width: 205)

                Button {
                    coordinator.midiEngine.refreshSources(allowAutoConnect: false)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.borderless)
                .help("Refresh MIDI Inputs")
            }

            // Virtual MIDI Out Status + Live Thru Toggle (prevents double-triggering in Kontakt!)
            Button {
                coordinator.liveMIDIThruEnabled.toggle()
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(coordinator.midiEngine.virtualSourceActive
                              ? (coordinator.liveMIDIThruEnabled ? Color.cyan : Color.gray)
                              : Color.red)
                        .frame(width: 7, height: 7)
                    Text("Out Thru: \(coordinator.liveMIDIThruEnabled ? "ON" : "OFF")")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundColor(coordinator.liveMIDIThruEnabled ? .cyan : .secondary)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(coordinator.liveMIDIThruEnabled ? Color.cyan.opacity(0.14) : Color(white: 0.15))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(coordinator.liveMIDIThruEnabled ? Color.cyan.opacity(0.45) : Color.white.opacity(0.08), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .help("Invia le note live su \"\(MIDIEngine.virtualOutName)\". Tienilo OFF se Kontakt riceve già direttamente la Komplete Kontrol MK2 per evitare note doppie; attivalo (e disattiva la porta hardware in Kontakt) quando usi il Quantizer.")

            Spacer()

            // Mode Segmented Control
            Picker("Mode", selection: $coordinator.appMode) {
                ForEach(AppMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 245)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(white: 0.12))
    }

    private func hidWarningBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.yellow)
            Text(message)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.white.opacity(0.92))
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(Color.orange.opacity(0.22))
    }

    // MARK: - Center Virtual Keyboard Section

    private var keyboardSection: some View {
        let model = coordinator.hidController.activeModel
        let range = model.midiNoteRange
        let isTutorial = (coordinator.appMode == .tutorial)

        return VStack(spacing: 6) {
            HStack(spacing: 12) {
                Text("\(model.displayName)  •  \(NoteName.formatMIDINote(range.lowerBound)) – \(NoteName.formatMIDINote(range.upperBound)) (\(model.keyCount) keys)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.secondary)

                Spacer()

                Text(coordinator.lastNoteMonitorText)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundColor(.cyan)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Color.white.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 4))

                if !coordinator.latchedVirtualNotes.isEmpty {
                    Button("Release Latched (\(coordinator.latchedVirtualNotes.count))") {
                        coordinator.releaseAllLatchedVirtualNotes()
                    }
                    .controlSize(.small)
                }

                Button {
                    coordinator.resetLEDs()
                } label: {
                    Label("Reset Luci", systemImage: "lightbulb.slash")
                }
                .controlSize(.small)
                .help("Spegne e resetta forzatamente tutti i LED della Light Guide hardware")

                if coordinator.ledsSuppressed {
                    Button {
                        coordinator.restoreLEDs()
                    } label: {
                        Label("Accendi Luci", systemImage: "lightbulb.fill")
                    }
                    .controlSize(.small)
                    .tint(.green)
                }

                Button("Panic (All Notes Off)") {
                    coordinator.panicAllNotesOff()
                }
                .controlSize(.small)
            }

            VirtualKeyboardView(
                model: model,
                ledStates: coordinator.hidController.ledStates,
                pressedRawNotes: coordinator.pressedRawNotes,
                activeOutputNotes: isTutorial
                    ? coordinator.activeOutputNotes.union(tutorialEngine.activePlaybackNotes)
                    : coordinator.activeOutputNotes,
                latchedNotes: coordinator.latchedVirtualNotes,
                onNoteOn: { coordinator.virtualKeyDown($0) },
                onNoteOff: { coordinator.virtualKeyUp($0) },
                onToggleLatch: { coordinator.toggleVirtualKeyLatch($0) }
            )
            .frame(minHeight: isTutorial ? 132 : 175, maxHeight: isTutorial ? 160 : 230)

            HStack {
                Text(isTutorial
                     ? (tutorialEngine.isEditMode
                        ? "EDIT MODE: Clicca/trascina note sul Piano Roll (sposta altezza e tempo) • Bordo destro = durata • Option+clic = disabilita • Doppio clic = aggiungi nota"
                        : "Clicca sullo spartito o sul piano roll per selezionare il punto • Clicca/trascina i tasti (Shift+clic per accordi)")
                     : "Click or drag keys to audition • Shift-click keys to latch chords")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                Spacer()
                if coordinator.hidController.connectionState.isHardwareConnected {
                    Text("HID Frames: \(coordinator.hidController.framesSentCount)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(.secondary)
                }
            }
        }
    }

    // MARK: - Bottom Panel

    @ViewBuilder
    private var bottomPanel: some View {
        switch coordinator.appMode {
        case .scale:
            scaleModePanel
        case .tutorial:
            tutorialModePanel
        }
    }

    // MARK: - Scale & Quantize Controls

    private var scaleModePanel: some View {
        HStack(alignment: .top, spacing: 24) {
            VStack(alignment: .leading, spacing: 12) {
                Text("SCALE & QUANTIZER")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.secondary)

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Root")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                        Picker("Root", selection: $scaleEngine.root) {
                            ForEach(NoteName.allCases) { note in
                                Text(note.displayName).tag(note)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 85)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Scale")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                        Picker("Scale", selection: $scaleEngine.scale) {
                            ForEach(ScaleType.allCases) { scale in
                                Text(scale.rawValue).tag(scale)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 175)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Quantize Mode")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                        Picker("Quantize", selection: $scaleEngine.quantizeMode) {
                            ForEach(QuantizeMode.allCases) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 135)
                    }
                }

                HStack(spacing: 6) {
                    Text("Scale Notes:")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                    ForEach(scaleEngine.scale.intervals, id: \.self) { interval in
                        let pc = (scaleEngine.root.rawValue + interval) % 12
                        let name = NoteName(rawValue: pc)?.displayName ?? ""
                        let isRoot = (interval == 0)
                        Text(name)
                            .font(.system(size: 11, weight: isRoot ? .bold : .medium, design: .monospaced))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                (isRoot
                                    ? scaleEngine.ledTheme.rootColor.swiftUIColor
                                    : scaleEngine.ledTheme.inScaleColor.swiftUIColor)
                                .opacity(0.28)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                }

                Spacer(minLength: 4)

                HStack(spacing: 10) {
                    Button {
                        coordinator.clearLEDs()
                    } label: {
                        Label("Clear LEDs", systemImage: "lightbulb.slash")
                    }

                    if coordinator.ledsSuppressed {
                        Button {
                            coordinator.restoreLEDs()
                        } label: {
                            Label("Restore LEDs", systemImage: "lightbulb.fill")
                        }
                    }
                }
            }
            .frame(maxWidth: 440, alignment: .leading)

            Divider().background(Color.white.opacity(0.10))

            VStack(alignment: .leading, spacing: 10) {
                Text("LIGHT GUIDE COLORS (NI MK2 16-COLOR PALETTE)")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.secondary)

                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                    ledColorRow(
                        title: "Root Notes",
                        color: $scaleEngine.ledTheme.rootColor,
                        brightness: $scaleEngine.ledTheme.rootBrightness,
                        allowOff: false
                    )
                    ledColorRow(
                        title: "In-Scale Notes",
                        color: $scaleEngine.ledTheme.inScaleColor,
                        brightness: $scaleEngine.ledTheme.inScaleBrightness,
                        allowOff: false
                    )
                    ledColorRow(
                        title: "Out-of-Scale",
                        color: $scaleEngine.ledTheme.outOfScaleColor,
                        brightness: $scaleEngine.ledTheme.outOfScaleBrightness,
                        allowOff: true
                    )
                    ledColorRow(
                        title: "Pressed / Active",
                        color: $scaleEngine.ledTheme.pressedColor,
                        brightness: $scaleEngine.ledTheme.pressedBrightness,
                        allowOff: false
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 165)
    }

    @ViewBuilder
    private func ledColorRow(
        title: String,
        color: Binding<KKColor>,
        brightness: Binding<KKBrightness>,
        allowOff: Bool
    ) -> some View {
        GridRow {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 105, alignment: .leading)

            KKColorPickerMenu(selection: color)

            Picker("", selection: brightness) {
                ForEach(allowOff ? KKBrightness.allCases : KKBrightness.allCases.filter { $0 != .off }) { level in
                    Text(level.displayName).tag(level)
                }
            }
            .labelsHidden()
            .frame(width: 92)
        }
    }

    // MARK: - MIDI Tutorial Controls (Transport + Speed + Manual Seek + File/Track)

    private var tutorialModePanel: some View {
        let engine = tutorialEngine

        return VStack(alignment: .leading, spacing: 10) {
            // Row 1: Practice Mode + Edit Mode Toggle + Transport Bar + Manual Position Scrubber
            HStack(spacing: 10) {
                Picker("Pratica", selection: $tutorialEngine.practiceMode) {
                    ForEach(TutorialPracticeMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 205)

                // Edit Mode Toggle
                Toggle(isOn: $tutorialEngine.isEditMode) {
                    Label(engine.hasUnsavedEdits ? "Edit •" : "Edit", systemImage: "pencil")
                        .font(.system(size: 11, weight: .semibold))
                }
                .toggleStyle(.button)
                .tint(engine.isEditMode ? .orange : .gray)
                .disabled(!engine.hasSong)
                .help("Attiva Edit Mode (⌘E) per disabilitare, spostare, modificare o eliminare note dal file MIDI")

                // Transport Controls
                HStack(spacing: 6) {
                    Button {
                        engine.reset()
                    } label: {
                        Image(systemName: "backward.end.fill")
                    }
                    .help("Torna all'inizio")
                    .disabled(!engine.hasSong)

                    Button {
                        engine.stepPrevious()
                    } label: {
                        Image(systemName: "backward.frame.fill")
                    }
                    .help("Step precedente")
                    .disabled(!engine.hasSong || (engine.currentStepIndex == 0 && !engine.isCompleted))

                    Button {
                        engine.togglePlayPause()
                    } label: {
                        Image(systemName: engine.isPlaying ? "pause.fill" : "play.fill")
                            .frame(width: 18)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(engine.isPlaying ? .orange : .green)
                    .help(engine.isPlaying ? "Pausa riproduzione" : "Avvia riproduzione")
                    .disabled(!engine.hasSong)

                    Button {
                        engine.stop()
                    } label: {
                        Image(systemName: "stop.fill")
                    }
                    .help("Stop e reset")
                    .disabled(!engine.hasSong)

                    Button {
                        engine.stepNext()
                    } label: {
                        Image(systemName: "forward.frame.fill")
                    }
                    .help("Step successivo")
                    .disabled(!engine.hasSong || engine.isCompleted)
                }

                // Manual Step / Position Scrubber
                HStack(spacing: 8) {
                    Text(engine.progressLabel)
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .frame(minWidth: 108, alignment: .leading)

                    Slider(
                        value: Binding<Double>(
                            get: {
                                guard !engine.steps.isEmpty else { return 0 }
                                return Double(engine.isCompleted ? engine.steps.count - 1 : engine.currentStepIndex)
                            },
                            set: { newVal in
                                engine.seek(toStep: Int(newVal.rounded()))
                            }
                        ),
                        in: 0...Double(max(1, engine.steps.count - 1))
                    )
                    .disabled(engine.steps.count <= 1)

                    Text("\(engine.formattedPlayheadTime) / \(engine.formattedTotalTime)")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundColor(.secondary)
                        .frame(minWidth: 102, alignment: .trailing)
                }
            }

            // Row 2: Speed Selector + Audio Toggle + Current / Next Note Readout
            HStack(spacing: 12) {
                // Playback Speed Controls
                HStack(spacing: 6) {
                    Text("Velocità:")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.secondary)

                    ForEach(TutorialEngine.speedPresets, id: \.self) { preset in
                        let selected = abs(engine.playbackSpeed - preset) < 0.015
                        Button {
                            engine.playbackSpeed = preset
                        } label: {
                            Text("\(Int(preset * 100))%")
                                .font(.system(size: 10, weight: selected ? .bold : .medium, design: .monospaced))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(selected ? Color.orange.opacity(0.85) : Color(white: 0.18))
                                .foregroundColor(selected ? .black : .primary)
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                        }
                        .buttonStyle(.plain)
                    }

                    Slider(value: $tutorialEngine.playbackSpeed, in: 0.25...1.5, step: 0.05)
                        .frame(width: 96)

                    Text("\(Int((engine.playbackSpeed * 100).rounded()))%")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(.orange)
                        .frame(width: 38, alignment: .trailing)
                }

                Divider().frame(height: 18)

                // Built-in Practice Audio Synth Toggle (OFF by default so it never doubles Kontakt/DAW!)
                Toggle(isOn: $tutorialEngine.audioPreviewEnabled) {
                    Label("Synth", systemImage: engine.audioPreviewEnabled ? "speaker.wave.2.fill" : "speaker.slash.fill")
                        .font(.system(size: 11, weight: .medium))
                }
                .toggleStyle(.button)
                .controlSize(.small)
                .tint(engine.audioPreviewEnabled ? .cyan : .gray)
                .help("Sintetizzatore interno solo per la riproduzione (disattivato di default per non sovrapporsi a Kontakt/DAW)")

                Spacer()

                // Live Current & Next Note Badges
                if !engine.currentExpectedNotes.isEmpty {
                    HStack(spacing: 5) {
                        Text("Attuale:")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.green)
                        ForEach(engine.currentExpectedNotes.sorted(), id: \.self) { note in
                            let matched = engine.matchedNotes.contains(note)
                            Text(NoteName.formatMIDINote(note))
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundColor(.black)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(matched ? Color.white : Color.green)
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                        }
                    }
                }

                if engine.showNextStepPreview && !engine.nextExpectedNotes.isEmpty {
                    HStack(spacing: 4) {
                        Text("Prossima:")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.cyan)
                        ForEach(engine.nextExpectedNotes.sorted(), id: \.self) { note in
                            Text(NoteName.formatMIDINote(note))
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundColor(.cyan)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Color.cyan.opacity(0.16))
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                        }
                    }
                }
            }

            Divider().background(Color.white.opacity(0.08))

            // Row 3: File Loader, Track Picker, Transpose, Chord Tolerance, Lookahead Toggle
            HStack(spacing: 10) {
                Button {
                    engine.openFilePanel()
                } label: {
                    Label("Apri .mid…", systemImage: "folder.badge.plus")
                }
                .controlSize(.small)

                Button("Demo") {
                    engine.loadDemoSong()
                }
                .controlSize(.small)

                if let fileName = engine.loadedFileName {
                    Text(fileName)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(0.07))
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }

                Picker("Track", selection: $tutorialEngine.selectedTrackID) {
                    if engine.trackOptions.isEmpty {
                        Text("Traccia: —").tag(-1)
                    } else {
                        ForEach(engine.trackOptions) { opt in
                            Text(opt.label).tag(opt.id)
                        }
                    }
                }
                .labelsHidden()
                .frame(width: 195)
                .controlSize(.small)
                .disabled(engine.trackOptions.isEmpty)

                Stepper(value: $tutorialEngine.transposeOctaves, in: -3...3) {
                    Text("Ottava: \(engine.transposeOctaves >= 0 ? "+" : "")\(engine.transposeOctaves)")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .frame(width: 72, alignment: .trailing)
                }
                .controlSize(.small)

                HStack(spacing: 4) {
                    Text("Accordo:")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                    Slider(value: $tutorialEngine.chordToleranceMs, in: 0...150, step: 5)
                        .frame(width: 85)
                        .controlSize(.small)
                    Text("\(Int(engine.chordToleranceMs))ms")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .frame(width: 34, alignment: .trailing)
                }

                Button {
                    engine.saveEditedMIDIFile()
                } label: {
                    Label("Esporta .mid…", systemImage: "square.and.arrow.down")
                }
                .controlSize(.small)
                .tint(engine.hasUnsavedEdits ? .orange : .gray)
                .disabled(!engine.hasSong)
                .help("Salva il file MIDI modificato (escludendo le note disabilitate)")

                Spacer()

                Toggle("Prossima (Ciano)", isOn: $tutorialEngine.showNextStepPreview)
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }

            if let error = engine.loadError {
                Text("Errore MIDI: \(error)")
                    .font(.system(size: 11))
                    .foregroundColor(.red)
            }
        }
    }

    // MARK: - Interactive MIDI Edit Mode Toolbar

    private var tutorialEditToolbar: some View {
        let engine = tutorialEngine
        let selected = engine.selectedNotes
        let hasSelection = !selected.isEmpty
        let allDisabled = hasSelection && selected.allSatisfy(\.isDisabled)

        return VStack(spacing: 6) {
            HStack(spacing: 8) {
                // Status / Selection summary
                HStack(spacing: 6) {
                    Image(systemName: "pencil.circle.fill")
                        .foregroundColor(.orange)
                    if let first = selected.first, selected.count == 1 {
                        Text("\(NoteName.formatMIDINote(first.note))")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundColor(first.isDisabled ? .red : .orange)
                        Text(String(format: "@ %.2fs • %dms • vel %d", first.startMs / 1000.0, Int(first.durationMs), first.velocity))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(.secondary)
                        if first.isDisabled {
                            Text("DISABILITATA")
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Color.red.opacity(0.25))
                                .foregroundColor(.red)
                                .clipShape(RoundedRectangle(cornerRadius: 3))
                        }
                    } else if selected.count > 1 {
                        Text("\(selected.count) note selezionate")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.orange)
                    } else {
                        Text("Seleziona una nota sul Piano Roll o Spartito")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                }

                Spacer()

                // Disable / Enable & Delete
                Button {
                    engine.toggleDisableSelectedNotes()
                } label: {
                    Label(allDisabled ? "Riabilita" : "Disabilita", systemImage: allDisabled ? "eye.fill" : "eye.slash.fill")
                }
                .controlSize(.small)
                .disabled(!hasSelection)
                .help("Disabilita o riabilita le note selezionate senza eliminarle (⌘M)")

                Button(role: .destructive) {
                    engine.deleteSelectedNotes()
                } label: {
                    Label("Elimina", systemImage: "trash")
                }
                .controlSize(.small)
                .tint(.red)
                .disabled(!hasSelection)
                .help("Elimina le note selezionate (⌘⌫)")

                Divider().frame(height: 16)

                // Pitch controls
                HStack(spacing: 3) {
                    Text("Nota:")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                    Button("-8va") { engine.nudgeSelectedPitch(-12) }.controlSize(.small).disabled(!hasSelection)
                    Button("−") { engine.nudgeSelectedPitch(-1) }.controlSize(.small).disabled(!hasSelection)
                    Button("+") { engine.nudgeSelectedPitch(1) }.controlSize(.small).disabled(!hasSelection)
                    Button("+8va") { engine.nudgeSelectedPitch(12) }.controlSize(.small).disabled(!hasSelection)
                }

                Divider().frame(height: 16)

                // Time & Duration nudges
                HStack(spacing: 3) {
                    Text("Pos:")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                    Button("◀") { engine.nudgeSelectedTime(deltaMs: -25) }.controlSize(.small).disabled(!hasSelection)
                    Button("▶") { engine.nudgeSelectedTime(deltaMs: 25) }.controlSize(.small).disabled(!hasSelection)
                }

                HStack(spacing: 3) {
                    Text("Dur:")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                    Button("−") { engine.nudgeSelectedDuration(deltaMs: -50) }.controlSize(.small).disabled(!hasSelection)
                    Button("+") { engine.nudgeSelectedDuration(deltaMs: 50) }.controlSize(.small).disabled(!hasSelection)
                }

                HStack(spacing: 3) {
                    Text("Vel:")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                    Button("−") {
                        let cur = Int(selected.first?.velocity ?? 90)
                        engine.setSelectedVelocity(UInt8(max(1, cur - 10)))
                    }.controlSize(.small).disabled(!hasSelection)
                    Button("+") {
                        let cur = Int(selected.first?.velocity ?? 90)
                        engine.setSelectedVelocity(UInt8(min(127, cur + 10)))
                    }.controlSize(.small).disabled(!hasSelection)
                }

                Divider().frame(height: 16)

                // Add note at playhead + Restore all disabled + Undo / Redo + Save
                Button {
                    let pitch: UInt8 = selected.first?.note ?? 60
                    engine.addNote(pitch: pitch, startMs: engine.playheadMs)
                } label: {
                    Label("+ Nota", systemImage: "plus")
                }
                .controlSize(.small)
                .help("Aggiunge una nota alla posizione del playhead (oppure doppio clic sul Piano Roll)")

                if engine.disabledNotesCount > 0 {
                    Button("Riabilita tutte (\(engine.disabledNotesCount))") {
                        engine.enableAllDisabledNotes()
                    }
                    .controlSize(.small)
                }

                HStack(spacing: 3) {
                    Button {
                        engine.undo()
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                    }
                    .controlSize(.small)
                    .disabled(!engine.canUndo)
                    .help("Annulla (⌘Z)")

                    Button {
                        engine.redo()
                    } label: {
                        Image(systemName: "arrow.uturn.forward")
                    }
                    .controlSize(.small)
                    .disabled(!engine.canRedo)
                    .help("Ripristina (⇧⌘Z)")
                }

                Button {
                    engine.saveEditedMIDIFile()
                } label: {
                    Label("Salva", systemImage: "square.and.arrow.down.fill")
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .help("Esporta file MIDI modificato (⌘S)")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.orange.opacity(0.11))
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .stroke(Color.orange.opacity(0.35), lineWidth: 1)
        )
    }
}

// MARK: - NI MK2 Palette Swatch Picker

private struct KKColorPickerMenu: View {
    @Binding var selection: KKColor

    var body: some View {
        Menu {
            ForEach(KKColor.allCases) { color in
                Button {
                    selection = color
                } label: {
                    HStack {
                        Image(systemName: selection == color ? "checkmark.circle.fill" : "circle.fill")
                        Text(color.displayName)
                    }
                }
            }
        } label: {
            HStack(spacing: 7) {
                Circle()
                    .fill(selection.swiftUIColor)
                    .frame(width: 11, height: 11)
                    .overlay(Circle().stroke(Color.white.opacity(0.45), lineWidth: 0.75))
                Text(selection.displayName)
                    .font(.system(size: 12))
                    .frame(width: 82, alignment: .leading)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color(white: 0.18))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color.white.opacity(0.10), lineWidth: 1)
            )
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }
}
