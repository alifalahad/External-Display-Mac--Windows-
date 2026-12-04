// =============================================================================
// ControlTests.swift — One PC controls, the others watch (SCREENS.md S3): who
// has the mouse and keyboard, what F9 does, the new messages and setting, and
// which window gets the keyboard focus
// =============================================================================

import XCTest
import CoreGraphics
@testable import ExternalDisplay

final class ControlTests: XCTestCase {

    /// F9 on "B" with these circumstances (A has control, connected, used it just now)
    private func f9(mayControl: Bool = true, asksFirst: Bool = false, showsScreen: Bool = true,
                    controller: String? = "A", connected: Bool = true, idle: Double = 1,
                    freeAfter: Double = ControlPolicy.freeAfterSeconds) -> ControlPolicy.Answer {
        ControlPolicy.request(requester: "B", mayControl: mayControl, asksFirst: asksFirst, showsScreen: showsScreen,
                              controller: controller, controllerConnected: connected,
                              idleSeconds: idle, freeAfter: freeAfter)
    }

    // ── F9 ──────────────────────────────────────────────────────────────────

    func testF9TakesControlAtOnceOrAsksFirst() {
        XCTAssertEqual(f9(), .takeNow)                         // "F9 takes them"
        XCTAssertEqual(f9(asksFirst: true), .ask)              // "F9 asks me first", A uses them
        XCTAssertEqual(f9(mayControl: false), .notAllowed)     // view only: never
        XCTAssertEqual(f9(mayControl: false, controller: nil), .notAllowed)
        XCTAssertEqual(f9(showsScreen: false), .noScreen)      // waiting for a screen: nothing to control from
        XCTAssertEqual(ControlPolicy.request(requester: "A", mayControl: true, asksFirst: true, showsScreen: true,
                                             controller: "A", controllerConnected: true, idleSeconds: 0, freeAfter: 120),
                       .already)
    }

    func testFreeControlIsTakenWithoutAsking() {
        // Nobody has it
        XCTAssertEqual(f9(asksFirst: true, controller: nil), .takeNow)
        // Its PC lost its connection: kept for it (D8), but free for F9
        XCTAssertEqual(f9(asksFirst: true, connected: false), .takeNow)
        // Not used for the time set on the Mac (2 minutes by default)
        XCTAssertEqual(f9(asksFirst: true, idle: 119.9), .ask)
        XCTAssertEqual(f9(asksFirst: true, idle: 120), .takeNow)
        XCTAssertEqual(f9(asksFirst: true, idle: 61, freeAfter: 60), .takeNow)
        // "never": not free by time, still free when its PC is away
        XCTAssertEqual(f9(asksFirst: true, idle: 100_000, freeAfter: 0), .ask)
        XCTAssertEqual(f9(asksFirst: true, connected: false, freeAfter: 0), .takeNow)
        XCTAssertTrue(ControlPolicy.isFree(controller: nil, controllerConnected: false, idleSeconds: 0, freeAfter: 0))
        XCTAssertFalse(ControlPolicy.isFree(controller: "A", controllerConnected: true, idleSeconds: 5, freeAfter: 120))
    }

    // ── Who has control when the screens change ─────────────────────────────

    private func shown(_ list: [(String, Bool)]) -> [ControlPolicy.Shown] {
        list.map { ControlPolicy.Shown(device: $0.0, mayControl: $0.1) }
    }

    func testControlStaysWithItsPCWhileItShowsOrIsKept() {
        let abc = shown([("A", true), ("B", true), ("C", true)])
        XCTAssertEqual(ControlPolicy.next(current: nil, showing: abc, kept: []), "A")      // the first PC
        XCTAssertEqual(ControlPolicy.next(current: "B", showing: abc, kept: []), "B")      // F9 gave it to B
        // B lost its connection: its screen is kept, and so is control (away)
        XCTAssertEqual(ControlPolicy.next(current: "B", showing: shown([("A", true), ("C", true)]), kept: ["B"]), "B")
        // B left for good (or did not come back in time): the first PC that shows
        XCTAssertEqual(ControlPolicy.next(current: "B", showing: shown([("A", true), ("C", true)]), kept: []), "A")
    }

    func testViewOnlyPCsNeverGetControl() {
        // B made view only on the Mac: control goes on
        XCTAssertEqual(ControlPolicy.next(current: "B", showing: shown([("A", true), ("B", false)]), kept: []), "A")
        // The first PC is view only: the next one
        XCTAssertEqual(ControlPolicy.next(current: nil, showing: shown([("A", false), ("B", true)]), kept: []), "B")
        // Only view-only PCs: nobody
        XCTAssertNil(ControlPolicy.next(current: nil, showing: shown([("A", false)]), kept: []))
        XCTAssertNil(ControlPolicy.next(current: "A", showing: [], kept: []))
        // A view-only PC allowed again while nobody has control: it gets it
        XCTAssertEqual(ControlPolicy.next(current: nil, showing: shown([("A", true)]), kept: []), "A")
    }

