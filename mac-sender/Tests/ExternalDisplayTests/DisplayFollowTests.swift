// =============================================================================
// DisplayFollowTests.swift — Resolutions, and the Dock at a PC's screen's edge
// =============================================================================
// The resolutions a PC's screen offers (ScreenPlan.resolutions), when a PC's
// pointer is held at the Dock's edge (EdgeHold), and when its screen's capture
// pauses so that the Dock can come (DockPause). What macOS does with them was
// measured with tools/screens-bench.sh fullscreen, dockfull and dockpause.
// =============================================================================

import XCTest
@testable import ExternalDisplay

final class DisplayFollowTests: XCTestCase {

    private func sizes(_ list: [ScreenSize]) -> [String] { list.map(\.text) }

    // ── Resolutions ─────────────────────────────────────────────────────────

    func testAPCsScreenOffersTheUsualSizesOfItsShape() {
        // A 1920×1080 laptop at 125 %: its own size, its pixels, the usual 16:9 ones up to 1440
        let laptop = ScreenPlan.resolutions(automatic: ScreenSize(width: 1536, height: 864), pixelsWide: 1920, pixelsHigh: 1080)
        XCTAssertEqual(sizes(laptop), ["1280 × 720", "1536 × 864", "1600 × 900", "1920 × 1080", "2560 × 1440"])
        // 16:10 at 150 %: no odd widths (1422 × 800 is not offered)
        let wide = ScreenPlan.resolutions(automatic: ScreenSize(width: 1706, height: 1066), pixelsWide: 2560, pixelsHigh: 1600)
        XCTAssertTrue(wide.contains(ScreenSize(width: 1706, height: 1066)), "its own size, whatever it is")
        XCTAssertTrue(wide.contains(ScreenSize(width: 2560, height: 1600)) && wide.contains(ScreenSize(width: 1920, height: 1200)))
        XCTAssertFalse(wide.contains { $0.width % 2 == 1 || $0.height > 2160 })
        // A PC that says no size: the Mac's size and its shape's usual ones
        let old = ScreenPlan.resolutions(automatic: ScreenSize(width: 1920, height: 1080))
        XCTAssertEqual(sizes(old), ["1280 × 720", "1536 × 864", "1600 × 900", "1920 × 1080", "2560 × 1440"])
        // Portrait: the same, turned
        let portrait = ScreenPlan.resolutions(automatic: ScreenSize(width: 1080, height: 1920), pixelsWide: 1080, pixelsHigh: 1920)
        XCTAssertTrue(portrait.contains(ScreenSize(width: 720, height: 1280)) && portrait.allSatisfy { $0.height > $0.width })
        // Smallest first, no repeats
        XCTAssertEqual(laptop, laptop.sorted { $0.width * $0.height < $1.width * $1.height })
        XCTAssertEqual(Set(laptop).count, laptop.count)
    }

    // ── The Dock at the edge ────────────────────────────────────────────────

    private let screen = CGRect(x: -1536, y: 100, width: 1536, height: 864)

    func testOnlyAPointerAtTheDocksEdgeIsHeldThere() {
        XCTAssertEqual(EdgeHold.onEdge(CGPoint(x: -700, y: 963), of: screen, edge: .bottom), CGPoint(x: -700, y: 963))
        XCTAssertEqual(EdgeHold.onEdge(CGPoint(x: -700, y: 961), of: screen, edge: .bottom), CGPoint(x: -700, y: 963),
                       "a strip at a PC's screen's edge (its taskbar's) still counts: moved onto the last row")
        XCTAssertNil(EdgeHold.onEdge(CGPoint(x: -700, y: 950), of: screen, edge: .bottom))
        XCTAssertNotNil(EdgeHold.onEdge(CGPoint(x: -1536, y: 500), of: screen, edge: .left))
        XCTAssertNil(EdgeHold.onEdge(CGPoint(x: -1536, y: 500), of: screen, edge: .right))
        XCTAssertNotNil(EdgeHold.onEdge(CGPoint(x: -1, y: 500), of: screen, edge: .right))
    }

