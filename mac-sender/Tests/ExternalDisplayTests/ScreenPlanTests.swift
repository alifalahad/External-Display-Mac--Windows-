// =============================================================================
// ScreenPlanTests.swift — A screen for each PC (SCREENS.md S2): size,
// identity, frame rates, and the new message fields
// =============================================================================

import XCTest
@testable import ExternalDisplay

final class ScreenPlanTests: XCTestCase {

    private let fallback = (width: 1920, height: 1080)

    // ── Size ────────────────────────────────────────────────────────────────

    func testTheScreenGetsThePCsLogicalSize() {
        let fullHD = ScreenPlan.size(pixelsWide: 1920, pixelsHigh: 1080, scalePercent: 100, fallback: fallback)
        XCTAssertEqual(fullHD.width, 1920); XCTAssertEqual(fullHD.height, 1080)
        // A high-DPI laptop: text as large as on its own desktop, a quarter of the pixels
        let retinaLike = ScreenPlan.size(pixelsWide: 2880, pixelsHigh: 1800, scalePercent: 200, fallback: fallback)
        XCTAssertEqual(retinaLike.width, 1440); XCTAssertEqual(retinaLike.height, 900)
        let at150 = ScreenPlan.size(pixelsWide: 2560, pixelsHigh: 1600, scalePercent: 150, fallback: fallback)
        XCTAssertEqual(at150.width, 1706); XCTAssertEqual(at150.height, 1066)   // even numbers
        let at125 = ScreenPlan.size(pixelsWide: 1920, pixelsHigh: 1200, scalePercent: 125, fallback: fallback)
        XCTAssertEqual(at125.width, 1536); XCTAssertEqual(at125.height, 960)
    }

    func testNoSizeFromThePCGivesTheMacsChoice() {
        let none = ScreenPlan.size(pixelsWide: 0, pixelsHigh: 0, scalePercent: 0, fallback: (2560, 1440))
        XCTAssertEqual(none.width, 2560); XCTAssertEqual(none.height, 1440)
        // A scale of 0 (not said) or below 100 counts as 100 %
        let noScale = ScreenPlan.size(pixelsWide: 1600, pixelsHigh: 900, scalePercent: 0, fallback: fallback)
        XCTAssertEqual(noScale.width, 1600); XCTAssertEqual(noScale.height, 900)
        let odd = ScreenPlan.size(pixelsWide: 1366, pixelsHigh: 768, scalePercent: 50, fallback: fallback)
        XCTAssertEqual(odd.width, 1366); XCTAssertEqual(odd.height, 768)
    }

    func testSizesStayWithinTheVirtualDisplaysLimitsAndKeepTheirShape() {
        let huge = ScreenPlan.size(pixelsWide: 7680, pixelsHigh: 4320, scalePercent: 100, fallback: fallback)
        XCTAssertEqual(huge.width, 3840); XCTAssertEqual(huge.height, 2160)
        let ultrawide = ScreenPlan.size(pixelsWide: 5120, pixelsHigh: 1440, scalePercent: 100, fallback: fallback)
        XCTAssertEqual(ultrawide.width, 3840); XCTAssertEqual(ultrawide.height, 1080)
        let tiny = ScreenPlan.size(pixelsWide: 320, pixelsHigh: 240, scalePercent: 100, fallback: fallback)
        XCTAssertEqual(tiny.width, 640); XCTAssertEqual(tiny.height, 480)
        let portrait = ScreenPlan.size(pixelsWide: 1080, pixelsHigh: 1920, scalePercent: 100, fallback: fallback)
        XCTAssertEqual(portrait.width, 1080); XCTAssertEqual(portrait.height, 1920)
        for (w, h, s) in [(1366, 769, 100), (2561, 1601, 150), (3001, 2001, 175)] {
            let size = ScreenPlan.size(pixelsWide: w, pixelsHigh: h, scalePercent: s, fallback: fallback)
            XCTAssertEqual(size.width % 2, 0); XCTAssertEqual(size.height % 2, 0)
        }
    }

