import AppKit
import SwiftUI

enum GADHDWindowID {
    static let settings = "gadhd-settings"
}

@main
struct GADHDApp: App {
    @State private var model = GADHDAppModel.live()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(model: model)
        } label: {
            Image(systemName: model.menuBarSymbol)
                .accessibilityLabel(model.menuBarAccessibilityLabel)
        }
        .menuBarExtraStyle(.window)

        Window("GADHD Settings", id: GADHDWindowID.settings) {
            SettingsView(model: model)
        }
        .windowResizability(.contentSize)
        .restorationBehavior(.disabled)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    NSApplication.shared.activate()
                    openWindow(id: GADHDWindowID.settings)
                }
                .keyboardShortcut(",", modifiers: .command)
            }
        }
    }
}

