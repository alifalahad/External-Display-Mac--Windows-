// =============================================================================
// ScreensMenu.swift — Send the front window to a screen (SCREENS.md S5)
// =============================================================================
// The same items in the menu bar's External Display menu (usable while you
// work in another app: the app you work in stays in front) and in this app's
// Screens menu: "Move the front window to ‘PC B’" for every screen, "… to
// this Mac's screen", and the switch that keeps the Mac awake for its PCs.
// Names come from the network: shown verbatim.
// =============================================================================

import SwiftUI

struct ScreensMenu: View {
    @ObservedObject var engine: ScreenCaptureEngine
    var inMenuBar = false
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let running = engine.screens.filter { $0.running && $0.id != WatchPolicy.macScreenKey }
        if running.isEmpty {
            Text(engine.isCapturing ? "No PC shows a screen yet" : "Not sharing this Mac")
        } else {
            ForEach(running) { screen in
                Button("Move the front window to ‘\(screen.name)’") { engine.moveFrontWindow(to: screen) }
            }
        }
        Button("Move the front window to this Mac's screen") { engine.moveFrontWindowToMac() }
            .disabled(running.isEmpty)
        Divider()
        Toggle("Keep the Mac awake for its PCs", isOn: $engine.keepAwakeForPCs.later())
        Button("Displays Settings…") { engine.showDisplaySettings() }
        if inMenuBar {
            Divider()
            Button("Open External Display") {
                openWindow(id: ExternalDisplayApp.mainWindowId)
                NSApp.activate(ignoringOtherApps: true)
            }
            Button("Quit External Display") { NSApp.terminate(nil) }
        }
    }
}