    func testAPointerRestingAtTheEdgeGlidesAlongItForAWhile() {
        var hold = EdgeHold()
        XCTAssertEqual(hold.moved(to: CGPoint(x: -700, y: 963), bounds: screen, edge: .bottom, now: 10), .arrived)
        XCTAssertEqual(EdgeHold.offEdge(CGPoint(x: -700, y: 963), of: screen, edge: .bottom), CGPoint(x: -700, y: 961),
                       "it waits two points inside the edge: macOS must not see it there before its screen is ready")
        XCTAssertNotNil(EdgeHold.onEdge(CGPoint(x: -700, y: 961), of: screen, edge: .bottom), "still held there")
        XCTAssertEqual(hold.tick(now: 10.02, bounds: screen, edge: .bottom), .wait, "one passing by is left alone")
        XCTAssertEqual(hold.tick(now: 10.09, bounds: screen, edge: .bottom, ready: false), .ready,
                       "it rested: its screen gets ready (its capture stops)")
        XCTAssertEqual(hold.tick(now: 10.1, bounds: screen, edge: .bottom, ready: false), .wait, "not ready yet")
        XCTAssertEqual(hold.tick(now: 10.11, bounds: screen, edge: .bottom, ready: true), .push(CGPoint(x: -700, y: 963), dx: 0, dy: 2),
                       "ready: onto the edge, as the PC's move would have taken it")
        var points: [CGPoint] = []
        var now = 10.11 + 1.0 / 60
        while case .push(let p, let dx, let dy) = hold.tick(now: now, bounds: screen, edge: .bottom) {
            XCTAssertEqual(p.y, 963, "on the edge's last row")
            XCTAssertEqual(dy, 0)
            XCTAssertEqual(abs(dx), 1, "a point at a time")
            points.append(p)
            now += 1.0 / 60
        }
        XCTAssertEqual(Double(points.count + 1) / 60, EdgeHold.lasting, accuracy: 0.1, "about two seconds, then it stops")
        // The screen's middle is at x −768: it glides that way, and back
        XCTAssertEqual(points.map(\.x).max(), -700)
        XCTAssertEqual(points.map(\.x).min(), -700 - CGFloat(EdgeHold.glide), "a glide towards the middle, and back")
        XCTAssertEqual(points[1].x - points[0].x, -1)
        XCTAssertEqual(hold.tick(now: now + 5, bounds: screen, edge: .bottom), .done)
        XCTAssertEqual(hold.moved(to: CGPoint(x: -600, y: 963), bounds: screen, edge: .bottom, now: now + 6), .stays,
                       "along the edge: an ordinary move, not another glide until it has left it")
        XCTAssertEqual(hold.moved(to: CGPoint(x: -600, y: 500), bounds: screen, edge: .bottom, now: now + 7), .away)
        XCTAssertEqual(hold.tick(now: now + 7, bounds: screen, edge: .bottom), .done, "away from the edge: nothing")
        XCTAssertEqual(hold.moved(to: CGPoint(x: -600, y: 963), bounds: screen, edge: .bottom, now: now + 8), .arrived,
                       "back: again")
        hold.end()   // a click
        XCTAssertEqual(hold.tick(now: now + 8.2, bounds: screen, edge: .bottom), .done)
    }

    func testAScreenThatIsNeverReadyStillGetsItsGlide() {
        var hold = EdgeHold()
        XCTAssertEqual(hold.moved(to: CGPoint(x: -700, y: 963), bounds: screen, edge: .bottom, now: 0), .arrived)
        XCTAssertEqual(hold.tick(now: 0.1, bounds: screen, edge: .bottom, ready: false), .ready)
        XCTAssertEqual(hold.tick(now: 0.2, bounds: screen, edge: .bottom, ready: false), .wait)
        guard case .push = hold.tick(now: 0.1 + EdgeHold.gateWait, bounds: screen, edge: .bottom, ready: false) else {
            return XCTFail("it glides after gateWait anyway")
        }
    }

