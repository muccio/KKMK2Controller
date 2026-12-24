import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    var onWillTerminate: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Ensure the standalone SwiftPM/app bundle activates properly as a foreground GUI app
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationWillTerminate(_ notification: Notification) {
        onWillTerminate?()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct KKMK2ControllerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var coordinator = AppCoordinator()

    var body: some Scene {
        WindowGroup("Komplete Kontrol MK2 Controller") {
            ContentView(coordinator: coordinator)
                .frame(minWidth: 1040, minHeight: 700)
                .preferredColorScheme(.dark)
                .onAppear {
                    appDelegate.onWillTerminate = { [weak coordinator] in
                        coordinator?.hidController.clearLEDsSynchronously()
                    }
                }
        }
        .defaultSize(width: 1160, height: 780)
        .windowStyle(.titleBar)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .undoRedo) {
                Button("Annulla Modifica MIDI") {
                    coordinator.tutorialEngine.undo()
                }
                .keyboardShortcut("z", modifiers: [.command])
                .disabled(!coordinator.tutorialEngine.canUndo)

                Button("Ripristina Modifica MIDI") {
                    coordinator.tutorialEngine.redo()
                }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!coordinator.tutorialEngine.canRedo)
            }
            CommandMenu("MIDI") {
                Button("All Notes Off (Panic)") {
                    coordinator.panicAllNotesOff()
                }
                .keyboardShortcut(".", modifiers: [.command])

                Button("Reset Luci Light Guide") {
                    coordinator.resetLEDs()
                }
                .keyboardShortcut("k", modifiers: [.command])

                Divider()

                Button("Open MIDI File…") {
                    coordinator.appMode = .tutorial
                    coordinator.tutorialEngine.openFilePanel()
                }
                .keyboardShortcut("o", modifiers: [.command])

                Button("Esporta MIDI Modificato…") {
                    if coordinator.tutorialEngine.hasSong {
                        coordinator.tutorialEngine.saveEditedMIDIFile()
                    }
                }
                .keyboardShortcut("s", modifiers: [.command])
                .disabled(!coordinator.tutorialEngine.hasSong)

                Divider()

                Button("Play / Pause Tutorial") {
                    if coordinator.appMode == .tutorial {
                        coordinator.tutorialEngine.togglePlayPause()
                    }
                }
                .keyboardShortcut("p", modifiers: [.command])

                Button("Attiva / Disattiva Edit Mode") {
                    if coordinator.appMode == .tutorial && coordinator.tutorialEngine.hasSong {
                        coordinator.tutorialEngine.isEditMode.toggle()
                    }
                }
                .keyboardShortcut("e", modifiers: [.command])

                Button("Disabilita / Riabilita Note Selezionate") {
                    if coordinator.tutorialEngine.isEditMode {
                        coordinator.tutorialEngine.toggleDisableSelectedNotes()
                    }
                }
                .keyboardShortcut("m", modifiers: [.command])
                .disabled(!coordinator.tutorialEngine.isEditMode || coordinator.tutorialEngine.selectedNoteIDs.isEmpty)

                Button("Elimina Note Selezionate") {
                    if coordinator.tutorialEngine.isEditMode {
                        coordinator.tutorialEngine.deleteSelectedNotes()
                    }
                }
                .keyboardShortcut(.delete, modifiers: [.command])
                .disabled(!coordinator.tutorialEngine.isEditMode || coordinator.tutorialEngine.selectedNoteIDs.isEmpty)
            }
        }
    }
}
