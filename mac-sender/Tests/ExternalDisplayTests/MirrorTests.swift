// =============================================================================
// MirrorTests.swift — Mirror as macOS mirrors (MirrorPlan, MacDisplayModes)
// =============================================================================
// Which display leads the mirror set ("Optimize for"), what to change to get
// there, what macOS mirrors now as the app's settings (a change made in System
// Settings → Displays), and this Mac's display's resolutions as System
// Settings lists them. What macOS does with them: the loopback's real mode
// (f1-follow) and tools/screens-bench.sh.
// =============================================================================

import XCTest
@testable import ExternalDisplay

final class MirrorTests: XCTestCase {

    private let mac: CGDirectDisplayID = 1
    private let a: MirrorPlan.Screen = ("pc-a", 5)
    private let b: MirrorPlan.Screen = ("pc-b", 6)
    private let none = kCGNullDirectDisplay

    /// "The display each display mirrors now", from a table
    private func now(_ table: [CGDirectDisplayID: CGDirectDisplayID]) -> (CGDirectDisplayID) -> CGDirectDisplayID {
        { table[$0] ?? kCGNullDirectDisplay }
    }

    private func change(_ display: CGDirectDisplayID, _ mirrors: CGDirectDisplayID) -> MirrorPlan.Change {
        MirrorPlan.Change(display: display, mirrors: mirrors)
    }

    // ── Who leads ───────────────────────────────────────────────────────────

    func testOptimizeForPicksTheMastersResolution() {
        XCTAssertNil(MirrorPlan.master(mac: mac, mirroring: [], optimizedFor: MirrorPlan.mac), "no PC mirrors: no set")
        XCTAssertEqual(MirrorPlan.master(mac: mac, mirroring: [a, b], optimizedFor: MirrorPlan.mac), mac)
        XCTAssertEqual(MirrorPlan.master(mac: mac, mirroring: [a, b], optimizedFor: "pc-b"), 6)
        XCTAssertEqual(MirrorPlan.master(mac: mac, mirroring: [b, a], optimizedFor: "pc-gone"), 5,
                       "the PC chosen is not there: the first PC's screen, not this Mac's")
        XCTAssertEqual(MirrorPlan.master(mac: mac, mirroring: [b], optimizedFor: MirrorPlan.anyPC), 6)
        XCTAssertEqual(MirrorPlan.leader(mac: mac, mirroring: [a, b], optimizedFor: "pc-b"), "pc-b")
        XCTAssertEqual(MirrorPlan.leader(mac: mac, mirroring: [a], optimizedFor: MirrorPlan.anyPC), "pc-a")
        XCTAssertEqual(MirrorPlan.leader(mac: mac, mirroring: [a], optimizedFor: MirrorPlan.mac), MirrorPlan.mac)
        XCTAssertEqual(MirrorPlan.leader(mac: mac, mirroring: [], optimizedFor: "pc-a"), MirrorPlan.mac)
    }

    // ── What to change ──────────────────────────────────────────────────────

    func testMirrorOptimizedForThisMac() {
        XCTAssertEqual(MirrorPlan.changes(mac: mac, mirroring: [a], extending: [], optimizedFor: MirrorPlan.mac, now: now([:])),
                       [change(5, mac)], "the PC's screen mirrors this Mac's display")
        XCTAssertEqual(MirrorPlan.changes(mac: mac, mirroring: [a], extending: [], optimizedFor: MirrorPlan.mac,
                                          now: now([5: mac])), [], "as it is already: nothing")
    }

    func testMirrorOptimizedForThePC() {
        XCTAssertEqual(MirrorPlan.changes(mac: mac, mirroring: [a], extending: [], optimizedFor: "pc-a", now: now([:])),
                       [change(mac, 5)], "this Mac's display mirrors the PC's screen")
        // From optimized for this Mac: the PC's screen let go of first, then this Mac's display mirrors it
        XCTAssertEqual(MirrorPlan.changes(mac: mac, mirroring: [a], extending: [], optimizedFor: "pc-a", now: now([5: mac])),
                       [change(5, none), change(mac, 5)])
        // And back
        XCTAssertEqual(MirrorPlan.changes(mac: mac, mirroring: [a], extending: [], optimizedFor: MirrorPlan.mac,
                                          now: now([mac: 5])), [change(mac, none), change(5, mac)])
        // Two PCs, optimized for B: this Mac's display and A's screen show B's
        XCTAssertEqual(MirrorPlan.changes(mac: mac, mirroring: [a, b], extending: [], optimizedFor: "pc-b", now: now([:])),
                       [change(mac, 6), change(5, 6)])
    }

    func testExtendLetsGoOfTheMirrorSet() {
        XCTAssertEqual(MirrorPlan.changes(mac: mac, mirroring: [], extending: [5], optimizedFor: MirrorPlan.mac, now: now([5: mac])),
                       [change(5, none)])
        XCTAssertEqual(MirrorPlan.changes(mac: mac, mirroring: [], extending: [5], optimizedFor: "pc-a", now: now([mac: 5])),
                       [change(mac, none)], "this Mac's display on its own again")
        // A projector this Mac's display mirrors is the user's own: left alone
        XCTAssertEqual(MirrorPlan.changes(mac: mac, mirroring: [], extending: [5], optimizedFor: MirrorPlan.mac,
                                          now: now([mac: 9])), [])
        // One PC mirrors, the other extends
        XCTAssertEqual(MirrorPlan.changes(mac: mac, mirroring: [a], extending: [6], optimizedFor: MirrorPlan.mac,
                                          now: now([6: mac])), [change(6, none), change(5, mac)])
    }

