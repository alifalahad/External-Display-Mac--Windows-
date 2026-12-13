// =============================================================================
// SharpTextTests.swift — ROADMAP R12: a PC's screen as Retina, streamed at the
// PC's pixels where that costs no frames
// =============================================================================

import XCTest
@testable import ExternalDisplay

final class SharpTextTests: XCTestCase {

    private let pc1080 = ScreenSize(width: 1920, height: 1080)

    // ── Retina or not ───────────────────────────────────────────────────────

    func testAScaledWindowsDesktopGetsARetinaScreen() {
        // 1920×1080 at 125 %: 1536×864 points, shown on 1920×1080 pixels
        XCTAssertTrue(ScreenPlan.retina(size: ScreenSize(width: 1536, height: 864), pc: pc1080))
        // At 150 % and 200 %
        XCTAssertTrue(ScreenPlan.retina(size: ScreenSize(width: 1280, height: 720), pc: pc1080))
        XCTAssertTrue(ScreenPlan.retina(size: ScreenSize(width: 1440, height: 900), pc: ScreenSize(width: 2880, height: 1800)))
    }

    func testEveryResolutionIsRetinaWithinWhatMacOSTakes() {
        // The PC's pixels one to one, and more space than its pixels: Retina too (text drawn at twice the
        // pixels, scaled to the PC's) — the Resolution menu's every size, not only the PC's own
        XCTAssertTrue(ScreenPlan.retina(size: pc1080, pc: pc1080))
        XCTAssertTrue(ScreenPlan.retina(size: ScreenSize(width: 2560, height: 1440), pc: pc1080))
        XCTAssertTrue(ScreenPlan.retina(size: ScreenSize(width: 1600, height: 900), pc: pc1080))
        XCTAssertTrue(ScreenPlan.retina(size: ScreenSize(width: 1366, height: 768), pc: ScreenSize(width: 1366, height: 768)))
        // Beyond what macOS switches to (a Retina 3840×2160 it refused): one pixel a point
        XCTAssertFalse(ScreenPlan.retina(size: ScreenSize(width: 3840, height: 2160), pc: ScreenSize(width: 3840, height: 2160)))
        XCTAssertFalse(ScreenPlan.retina(size: ScreenSize(width: 2560, height: 1600), pc: ScreenSize(width: 2560, height: 1600)))
        // An older receiver says no size: it gets the points, as before
        XCTAssertFalse(ScreenPlan.retina(size: ScreenSize(width: 1536, height: 864), pc: nil))
        XCTAssertFalse(ScreenPlan.retina(size: ScreenSize(width: 1536, height: 864), pc: ScreenSize(width: 0, height: 0)))
    }

    func testEveryResolutionStreamsThePCsPixels() {
        // 1920×1080 chosen on a 1920×1080 PC: Retina (3840×2160) scaled 2 : 1 to its pixels
        XCTAssertEqual(ScreenPlan.streamSize(points: pc1080, pixels: ScreenSize(width: 3840, height: 2160), pc: pc1080, sharp: true),
                       pc1080)
        // 2560×1440: Retina (5120×2880) scaled to the PC's pixels, instead of a 1× picture shrunk
        XCTAssertEqual(ScreenPlan.streamSize(points: ScreenSize(width: 2560, height: 1440), pixels: ScreenSize(width: 5120, height: 2880),
                                             pc: pc1080, sharp: true), pc1080)
        // 1280×720 and 1600×900: Retina, scaled up to nothing (2560×1440 and 3200×1800 pixels) — the PC's pixels
        XCTAssertEqual(ScreenPlan.streamSize(points: ScreenSize(width: 1280, height: 720), pixels: ScreenSize(width: 2560, height: 1440),
                                             pc: pc1080, sharp: true), pc1080)
        XCTAssertEqual(ScreenPlan.streamSize(points: ScreenSize(width: 1600, height: 900), pixels: ScreenSize(width: 3200, height: 1800),
                                             pc: pc1080, sharp: true), pc1080)
    }

    // ── The size it streams at ──────────────────────────────────────────────