    // ── Identity ────────────────────────────────────────────────────────────

    func testEachPCsScreenHasItsOwnSerialNumberEveryTime() {
        let a = ScreenPlan.serial(deviceId: "3f2a9c41d0e84b7a9e6c1a2b3c4d5e6f")
        XCTAssertEqual(a, ScreenPlan.serial(deviceId: "3f2a9c41d0e84b7a9e6c1a2b3c4d5e6f"), "the same PC: the same number")
        XCTAssertNotEqual(a, ScreenPlan.serial(deviceId: "3f2a9c41d0e84b7a9e6c1a2b3c4d5e70"))
        XCTAssertNotEqual(a, 0, "0 is the single display of the app before S2")
        // SHA-256("PC A") starts with 83 b5 49 3e (shasum -a 256), read big-endian
        XCTAssertEqual(ScreenPlan.serial(deviceId: "PC A"), 0x83B5_493E)
    }

    func testTwoScreensNeverShareASerialNumber() {
        let first = ScreenPlan.serial(deviceId: "PC A")
        XCTAssertEqual(ScreenPlan.serial(deviceId: "PC A", besides: []), first)
        XCTAssertEqual(ScreenPlan.serial(deviceId: "PC A", besides: [first]), first + 1)
        XCTAssertEqual(ScreenPlan.serial(deviceId: "PC A", besides: [first, first + 1]), first + 2)
    }

    func testTheProductFollowsTheWidthAsBefore() {
        XCTAssertEqual(ScreenPlan.product(width: 1920), 0xED80)
        XCTAssertEqual(ScreenPlan.product(width: 1440), 0xEDA0)
        XCTAssertEqual(ScreenPlan.vendor, 0xED5F)
    }

    // ── Sharing the encoder (S1's measurements) ─────────────────────────────

    private func screens(_ count: Int, _ w: Int, _ h: Int) -> [(width: Int, height: Int)] {
        Array(repeating: (w, h), count: count)
    }

    func testFrameRatesFollowTheBudget() {
        XCTAssertEqual(ScreenPlan.framesPerSecond(screens: screens(1, 1920, 1080), maxFps: 120), 120)
        XCTAssertEqual(ScreenPlan.framesPerSecond(screens: screens(2, 1920, 1080), maxFps: 120), 60,
                       "120 FPS only for a single screen (S1: two at 120 got 98)")
        XCTAssertEqual(ScreenPlan.framesPerSecond(screens: screens(3, 1920, 1080), maxFps: 60), 60, "S1: kept 60 FPS")
        XCTAssertEqual(ScreenPlan.framesPerSecond(screens: screens(4, 1920, 1080), maxFps: 60), 45,
                       "S1: four at 60 fell to 48 FPS with 100 ms of delay")
        XCTAssertEqual(ScreenPlan.framesPerSecond(screens: screens(1, 2560, 1440), maxFps: 120), 60,
                       "step 7: 1440p cannot do 120")
        XCTAssertEqual(ScreenPlan.framesPerSecond(screens: screens(2, 2560, 1440), maxFps: 60), 45)
        XCTAssertEqual(ScreenPlan.framesPerSecond(screens: screens(3, 2560, 1440), maxFps: 60), 30)
        XCTAssertNil(ScreenPlan.framesPerSecond(screens: screens(4, 2560, 1440), maxFps: 60))
        XCTAssertEqual(ScreenPlan.framesPerSecond(screens: screens(2, 1920, 1080), maxFps: 30), 30, "Battery Saver")
        XCTAssertEqual(ScreenPlan.framesPerSecond(screens: [], maxFps: 60), 60)
    }

    func testANewScreenFitsWhileThirtyFPSEachDoes() {
        XCTAssertTrue(ScreenPlan.fits((1920, 1080), besides: screens(3, 1920, 1080)))
        XCTAssertFalse(ScreenPlan.fits((1920, 1080), besides: screens(4, 1280, 720)), "at most four screens")
        XCTAssertTrue(ScreenPlan.fits((2560, 1440), besides: screens(2, 2560, 1440)))
        XCTAssertFalse(ScreenPlan.fits((2560, 1440), besides: screens(3, 2560, 1440)))
        XCTAssertTrue(ScreenPlan.fits((1920, 1080), besides: []))
    }

