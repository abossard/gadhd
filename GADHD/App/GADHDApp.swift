import AppKit
import SwiftUI

enum GADHDWindowID {
    static let settings = "gadhd-settings"
}

@main
struct GADHDApp: App {
    @NSApplicationDelegateAdaptor(GADHDAppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        Window("GADHD Settings", id: GADHDWindowID.settings) {
            SettingsView(model: appDelegate.model)
        }
        .defaultLaunchBehavior(.suppressed)
        .windowResizability(.contentSize)
        .restorationBehavior(.disabled)
        .onChange(of: scenePhase, initial: true) {
            appDelegate.presentation.openSettings = {
                openWindow(id: GADHDWindowID.settings)
            }
        }
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    appDelegate.presentation.showSettings()
                }
                .keyboardShortcut(",", modifiers: .command)
            }
        }
    }
}

@MainActor
final class GADHDAppDelegate: NSObject, NSApplicationDelegate {
    let model = GADHDAppModel.live()
    lazy var presentation = MenuBarWindowController(model: model)

    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = presentation
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