    func testSharpStreamsThePCsPixelsFromARetinaScreen() {
        let points = ScreenSize(width: 1536, height: 864)
        let retina = ScreenSize(width: 3072, height: 1728)
        XCTAssertEqual(ScreenPlan.streamSize(points: points, pixels: retina, pc: pc1080, sharp: true), pc1080)
        // Light: one pixel a point, as up to 1.1.1 (the PC stretches it)
        XCTAssertEqual(ScreenPlan.streamSize(points: points, pixels: retina, pc: pc1080, sharp: false), points)
    }

    func testNeverMorePixelsThanTheDisplayHasNorThanThePCShows() {
        // A 1× screen smaller than the PC: its own pixels (no point in scaling it up here)
        let points = ScreenSize(width: 1536, height: 864)
        XCTAssertEqual(ScreenPlan.streamSize(points: points, pixels: points, pc: pc1080, sharp: true), points)
        // More points than the PC's pixels (2560×1440 chosen on a 1920×1080 PC): the PC's pixels, also light —
        // up to 1.1.1 it streamed 2560×1440 and the PC shrank it
        let large = ScreenSize(width: 2560, height: 1440)
        XCTAssertEqual(ScreenPlan.streamSize(points: large, pixels: large, pc: pc1080, sharp: true), pc1080)
        XCTAssertEqual(ScreenPlan.streamSize(points: large, pixels: large, pc: pc1080, sharp: false), pc1080)
        // A PC at more than 200 %: at most the Retina picture's pixels — and at most 1920×1200 worth (the
        // encoder's time): 2024×1138, the PC stretches the rest
        let at250 = ScreenSize(width: 1536, height: 864)
        let big = ScreenPlan.streamSize(points: at250, pixels: ScreenSize(width: 3072, height: 1728),
                                        pc: ScreenSize(width: 3840, height: 2160), sharp: true)
        XCTAssertEqual(big, ScreenSize(width: 2024, height: 1138))
        XCTAssertLessThanOrEqual(big.width * big.height, ScreenPlan.sharpMaxPixels)
    }

    func testLargePCsGetAtMost1920x1200WorthAndNeverLessThanLight() {
        // 2560×1440 at 150 % (1706×960 points): 2022×1138 instead of 2559×1440 (~14 ms a frame on an M2)
        let at150 = ScreenSize(width: 1706, height: 960)
        let pc1440 = ScreenSize(width: 2560, height: 1440)
        XCTAssertEqual(ScreenPlan.streamSize(points: at150, pixels: ScreenSize(width: 3412, height: 1920), pc: pc1440, sharp: true),
                       ScreenSize(width: 2022, height: 1138))
        XCTAssertTrue(ScreenPlan.retina(size: at150, pc: pc1440))
        // 3840×2160 at 150 % (2560×1440 points): light has more pixels already — the stream stays at its
        // points (drawn as Retina, scaled 2 : 1)
        let at150on4K = ScreenSize(width: 2560, height: 1440)
        let pc4K = ScreenSize(width: 3840, height: 2160)
        XCTAssertEqual(ScreenPlan.streamSize(points: at150on4K, pixels: ScreenSize(width: 5120, height: 2880), pc: pc4K, sharp: true),
                       at150on4K)
        // 2880×1800 at 200 % (1440×900): 1920×1200 instead of 2880×1800
        XCTAssertEqual(ScreenPlan.streamSize(points: ScreenSize(width: 1440, height: 900), pixels: ScreenSize(width: 2880, height: 1800),
                                             pc: ScreenSize(width: 2880, height: 1800), sharp: true),
                       ScreenSize(width: 1920, height: 1200))
        // The user's own case stays whole: 1920×1080 at 125 %
        XCTAssertEqual(ScreenPlan.streamSize(points: ScreenSize(width: 1536, height: 864), pixels: ScreenSize(width: 3072, height: 1728),
                                             pc: pc1080, sharp: true), pc1080)
    }