    // ── Who gets a screen (ConnectionPolicy) ────────────────────────────────

    private func decide(_ newcomer: String, canWait: Bool = true, showing: [String], kept: [String] = [],
                        max: Int, fits: Bool = true) -> ConnectionPolicy.AfterProof {
        ConnectionPolicy.afterProof(newcomerDevice: newcomer, newcomerCanWait: canWait, showing: showing,
                                    kept: kept, maxScreens: max, fits: fits)
    }

    func testEveryPCGetsAScreenWhileThereIsRoom() {
        XCTAssertEqual(decide("C", showing: ["A", "B"], max: 4), .show)
        XCTAssertEqual(decide("C", canWait: false, showing: ["A", "B"], max: 4), .show,
                       "a PC before D4 gets a screen of its own too")
        XCTAssertEqual(decide("B", showing: ["A", "B"], max: 4), .replaceActive, "the same PC again: its new connection")
        XCTAssertEqual(decide("E", showing: ["A", "B", "C", "D"], max: 4), .standby, "four screens: it waits")
        XCTAssertEqual(decide("E", canWait: false, showing: ["A", "B", "C", "D"], max: 4), .busy)
        XCTAssertEqual(decide("C", showing: ["A", "B"], max: 4, fits: false), .standby, "the encoder is full")
    }

    func testScreensKeptForPCsThatLostTheirConnectionCount() {
        XCTAssertEqual(decide("C", showing: ["A"], kept: ["B"], max: 2), .standby)
        XCTAssertEqual(decide("B", showing: ["A"], kept: ["B"], max: 2), .show, "its screen waited for it")
        XCTAssertEqual(decide("B", showing: ["A", "C"], kept: ["B"], max: 3, fits: false), .show,
                       "a kept screen is still counted in: no new room needed")
    }

    func testOnePCAtATimeIsD4Exactly() {
        // The decisions DEVICES.md D4 and D8 describe, with room for one screen
        XCTAssertEqual(decide("A", showing: [], max: 1), .show, "nobody shows it")
        XCTAssertEqual(decide("A", showing: ["A"], max: 1), .replaceActive, "the same PC again")
        XCTAssertEqual(decide("B", showing: ["A"], max: 1), .standby, "another PC waits")
        XCTAssertEqual(decide("B", canWait: false, showing: ["A"], max: 1), .busy, "a PC before D4: busy")
        XCTAssertEqual(decide("B", showing: [], kept: ["A"], max: 1), .standby, "kept for A (D8)")
        XCTAssertEqual(decide("B", canWait: false, showing: [], kept: ["A"], max: 1), .busy)
        XCTAssertEqual(decide("A", canWait: false, showing: [], kept: ["A"], max: 1), .show, "A is back")
        XCTAssertEqual(decide("A", showing: ["B"], kept: ["A"], max: 1), .standby,
                       "B took the display meanwhile: A is a PC like any other")
    }

    // ── Windows of a screen that goes (WindowRescuer) ───────────────────────

    func testWindowsKeepTheirPlaceOnTheMacsScreen() {
        let pc = CGRect(x: 1920, y: 0, width: 1920, height: 1080)      // a PC's screen, right of the Mac's
        let mac = CGRect(x: 0, y: 0, width: 1440, height: 900)
        // In the middle there, in the middle here (by its top-left corner)
        let middle = WindowRescuer.place(CGRect(x: 1920 + 660, y: 340, width: 600, height: 400), from: pc, to: mac)
        XCTAssertEqual(middle, CGPoint(x: 495, y: 283))
        // At the right edge there: kept inside the Mac's screen
        let edge = WindowRescuer.place(CGRect(x: 1920 + 1800, y: 900, width: 600, height: 400), from: pc, to: mac)
        XCTAssertEqual(edge, CGPoint(x: 840, y: 500))
        // Larger than the Mac's screen: at its top-left corner
        let huge = WindowRescuer.place(CGRect(x: 1920, y: 0, width: 1920, height: 1080), from: pc, to: mac)
        XCTAssertEqual(huge, CGPoint(x: 0, y: 0))
        // A screen to the left, above the Mac's (negative coordinates)
        let left = CGRect(x: -1280, y: -200, width: 1280, height: 720)
        XCTAssertEqual(WindowRescuer.place(CGRect(x: -1280, y: -200, width: 300, height: 200), from: left, to: mac),
                       CGPoint(x: 0, y: 0))
    }

