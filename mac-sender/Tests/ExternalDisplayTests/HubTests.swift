// =============================================================================
// HubTests.swift — The Mac as a hub (SCREENS.md S5): staying awake for the
// PCs, where a window sent to a screen goes, the encoder's load, the bytes
// =============================================================================

import XCTest
import CoreGraphics
import SwiftUI
@testable import ExternalDisplay

final class HubTests: XCTestCase {

    // ── Staying awake ───────────────────────────────────────────────────────

    func testTheMacStaysAwakeWhileAPCIsConnected() {
        typealias W = KeepAwake.Wanted
        let off = W(system: false, display: false)
        XCTAssertEqual(KeepAwake.wanted(enabled: true, connectedPCs: 0, keptScreens: 0, screensShown: 0, displayToo: true), off)
        // Two PCs that only watch: no input, but the Mac stays awake
        XCTAssertEqual(KeepAwake.wanted(enabled: true, connectedPCs: 2, keptScreens: 0, screensShown: 2, displayToo: false),
                       W(system: true, display: false))
        // ... and its own display too when that is what their screens need
        XCTAssertEqual(KeepAwake.wanted(enabled: true, connectedPCs: 2, keptScreens: 0, screensShown: 2, displayToo: true),
                       W(system: true, display: true))
        // Connected, no screen yet (pairing, waiting for room): awake, the display may sleep
        XCTAssertEqual(KeepAwake.wanted(enabled: true, connectedPCs: 1, keptScreens: 0, screensShown: 0, displayToo: true),
                       W(system: true, display: false))
        // A PC that lost its connection: awake while its screen is kept for it
        XCTAssertEqual(KeepAwake.wanted(enabled: true, connectedPCs: 0, keptScreens: 1, screensShown: 1, displayToo: false),
                       W(system: true, display: false))
        // The switch off: as before S5
        XCTAssertEqual(KeepAwake.wanted(enabled: false, connectedPCs: 3, keptScreens: 1, screensShown: 3, displayToo: true), off)
    }

    func testTheAssertionsAreTakenAndLetGo() {
        let ours = { KeepAwake.ownAssertions().filter { $0.contains("External Display") } }
        XCTAssertTrue(ours().isEmpty)
        let awake = KeepAwake()
        awake.apply(.init(system: true, display: false))
        XCTAssertEqual(awake.holding, .init(system: true, display: false))
        XCTAssertEqual(ours(), ["PreventUserIdleSystemSleep: External Display: PCs connected"],
                       "pmset -g assertions shows it, by name")
        awake.apply(.init(system: true, display: true))
        XCTAssertEqual(ours(), ["PreventUserIdleDisplaySleep: External Display: PCs show screens",
                                "PreventUserIdleSystemSleep: External Display: PCs connected"])
        awake.apply(.init(system: true, display: false))
        XCTAssertEqual(ours(), ["PreventUserIdleSystemSleep: External Display: PCs connected"])
        awake.apply(.init())
        XCTAssertTrue(ours().isEmpty, "the Mac may sleep again")
        awake.apply(.init(system: true, display: false))
        XCTAssertEqual(ours().count, 1)
        _ = KeepAwake.onBattery()   // answers on mains power and on battery alike
    }

    func testAKeepAwakeThatGoesLetsGo() {
        var awake: KeepAwake? = KeepAwake()
        awake?.apply(.init(system: true, display: true))
        XCTAssertEqual(KeepAwake.ownAssertions().filter { $0.contains("External Display") }.count, 2)
        awake = nil
        XCTAssertTrue(KeepAwake.ownAssertions().filter { $0.contains("External Display") }.isEmpty)
    }

    // ── Sending a window ────────────────────────────────────────────────────