    func testAnotherShapeFitsInsideThePCsScreen() {
        // Mirror, optimized for this Mac: its 1920×1243 display (Retina, 3840×2486; 1920×1242 in even
        // points) on a 1920×1080 PC — the PC shows it 1:1 between bars instead of shrinking it
        let mac = ScreenSize(width: 1920, height: 1242)
        let size = ScreenPlan.streamSize(points: mac, pixels: ScreenSize(width: 3840, height: 2486), pc: pc1080, sharp: true)
        XCTAssertEqual(size, ScreenSize(width: 1670, height: 1080))
        XCTAssertEqual(size.width % 2, 0)
        // Light gives the same here: it has more points than the PC shows
        XCTAssertEqual(ScreenPlan.streamSize(points: mac, pixels: mac, pc: pc1080, sharp: false), size)
        // A 16:10 PC for a 16:9 screen
        XCTAssertEqual(ScreenPlan.streamSize(points: ScreenSize(width: 1536, height: 864), pixels: ScreenSize(width: 3072, height: 1728),
                                             pc: ScreenSize(width: 1920, height: 1200), sharp: true),
                       ScreenSize(width: 1920, height: 1080))
    }

    func testAnOlderReceiverGetsThePointsAsBefore() {
        let points = ScreenSize(width: 1536, height: 864)
        XCTAssertEqual(ScreenPlan.streamSize(points: points, pixels: ScreenSize(width: 3072, height: 1728), pc: nil, sharp: true), points)
        XCTAssertEqual(ScreenPlan.streamSize(points: ScreenSize(width: 1921, height: 1081), pixels: ScreenSize(width: 1921, height: 1081),
                                             pc: nil, sharp: false), ScreenSize(width: 1920, height: 1080))   // even numbers
    }

    func testPlannedPixelsAreRetinaWhenSharp() {
        let points = ScreenSize(width: 1536, height: 864)
        XCTAssertEqual(ScreenPlan.plannedPixels(points: points, pc: pc1080, sharp: true), ScreenSize(width: 3072, height: 1728))
        XCTAssertEqual(ScreenPlan.plannedPixels(points: points, pc: pc1080, sharp: false), points)
        XCTAssertEqual(ScreenPlan.plannedPixels(points: pc1080, pc: pc1080, sharp: true), ScreenSize(width: 3840, height: 2160))
        XCTAssertEqual(ScreenPlan.plannedPixels(points: points, pc: nil, sharp: true), points)
    }

    // ── Sharp only where it costs no frames ─────────────────────────────────

    func testOneScreenAt60FPSIsSharp() {
        let sharp = [(width: 1920, height: 1080)], light = [(width: 1536, height: 864)]
        XCTAssertTrue(ScreenPlan.streamsSharp(preset: .balanced, fps: 60, sharp: sharp, light: light))
        XCTAssertTrue(ScreenPlan.streamsSharp(preset: .high, fps: 60, sharp: sharp, light: light))   // a 60 Hz PC
    }

    func testAbove60FPSAndOnBatterySaverItStaysLight() {
        let sharp = [(width: 1920, height: 1080)], light = [(width: 1536, height: 864)]
        XCTAssertFalse(ScreenPlan.streamsSharp(preset: .high, fps: 120, sharp: sharp, light: light))
        XCTAssertFalse(ScreenPlan.streamsSharp(preset: .batterySaver, fps: 30, sharp: sharp, light: light))
    }

    func testScreensThatWouldLoseFramesSharpStayLight() {
        // Four 1920×1080 PCs at 125 %: light 4 × 1536×864 at 60 fits, sharp 4 × 1920×1080 only at 45
        let light = Array(repeating: (width: 1536, height: 864), count: 4)
        let sharp = Array(repeating: (width: 1920, height: 1080), count: 4)
        XCTAssertFalse(ScreenPlan.streamsSharp(preset: .balanced, fps: 60, sharp: sharp, light: light))
        // Three of them: both at 60
        XCTAssertTrue(ScreenPlan.streamsSharp(preset: .balanced, fps: 60, sharp: Array(sharp.prefix(3)), light: Array(light.prefix(3))))
        // A large PC at 60 FPS on High: sharp 2560×1600 fits 60 (what it streams), though not 120
        XCTAssertTrue(ScreenPlan.streamsSharp(preset: .high, fps: 60, sharp: [(2560, 1600)], light: [(1706, 1066)]))
    }