    func testThePCsPushesMoveTheGlideInsteadOfPullingThePointerBack() {
        var hold = EdgeHold()
        XCTAssertEqual(hold.moved(to: CGPoint(x: -700, y: 963), bounds: screen, edge: .bottom, now: 0, pushed: true), .arrived)
        // Pushes at 120 a second while it glides: the glide carries the pointer
        XCTAssertEqual(hold.moved(to: CGPoint(x: -700, y: 963), bounds: screen, edge: .bottom, now: 0.05, pushed: true), .resting)
        XCTAssertEqual(hold.tick(now: 0.09, bounds: screen, edge: .bottom), .ready)
        guard case .push(let onto, _, _) = hold.tick(now: 0.095, bounds: screen, edge: .bottom) else { return XCTFail("not onto the edge") }
        XCTAssertEqual(onto.x, -700)
        guard case .push(let first, _, _) = hold.tick(now: 0.1, bounds: screen, edge: .bottom) else { return XCTFail("no glide") }
        XCTAssertEqual(first.x, -700)
        // The PC's pointer moved along the edge meanwhile: the glide goes on from there
        XCTAssertEqual(hold.moved(to: CGPoint(x: -650, y: 962), bounds: screen, edge: .bottom, now: 0.11), .resting)
        guard case .push(let next, _, _) = hold.tick(now: 0.12, bounds: screen, edge: .bottom) else { return XCTFail("no glide") }
        XCTAssertEqual(next, CGPoint(x: -651, y: 963), "one point along, from the PC's new place")
        // The glide is over: a plain move is an ordinary one, a push glides again
        XCTAssertEqual(hold.tick(now: 3, bounds: screen, edge: .bottom), .done)
        XCTAssertEqual(hold.moved(to: CGPoint(x: -650, y: 963), bounds: screen, edge: .bottom, now: 3.1), .stays)
        XCTAssertEqual(hold.moved(to: CGPoint(x: -650, y: 963), bounds: screen, edge: .bottom, now: 3.2, pushed: true), .arrived,
                       "a hand that keeps pushing gets the Dock again")
        XCTAssertEqual(hold.tick(now: 3.21, bounds: screen, edge: .bottom), .wait)
        // A button down: nothing held
        hold.end()
        XCTAssertEqual(hold.moved(to: CGPoint(x: -650, y: 963), bounds: screen, edge: .bottom, now: 3.3), .arrived)
    }

    func testAtTheSideTheDockIsPushedSideways() {
        var hold = EdgeHold()
        XCTAssertEqual(hold.moved(to: CGPoint(x: -1535, y: 400), bounds: screen, edge: .left, now: 0), .arrived)
        XCTAssertEqual(EdgeHold.offEdge(CGPoint(x: -1535, y: 400), of: screen, edge: .left).x, -1534, "two points inside")
        XCTAssertEqual(hold.tick(now: 0.1, bounds: screen, edge: .left), .ready)
        XCTAssertEqual(hold.tick(now: 0.11, bounds: screen, edge: .left), .push(CGPoint(x: -1536, y: 400), dx: -2, dy: 0),
                       "onto the left edge")
        guard case .push(let p, let dx, let dy) = hold.tick(now: 0.2, bounds: screen, edge: .left) else { return XCTFail("no push") }
        XCTAssertEqual(p.x, -1536, "on the left edge")
        XCTAssertEqual(dx, 0)
        XCTAssertEqual(abs(dy), 1, "it glides up or down along it")
    }

    // ── The capture paused for the Dock (1.1.2) ─────────────────────────────

    private let pcScreen: CGDirectDisplayID = 5
    private let macScreen: CGDirectDisplayID = 1

    func testTheCapturePausesOnlyWhenTheDockMustComeFromElsewhere() {
        var pause = DockPause()
        XCTAssertFalse(pause.glideStarted(on: pcScreen, dockOn: pcScreen, spansDisplays: false, now: 0),
                       "the Dock is there already: the picture goes on")
        XCTAssertFalse(pause.glideStarted(on: pcScreen, dockOn: nil, spansDisplays: false, now: 0),
                       "not known where it is (it hides itself): no picture stands still on a guess")
        XCTAssertFalse(pause.glideStarted(on: pcScreen, dockOn: macScreen, spansDisplays: true, now: 0),
                       "one Space across the displays: the Dock stays on the main one whatever happens")
        XCTAssertFalse(pause.glideStarted(on: pcScreen, dockOn: macScreen, spansDisplays: false, heldByFullScreen: true, now: 0),
                       "an app full screen where the Dock is: nothing brings it, the picture goes on")
        XCTAssertTrue(pause.glideStarted(on: pcScreen, dockOn: macScreen, spansDisplays: false, now: 0))
        XCTAssertEqual(pause.since, 0)
        XCTAssertFalse(pause.glideStarted(on: pcScreen, dockOn: macScreen, spansDisplays: false, now: 0.1), "paused already")
    }

