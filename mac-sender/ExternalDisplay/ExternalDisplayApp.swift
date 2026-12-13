// =============================================================================
// ExternalDisplayApp.swift — App entry point
// =============================================================================
// One engine for the whole app: the main window and the Paired PCs window
// (DEVICES.md D6) show the same connections. One copy per data folder
// (DEVICES.md D8): a second start shows the first copy's window and ends.
// SCREENS.md S5: a menu in the menu bar and a Screens menu send the front
// window to a PC's screen (ScreensMenu). Settings (⌘,): SettingsView.
// Run from Xcode (or swift run) the app has no bundle, and macOS gives such a
// program no right to become the active app: the keyboard would stay with Xcode
// (typing in Settings landed in Package.swift). AppDelegate makes it a regular
// app, with a Dock icon, at launch.
// =============================================================================

import SwiftUI

@main
struct ExternalDisplayApp: App {
    static let mainWindowId = "main"
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var engine = ScreenCaptureEngine()

    init() {
        SingleInstance.claimOrHandOver()   // before the engine, the log or a window exist
        PermissionRefresh.afterUpdate()    // a new version: macOS's stale permission entries reset, before any is asked for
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

/// Without a bundle (Xcode, swift run) the activation policy is .prohibited: the
/// windows show but never get the keyboard. The packaged app is already regular.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        // Run from Xcode the app has no bundle and no icon: it draws its logo itself (AppIcon.swift;
        // the .app from make-app.sh carries the same in AppIcon.icns)
        if Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") == nil, let logo = AppIcon.applicationImage() {
            NSApp.applicationIconImage = logo
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !NSApp.isActive else { return }
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}
