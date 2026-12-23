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
            CommandMenu("MIDI") {
                Button("All Notes Off (Panic)") {
                    coordinator.panicAllNotesOff()
                }
                .keyboardShortcut(".", modifiers: [.command])

                Button("Clear Light Guide LEDs") {
                    coordinator.clearLEDs()
                }
                .keyboardShortcut("k", modifiers: [.command])

                Divider()

                Button("Open MIDI File…") {
                    coordinator.appMode = .tutorial
                    coordinator.tutorialEngine.openFilePanel()
                }
                .keyboardShortcut("o", modifiers: [.command])

                Button("Play / Pause Tutorial") {
                    if coordinator.appMode == .tutorial {
                        coordinator.tutorialEngine.togglePlayPause()
                    }
                }
                .keyboardShortcut("p", modifiers: [.command])
            }
        }
    }
}