    // ── What macOS mirrors now, as the app's settings ───────────────────────

    func testWhatSystemSettingsMirrorsIsRead() {
        let screens = [a, b]
        func shown(_ table: [CGDirectDisplayID: CGDirectDisplayID]) -> (CGDirectDisplayID) -> CGDirectDisplayID {
            { table[$0] ?? $0 }
        }
        XCTAssertEqual(MirrorPlan.observe(mac: mac, screens: screens, shown: shown([:])), MirrorPlan.Observed())
        XCTAssertEqual(MirrorPlan.observe(mac: mac, screens: screens, shown: shown([5: mac])),
                       MirrorPlan.Observed(mirroring: ["pc-a"], leader: MirrorPlan.mac), "A mirrors this Mac")
        XCTAssertEqual(MirrorPlan.observe(mac: mac, screens: screens, shown: shown([mac: 5])),
                       MirrorPlan.Observed(mirroring: ["pc-a"], leader: "pc-a"), "optimized for A")
        XCTAssertEqual(MirrorPlan.observe(mac: mac, screens: screens, shown: shown([mac: 5, 6: 5])),
                       MirrorPlan.Observed(mirroring: ["pc-a", "pc-b"], leader: "pc-a"))
        XCTAssertEqual(MirrorPlan.observe(mac: mac, screens: screens, shown: shown([mac: 9, 5: 9])),
                       MirrorPlan.Observed(mirroring: ["pc-a"], leader: MirrorPlan.mac),
                       "a projector leads: counted as this Mac's side")
        XCTAssertEqual(MirrorPlan.observe(mac: mac, screens: screens, shown: shown([6: 5])), MirrorPlan.Observed(),
                       "B mirrors A, this Mac is not in that set")
    }

    func testTheAppTakesSystemSettingsOver() {
        let both = ["pc-a", "pc-b"]
        XCTAssertEqual(MirrorPlan.adopted(MirrorPlan.Observed(mirroring: ["pc-a", "pc-b"], leader: "pc-b"), screens: both),
                       MirrorPlan.Adopted(mirrorsAll: true, perPC: [:], optimizedFor: "pc-b"), "every PC mirrors: Mirror")
        XCTAssertEqual(MirrorPlan.adopted(MirrorPlan.Observed(), screens: both),
                       MirrorPlan.Adopted(mirrorsAll: false, perPC: ["pc-a": false, "pc-b": false], optimizedFor: nil),
                       "none: Extend, and no PC set to show this Mac's screen")
        XCTAssertEqual(MirrorPlan.adopted(MirrorPlan.Observed(mirroring: ["pc-a"], leader: MirrorPlan.mac), screens: both),
                       MirrorPlan.Adopted(mirrorsAll: false, perPC: ["pc-a": true, "pc-b": false], optimizedFor: MirrorPlan.mac),
                       "one of two: Extend, that PC set to show this Mac's screen")
    }

    // ── This Mac's display's resolutions ────────────────────────────────────

    private func mode(_ w: Int, _ h: Int, _ pw: Int, _ ph: Int) -> MacDisplayModes.Mode {
        MacDisplayModes.Mode(size: ScreenSize(width: w, height: h), pixels: ScreenSize(width: pw, height: ph), hz: 60, usable: true)
    }

    func testThisMacsResolutionsAreSystemSettingsOnes() {
        // A 15-inch MacBook Air (2880 × 1864), as macOS lists its modes
        let air = [mode(960, 600, 1920, 1200), mode(1024, 640, 2048, 1280), mode(1024, 663, 2048, 1326), mode(1280, 800, 2560, 1600),
                   mode(1280, 828, 2560, 1656), mode(1440, 900, 2880, 1800), mode(1440, 932, 2880, 1864), mode(1710, 1068, 3420, 2136),
                   mode(1710, 1107, 3420, 2214), mode(1920, 1200, 1920, 1200), mode(1920, 1200, 3840, 2400),
                   mode(1920, 1243, 3840, 2486), mode(2048, 1280, 2048, 1280), mode(2048, 1326, 2048, 1326),
                   mode(2560, 1656, 2560, 1656), mode(2880, 1800, 2880, 1800), mode(2880, 1864, 2880, 1864)]
        XCTAssertEqual(MacDisplayModes.offered(air).map(\.text),
                       ["1024 × 663", "1280 × 828", "1440 × 932", "1710 × 1107", "1920 × 1243"],
                       "its own shape, sharp (HiDPI) only")
        // A monitor without HiDPI: its sizes of its shape
        let monitor = [mode(1280, 720, 1280, 720), mode(1600, 900, 1600, 900), mode(1920, 1080, 1920, 1080),
                       mode(1280, 1024, 1280, 1024)]
        XCTAssertEqual(MacDisplayModes.offered(monitor).map(\.text), ["1280 × 720", "1600 × 900", "1920 × 1080"])
        XCTAssertEqual(MacDisplayModes.offered([]), [])
    }
}
