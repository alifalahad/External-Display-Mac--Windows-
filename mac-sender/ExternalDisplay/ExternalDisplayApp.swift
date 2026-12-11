// =============================================================================
// ExternalDisplayApp.swift — App entry point
// =============================================================================
// One engine for the whole app: the main window and the Paired PCs window
// (DEVICES.md D6) show the same connections. One copy per data folder
// (DEVICES.md D8): a second start shows the first copy's window and ends.
// SCREENS.md S5: a menu in the menu bar and a Screens menu send the front
// window to a PC's screen (ScreensMenu). Settings (⌘,): SettingsView.
// =============================================================================

import SwiftUI

@main
struct ExternalDisplayApp: App {
    static let mainWindowId = "main"
    @StateObject private var engine = ScreenCaptureEngine()

    init() {
        SingleInstance.claimOrHandOver()   // before the engine, the log or a window exist
    }

    var body: some Scene {
        WindowGroup(id: Self.mainWindowId) {
            ContentView(engine: engine)
        }
        .defaultSize(width: 900, height: 700)
        .commands {
            CommandMenu("Screens") { ScreensMenu(engine: engine) }   // S5
        }

        // S5: usable while another app is in front (that app stays in front)
        MenuBarExtra("External Display", systemImage: "display.2") {
            ScreensMenu(engine: engine, inMenuBar: true)
        }

        Window("Paired PCs", id: PairedPCsView.windowId) {
            PairedPCsView(engine: engine)
        }
        .defaultSize(width: 640, height: 480)

        Settings {   // ⌘, and the toolbar's gear
            SettingsView(engine: engine)
        }
    }
}