    func testAWindowSentToAScreenGoesToItsMiddleAndFits() {
        // PC B's screen right of the Mac's, 1536×960
        let pcB = CGRect(x: 1440, y: 0, width: 1536, height: 960)
        XCTAssertEqual(WindowMover.place(CGSize(width: 800, height: 600), on: pcB),
                       CGRect(x: 1440 + 368, y: 180, width: 800, height: 600))
        // Larger than the screen: made smaller, 24 points from each edge
        XCTAssertEqual(WindowMover.place(CGSize(width: 2000, height: 1200), on: pcB),
                       CGRect(x: 1440 + 24, y: 24, width: 1488, height: 912))
        // Too wide only
        XCTAssertEqual(WindowMover.place(CGSize(width: 1600, height: 500), on: pcB),
                       CGRect(x: 1440 + 24, y: 230, width: 1488, height: 500))
        // A screen left of and above the Mac's (negative coordinates), odd sizes rounded down
        XCTAssertEqual(WindowMover.place(CGSize(width: 641, height: 401), on: CGRect(x: -1280, y: -720, width: 1280, height: 720)),
                       CGRect(x: -1280 + 319, y: -720 + 159, width: 641, height: 401))
    }

    // ── The list of screens ─────────────────────────────────────────────────

    func testTheEncodersLoad() {
        XCTAssertEqual(ScreenPlan.load(screens: []), 0)
        // Two 1080p screens at 60 FPS: two thirds of what the M2's encoder carries (S1)
        XCTAssertEqual(ScreenPlan.load(screens: [(1920, 1080, 60), (1920, 1080, 60)]), 248_832_000.0 / 375_000_000, accuracy: 1e-9)
        XCTAssertGreaterThan(ScreenPlan.load(screens: Array(repeating: (1920, 1080, 60), count: 4)), 1, "over 100 %: slower")
    }

    /// The list at the window's minimum width (800 points): two lines a screen,
    /// nothing squeezed to a letter per line. EXDP_RENDER_DIR (TEST_RUNNER_…):
    /// a picture of it, screens.png, to look at.
    @MainActor
    func testTheListOfScreensFitsTheWindow() throws {
        let rows = [
            ScreenInfo(id: "a", name: "Office PC with a long name", width: 1920, height: 1080, fps: 60, showsMac: false,
                       controls: true, watchers: ["PC B", "PC C"], delayMs: 23, rttMs: 3, lossPercent: 1.2,
                       mayControl: true, running: true, encodedFps: 58, mbps: 14.2),
            ScreenInfo(id: "b", name: "PC B", width: 1536, height: 960, fps: 60, showsMac: false, controls: false,
                       pcShows: "‘Office PC with a long name’'s", rttMs: 4, lossPercent: 0, mayControl: true,
                       running: true, encodedFps: 0, mbps: 0.1),
            ScreenInfo(id: "c", name: "PC C", width: 1280, height: 720, fps: 60, showsMac: false, controls: false,
                       away: true, mayControl: true, running: true, encodedFps: 12, mbps: 1.5),
            ScreenInfo(id: WatchPolicy.macScreenKey, name: "this Mac", width: 1470, height: 956, fps: 60, showsMac: true,
                       controls: false, watchers: ["PC D"], running: false, encodedFps: 0, mbps: 0),
        ]
        let list = VStack(alignment: .leading, spacing: 6) {
            ForEach(rows) { ScreenRowView(screen: $0) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(width: 800, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor))
        let host = NSHostingView(rootView: list)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 400), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let height = host.fittingSize.height
        XCTAssertLessThan(height, CGFloat(rows.count) * 44 + 16, "two lines a screen, nothing squeezed (\(height) points)")
        XCTAssertEqual(ScreenRowView.pcNumbers(rows[0]), " · 23 ms · RTT 3 ms · loss 1.2 %")
        XCTAssertEqual(ScreenRowView.pcNumbers(rows[1]), " · RTT 4 ms", "no loss to speak of")
        if let dir = ProcessInfo.processInfo.environment["EXDP_RENDER_DIR"],
           let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/screens.png"))
        }
    }

    // ── On the wire ─────────────────────────────────────────────────────────

    func testTheStoppedMessage() {
        XCTAssertEqual(HandshakeExtension.featureHub, 256)   // HELLO feature bit 8 (IdentityTests.cpp: the same)
        XCTAssertEqual(AccessPayload(state: .stopped).serialize(), Data([3, 0, 0, 0]))   // NetworkTests.cpp: the same
        XCTAssertEqual(AccessPayload.deserialize(from: Data([3, 0, 0, 0]))?.state, .stopped)
        XCTAssertEqual(AccessPayload.deserialize(from: Data([2, 0, 0, 0]))?.state, .refused, "D6 as before")
    }
}
