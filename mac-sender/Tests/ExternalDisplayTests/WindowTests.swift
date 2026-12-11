// =============================================================================
// WindowTests.swift — The main window and Settings draw at their sizes
// =============================================================================
// With EXDP_RENDER_DIR set, the drawings are written there as PNGs (to look
// at; nothing else needs them).
// =============================================================================

import XCTest
import SwiftUI
@testable import ExternalDisplay

@MainActor
final class WindowTests: XCTestCase {

    private func draw<V: View>(_ view: V, width: CGFloat, height: CGFloat?, name: String) throws -> NSSize {
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height ?? 400), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        let size = NSSize(width: width, height: height ?? host.fittingSize.height)
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        if let dir = ProcessInfo.processInfo.environment["EXDP_RENDER_DIR"],
           let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/\(name).png"))
        }
        return host.fittingSize
    }

    func testTheMainWindowAndSettingsFit() throws {
        let engine = ScreenCaptureEngine()
        let main = try draw(ContentView(engine: engine), width: 900, height: 640, name: "main-idle")
        XCTAssertLessThanOrEqual(main.width, 900, "nothing wider than the window")
        let settings = try draw(SettingsView(engine: engine), width: 480, height: nil, name: "settings")
        XCTAssertLessThanOrEqual(settings.width, 480)
        XCTAssertLessThan(settings.height, 900, "Settings fits a laptop screen (\(settings.height) points)")
    }
}