    func testOnePCAtATimeControlFollowsTheDisplay() {
        // D4: the display moved from A to B; A no longer shows and is not kept
        XCTAssertEqual(ControlPolicy.next(current: "A", showing: shown([("B", true)]), kept: []), "B")
        // A lost its connection: the display (and control) kept for it
        XCTAssertEqual(ControlPolicy.next(current: "A", showing: [], kept: ["A"]), "A")
    }

    // ── On the wire ─────────────────────────────────────────────────────────

    func testControlMessages() {
        XCTAssertEqual(MessageType.controlRequest.rawValue, 0x98)
        XCTAssertEqual(MessageType.controlState.rawValue, 0x99)
        XCTAssertEqual(HandshakeExtension.featureControl, 64)   // HELLO feature bit 6 (IdentityTests.cpp: the same)
        // Both only after the proof, and never in plaintext (D9)
        XCTAssertFalse(MessageRules.allowedBeforeProof(0x98))
        XCTAssertFalse(MessageRules.plaintextAllowed(.controlState))
        // The bytes the PC reads (NetworkTests.cpp checks the same)
        let other = ControlStatePayload(state: .other, otherName: "PC A").serialize()
        XCTAssertEqual(other.count, ControlStatePayload.size)
        XCTAssertEqual(Array(other.prefix(9)), [0x02, 0, 0, 0, 0x50, 0x43, 0x20, 0x41, 0])
        XCTAssertTrue(other.dropFirst(8).allSatisfy { $0 == 0 })
        XCTAssertEqual(ControlStatePayload.deserialize(from: other), ControlStatePayload(state: .other, otherName: "PC A"))
        let states: [ControlStatePayload.State] = [.here, .other, .asking, .refused, .away, .nobody]
        XCTAssertEqual(states.map(\.rawValue), [1, 2, 3, 4, 5, 6])
        var unknown = other
        unknown[unknown.startIndex] = 9
        XCTAssertNil(ControlStatePayload.deserialize(from: unknown))   // a newer state: ignored
        XCTAssertNil(ControlStatePayload.deserialize(from: other.prefix(67)))
    }

    func testTheSettingLoadsFromOlderPairings() throws {
        // A pairing saved before S3: F9 takes control at once, as before
        let old = #"{"control":true,"clipboard":true,"connectsOnItsOwn":true,"askBeforeTakingDisplay":false}"#
        let loaded = try JSONDecoder().decode(DevicePermissions.self, from: Data(old.utf8))
        XCTAssertFalse(loaded.askBeforeTakingControl)
        var asks = DevicePermissions()
        asks.askBeforeTakingControl = true
        let again = try JSONDecoder().decode(DevicePermissions.self, from: JSONEncoder().encode(asks))
        XCTAssertTrue(again.askBeforeTakingControl)
        XCTAssertEqual(asks.summary, "mouse and keyboard (F9 asks first), clipboard")
        XCTAssertEqual(DevicePermissions(control: false, askBeforeTakingControl: true).summary, "view only, clipboard")
    }

    // ── The pointer and the keyboard focus follow ───────────────────────────

    func testTheFocusGoesToTheFrontWindowOnThatScreen() {
        let pcB = CGRect(x: 1440, y: 0, width: 1536, height: 960)   // a PC's screen right of the Mac's
        let windows: [ControlHandover.WindowInfo] = [
            .init(pid: 1, bounds: CGRect(x: 1500, y: 0, width: 300, height: 24), layer: 25, alpha: 1),    // a menu-bar item
            .init(pid: 2, bounds: CGRect(x: 100, y: 100, width: 800, height: 600), layer: 0, alpha: 1),   // on the Mac's screen
            .init(pid: 3, bounds: CGRect(x: 1600, y: 200, width: 40, height: 40), layer: 0, alpha: 1),    // a tiny helper
            .init(pid: 4, bounds: CGRect(x: 1700, y: 100, width: 900, height: 700), layer: 0, alpha: 0),  // invisible
            .init(pid: 5, bounds: CGRect(x: 1500, y: 50, width: 1000, height: 800), layer: 0, alpha: 1),  // the one
            .init(pid: 6, bounds: CGRect(x: 1600, y: 80, width: 900, height: 700), layer: 0, alpha: 1),   // behind it
        ]
        XCTAssertEqual(ControlHandover.frontWindow(windows, on: pcB)?.pid, 5)
        // A window mostly on the Mac's screen does not count for B's
        let straddling = [ControlHandover.WindowInfo(pid: 7, bounds: CGRect(x: 600, y: 0, width: 1000, height: 500),
                                                     layer: 0, alpha: 1)]
        XCTAssertNil(ControlHandover.frontWindow(straddling, on: pcB))
        XCTAssertNil(ControlHandover.frontWindow([], on: pcB))
        XCTAssertEqual(ControlHandover.middle(of: pcB), CGPoint(x: 2208, y: 480))
        XCTAssertEqual(ControlHandover.middle(of: CGRect(x: -1281, y: 0, width: 1281, height: 721)), CGPoint(x: -641, y: 360))
    }
}