    func testTheCaptureStopsBeforeThePointerReachesTheEdgeAndRunsAgainAMomentAfter() {
        var pause = DockPause()
        XCTAssertTrue(pause.glideStarted(on: pcScreen, dockOn: macScreen, spansDisplays: false, now: 10))
        XCTAssertFalse(pause.tick(on: pcScreen, dockOn: macScreen, now: 10.02), "stopping")
        pause.pointerOnEdge(now: 10.03)   // stopped: the pointer onto the edge
        XCTAssertEqual(pause.edgeAt, 10.03)
        XCTAssertFalse(pause.tick(on: pcScreen, dockOn: macScreen, now: 10.03 + DockPause.resumeAfter - 0.01))
        XCTAssertTrue(pause.tick(on: pcScreen, dockOn: macScreen, now: 10.03 + DockPause.resumeAfter),
                      "macOS has decided: the picture goes on, the PC sees the Dock come")
        XCTAssertNil(pause.since)
        XCTAssertLessThan(DockPause.resumeAfter, 0.3, "captured until 0.3 s after, the Dock did not come (dockpause)")
        XCTAssertEqual(pause.watch(on: pcScreen, dockOn: macScreen, now: 10.4), .waiting)
        XCTAssertFalse(pause.glideStarted(on: pcScreen, dockOn: macScreen, spansDisplays: false, now: 10.42),
                       "a push while it comes: no second pause")
        XCTAssertEqual(pause.watch(on: pcScreen, dockOn: pcScreen, now: 10.5), .came)
        XCTAssertEqual(pause.watch(on: pcScreen, dockOn: pcScreen, now: 10.6), .idle)
        XCTAssertTrue(pause.glideStarted(on: pcScreen, dockOn: macScreen, spansDisplays: false, now: 20),
                      "the Dock went back to this Mac's screen: it may come again at once")
    }

    func testTheCaptureRunsAgainAsSoonAsTheDockIsThere() {
        var pause = DockPause()
        XCTAssertTrue(pause.glideStarted(on: pcScreen, dockOn: macScreen, spansDisplays: false, now: 0))
        pause.pointerOnEdge(now: 0.01)
        XCTAssertTrue(pause.tick(on: pcScreen, dockOn: pcScreen, now: 0.1))
        XCTAssertEqual(pause.watch(on: pcScreen, dockOn: pcScreen, now: 0.15), .idle, "nothing left to watch")
        XCTAssertFalse(pause.glideEnded(), "captured again already when the glide ends")
    }

    func testWhenTheDockDoesNotComeNoPauseForAWhile() {
        var pause = DockPause()
        XCTAssertTrue(pause.glideStarted(on: pcScreen, dockOn: macScreen, spansDisplays: false, now: 0))
        pause.pointerOnEdge(now: 0.01)
        XCTAssertTrue(pause.tick(on: pcScreen, dockOn: macScreen, now: 0.3))
        XCTAssertEqual(pause.watch(on: pcScreen, dockOn: macScreen, now: 1.0), .waiting)
        XCTAssertEqual(pause.watch(on: pcScreen, dockOn: macScreen, now: 0.01 + DockPause.comesWithin), .failed)
        XCTAssertFalse(pause.glideStarted(on: pcScreen, dockOn: macScreen, spansDisplays: false, now: 5),
                       "a hand that keeps pushing does not freeze the picture every time")
        XCTAssertTrue(pause.glideStarted(on: pcScreen, dockOn: macScreen, spansDisplays: false,
                                         now: 0.01 + DockPause.comesWithin + DockPause.notAgainFor))
        // A capture that never says it stopped: the picture goes on after comesWithin, and that counts as a failure
        var stuck = DockPause()
        XCTAssertTrue(stuck.glideStarted(on: pcScreen, dockOn: macScreen, spansDisplays: false, now: 0))
        XCTAssertFalse(stuck.tick(on: pcScreen, dockOn: macScreen, now: 1.0))
        XCTAssertTrue(stuck.tick(on: pcScreen, dockOn: macScreen, now: DockPause.comesWithin))
        XCTAssertFalse(stuck.glideStarted(on: pcScreen, dockOn: macScreen, spansDisplays: false, now: 3))
    }

    func testThisMacsSpacesAreRead() {
        // Read only, whatever this Mac shows now: no crash, a plain answer (a display that is not there: no)
        _ = DockPlace.showsFullScreen(CGMainDisplayID())
        XCTAssertFalse(DockPlace.showsFullScreen(0xFFFF_FFF0))
    }

    func testThePointerLeavingTheEdgeEndsThePause() {
        var pause = DockPause()
        XCTAssertTrue(pause.glideStarted(on: pcScreen, dockOn: macScreen, spansDisplays: false, now: 0))
        XCTAssertTrue(pause.glideEnded(), "captured again at once")
        XCTAssertFalse(pause.glideEnded())
        XCTAssertTrue(pause.tick(on: pcScreen, dockOn: macScreen, now: 0.1), "a late tick finds nothing paused")
        XCTAssertEqual(pause.watch(on: pcScreen, dockOn: macScreen, now: 0.1), .idle)
        XCTAssertTrue(pause.glideStarted(on: pcScreen, dockOn: macScreen, spansDisplays: false, now: 0.5),
                      "it left on its own: not a failure, the next rest pauses again")
        pause.end()   // the capture was made again meanwhile
        XCTAssertNil(pause.since)
    }
}