    // ── On the wire (bytes shared with the Windows tests) ───────────────────

    func testReceiverCapsCarryThePCsScreen() {
        // flags 7, 60 Hz, 2880 × 1800 px at 200 %
        let bytes = Data([0x07, 0, 0, 0, 0x3C, 0, 0, 0, 0x40, 0x0B, 0, 0, 0x08, 0x07, 0, 0, 0xC8, 0, 0, 0])
        let caps = ReceiverCapsPayload.deserialize(from: bytes)
        XCTAssertEqual(caps?.flags, 7)
        XCTAssertEqual(caps?.refreshHz, 60)
        XCTAssertEqual(caps?.pixelsWide, 2880)
        XCTAssertEqual(caps?.pixelsHigh, 1800)
        XCTAssertEqual(caps?.scalePercent, 200)
        XCTAssertEqual(ReceiverCapsPayload(flags: 7, refreshHz: 60, pixelsWide: 2880, pixelsHigh: 1800,
                                           scalePercent: 200).serialize(), bytes)
        // A PC before S2 sends 8 bytes: no screen size
        let old = ReceiverCapsPayload.deserialize(from: bytes.prefix(8))
        XCTAssertEqual(old?.refreshHz, 60)
        XCTAssertEqual(old?.pixelsWide, 0)
        XCTAssertEqual(old?.scalePercent, 0)
    }

    func testDisplayStatesForOwnScreens() {
        XCTAssertEqual(HandshakeExtension.featureOwnScreen, 32)
        XCTAssertEqual(DisplayStatePayload.State.ownScreen.rawValue, 7)
        XCTAssertEqual(DisplayStatePayload.State.full.rawValue, 8)
        let watching = DisplayStatePayload(state: .ownScreen, otherName: "PC A")
        XCTAssertEqual(watching.serialize().prefix(8), Data([7, 0, 0, 0, 0x50, 0x43, 0x20, 0x41]))
        XCTAssertEqual(DisplayStatePayload.deserialize(from: watching.serialize()), watching)
        let mine = DisplayStatePayload(state: .ownScreen)
        XCTAssertEqual(mine.serialize().count, DisplayStatePayload.size)
        XCTAssertEqual(mine.serialize()[4], 0, "empty name: this PC's own mouse and keyboard")
        let full = DisplayStatePayload(state: .full, otherName: "PC A, PC B")
        XCTAssertEqual(DisplayStatePayload.deserialize(from: full.serialize()), full)
    }

    func testAPCMayShowTheMacsOwnScreenAndOlderFilesStillLoad() throws {
        // A pairing file from D6 (no showsMacScreen): its own screen
        let d6 = Data(#"{"control":false,"clipboard":true,"connectsOnItsOwn":true,"askBeforeTakingDisplay":true}"#.utf8)
        let loaded = try JSONDecoder().decode(DevicePermissions.self, from: d6)
        XCTAssertFalse(loaded.showsMacScreen)
        XCTAssertFalse(loaded.control)
        XCTAssertTrue(loaded.askBeforeTakingDisplay)
        // Saved with it on, read back
        var mirror = DevicePermissions()
        mirror.showsMacScreen = true
        let again = try JSONDecoder().decode(DevicePermissions.self, from: JSONEncoder().encode(mirror))
        XCTAssertTrue(again.showsMacScreen)
    }
}