    // ── Which mode macOS gets ───────────────────────────────────────────────

    private func modes() -> [DisplayModeChoice.Facts] {
        [.init(width: 1536, height: 864, pixelWidth: 1536, pixelHeight: 864, hz: 120),
         .init(width: 1536, height: 864, pixelWidth: 1536, pixelHeight: 864, hz: 60),
         .init(width: 1536, height: 864, pixelWidth: 3072, pixelHeight: 1728, hz: 120),
         .init(width: 1536, height: 864, pixelWidth: 3072, pixelHeight: 1728, hz: 60),
         .init(width: 1920, height: 1080, pixelWidth: 1920, pixelHeight: 1080, hz: 60),
         .init(width: 768, height: 432, pixelWidth: 1536, pixelHeight: 864, hz: 60)]
    }

    func testRetinaIsPickedWhenAskedForAndOffered() {
        let m = modes()
        XCTAssertEqual(DisplayModeChoice.pick(m, size: ScreenSize(width: 1536, height: 864), retina: true, hz: 60), 3)
        XCTAssertEqual(DisplayModeChoice.pick(m, size: ScreenSize(width: 1536, height: 864), retina: true, hz: 120), 2)
        XCTAssertEqual(DisplayModeChoice.pick(m, size: ScreenSize(width: 1536, height: 864), retina: false, hz: 60), 1)
        XCTAssertTrue(m[3].isRetina && !m[1].isRetina)
    }

    func testWithoutRetinaTheOneToOneModeAndAnotherRateIfNeeded() {
        let m = modes()
        // 1920×1080 has no Retina mode: its 1× one
        XCTAssertEqual(DisplayModeChoice.pick(m, size: ScreenSize(width: 1920, height: 1080), retina: true, hz: 60), 4)
        // No 120 Hz mode of that size: the 60 Hz one
        XCTAssertEqual(DisplayModeChoice.pick(m, size: ScreenSize(width: 1920, height: 1080), retina: false, hz: 120), 4)
        // A size it does not offer
        XCTAssertNil(DisplayModeChoice.pick(m, size: ScreenSize(width: 2560, height: 1440), retina: true, hz: 60))
    }

    func testTheSameModeIsRecognizedAndARetinaOneIsNotThe1xOne() {
        let m = modes()
        XCTAssertEqual(m[3], DisplayModeChoice.Facts(width: 1536, height: 864, pixelWidth: 3072, pixelHeight: 1728, hz: 59.94))
        XCTAssertNotEqual(m[3], m[1])
        XCTAssertEqual(m[3].text, "1536×864 Retina @ 60 Hz")
        XCTAssertEqual(m[1].text, "1536×864 @ 60 Hz")
    }

    func testMaxPixelsMakeRoomForTheRetinaSizesWithinTheLimit() {
        let offered = [ScreenSize(width: 1280, height: 720), ScreenSize(width: 1536, height: 864), ScreenSize(width: 1600, height: 900),
                       ScreenSize(width: 1920, height: 1080), ScreenSize(width: 2560, height: 1440)]
        // Every size Retina (all within the limit): room for 2560×1440 at twice the pixels
        let retina = offered.filter { ScreenPlan.retina(size: $0, pc: pc1080) }
        XCTAssertEqual(retina, offered)
        XCTAssertEqual(VirtualDisplayManager.maxPixels(offered: offered, retina: retina), ScreenSize(width: 5120, height: 2880))
        // Without Retina sizes: the largest offered, as before
        XCTAssertEqual(VirtualDisplayManager.maxPixels(offered: offered, retina: []), ScreenSize(width: 2560, height: 1440))
        // A Retina size beyond the limit is left out (it stays 1×)
        XCTAssertEqual(VirtualDisplayManager.maxPixels(offered: [ScreenSize(width: 3840, height: 2160)],
                                                       retina: [ScreenSize(width: 3840, height: 2160)]),
                       ScreenSize(width: 3840, height: 2160))
    }
}
