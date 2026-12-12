// =============================================================================
// DisplayFollowTests.swift — Resolutions, and the Dock at a PC's screen's edge
// =============================================================================
// The resolutions a PC's screen offers (ScreenPlan.resolutions) and when a
// PC's pointer is held at the Dock's edge (EdgeHold). What macOS does with
// them was measured with tools/screens-bench.sh fullscreen.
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
        XCTAssertEqual(hold.tick(now: 10.02, bounds: screen, edge: .bottom), .wait, "one passing by is left alone")
        var points: [CGPoint] = []
        var now = 10.1
        while case .push(let p, let dx, let dy) = hold.tick(now: now, bounds: screen, edge: .bottom) {
            XCTAssertEqual(p.y, 963, "on the edge's last row")
            XCTAssertEqual(dy, 0)
            XCTAssertEqual(abs(dx), 1, "a point at a time")
            points.append(p)
            now += 1.0 / 60
        }
        XCTAssertEqual(Double(points.count) / 60, EdgeHold.lasting, accuracy: 0.1, "about two seconds, then it stops")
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

    func testThePCsPushesMoveTheGlideInsteadOfPullingThePointerBack() {
        var hold = EdgeHold()
        XCTAssertEqual(hold.moved(to: CGPoint(x: -700, y: 963), bounds: screen, edge: .bottom, now: 0, pushed: true), .arrived)
        // Pushes at 120 a second while it glides: the glide carries the pointer
        XCTAssertEqual(hold.moved(to: CGPoint(x: -700, y: 963), bounds: screen, edge: .bottom, now: 0.05, pushed: true), .resting)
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
        guard case .push(let p, let dx, let dy) = hold.tick(now: 0.2, bounds: screen, edge: .left) else { return XCTFail("no push") }
        XCTAssertEqual(p.x, -1536, "on the left edge")
        XCTAssertEqual(dx, 0)
        XCTAssertEqual(abs(dy), 1, "it glides up or down along it")
    }
}
