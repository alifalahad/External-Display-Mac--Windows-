// DEVICES.md D5: pairing only when the user asks for it, one PC at a time,
// in order of arrival.

import XCTest
@testable import ExternalDisplay

final class PairingWindowTests: XCTestCase {

    // ── The window ──────────────────────────────────────────────────────────

    func testClosedUntilOpened() {
        let window = PairingWindow()
        XCTAssertFalse(window.isOpen(now: 0))
        XCTAssertEqual(window.lastClosed, .never)
        XCTAssertNil(window.secondsLeft(now: 0))
    }

    func testPairANewPCOpensForTwoMinutes() {
        var window = PairingWindow()
        window.open(now: 100)
        XCTAssertTrue(window.isOpen(now: 100))
        XCTAssertEqual(window.secondsLeft(now: 130), 90)
        XCTAssertTrue(window.isOpen(now: 219.9))
        XCTAssertFalse(window.isOpen(now: 220))
        XCTAssertFalse(window.expire(now: 219), "not yet")
        XCTAssertTrue(window.expire(now: 220))
        XCTAssertEqual(window.lastClosed, .timeUp)
        XCTAssertFalse(window.expire(now: 221), "closed once")
    }

    func testOpeningAgainStartsAfresh() {
        var window = PairingWindow()
        window.open(now: 0)
        _ = window.attemptFailed()
        _ = window.attemptFailed()
        window.open(now: 100)                       // clicked again
        XCTAssertEqual(window.failures, 0)
        XCTAssertEqual(window.secondsLeft(now: 100), PairingWindow.duration)
    }

    func testFirstStartIsOpenUntilAPCIsPaired() {
        var window = PairingWindow()
        window.openUntilPaired()
        XCTAssertTrue(window.isOpen(now: 1_000_000), "no time limit before the first pairing")
        XCTAssertNil(window.secondsLeft(now: 0))
        XCTAssertFalse(window.expire(now: 1_000_000))
        window.paired(name: "Office PC")
        XCTAssertFalse(window.isOpen(now: 1_000_001))
        XCTAssertEqual(window.lastClosed, .paired("Office PC"))
    }

    func testOnePairedPCClosesIt() {
        var window = PairingWindow()
        window.open(now: 0)
        window.paired(name: "B")
        XCTAssertFalse(window.isOpen(now: 1))
        XCTAssertEqual(window.lastClosed, .paired("B"))
    }

    func testFiveFailedAttemptsCloseIt() {
        var window = PairingWindow()
        window.open(now: 0)
        for _ in 1..<PairingWindow.maxFailures { XCTAssertFalse(window.attemptFailed()) }
        XCTAssertTrue(window.isOpen(now: 1))
        XCTAssertTrue(window.attemptFailed())       // the fifth
        XCTAssertFalse(window.isOpen(now: 1))
        XCTAssertEqual(window.lastClosed, .failures)
        // Also when it was open until a PC is paired (the first start)
        var first = PairingWindow()
        first.openUntilPaired()
        for _ in 0..<PairingWindow.maxFailures { _ = first.attemptFailed() }
        XCTAssertFalse(first.isOpen(now: 0))
    }

    func testClosedByTheUser() {
        var window = PairingWindow()
        window.close()
        XCTAssertEqual(window.lastClosed, .never, "closing a closed window changes nothing")
        window.open(now: 0)
        window.close()
        XCTAssertFalse(window.isOpen(now: 1))
        XCTAssertEqual(window.lastClosed, .byUser)
    }

    // ── The queue ───────────────────────────────────────────────────────────

    func testFirstComerPairsAtOnce() {
        var queue = PairingQueue()
        XCTAssertEqual(queue.arrive(deviceId: "x", address: "10.0.0.5", now: 0, slotFree: true), .proceed)
        XCTAssertTrue(queue.waiting.isEmpty)
    }

    /// Two unknown PCs at once: the second waits, then gets its turn
    func testTwoAtOnceInOrder() {
        var queue = PairingQueue()
        XCTAssertEqual(queue.arrive(deviceId: "x", address: "10.0.0.5", now: 0, slotFree: true), .proceed)
        XCTAssertEqual(queue.arrive(deviceId: "y", address: "10.0.0.6", now: 0.3, slotFree: false), .wait(position: 1))
        XCTAssertEqual(queue.arrive(deviceId: "y", address: "10.0.0.6", now: 2.3, slotFree: false), .wait(position: 1))
        // X is done: Y comes back and pairs
        XCTAssertEqual(queue.arrive(deviceId: "y", address: "10.0.0.6", now: 4.3, slotFree: true), .proceed)
        XCTAssertTrue(queue.waiting.isEmpty)
    }

    func testLaterArrivalsWaitTheirTurnEvenWhenTheyComeBackFirst() {
        var queue = PairingQueue()
        _ = queue.arrive(deviceId: "x", address: "10.0.0.5", now: 0, slotFree: true)           // pairs
        XCTAssertEqual(queue.arrive(deviceId: "y", address: "10.0.0.6", now: 1, slotFree: false), .wait(position: 1))
        XCTAssertEqual(queue.arrive(deviceId: "z", address: "10.0.0.7", now: 2, slotFree: false), .wait(position: 2))
        // The slot is free; Z happens to come back before Y: it still waits
        XCTAssertEqual(queue.arrive(deviceId: "z", address: "10.0.0.7", now: 5, slotFree: true), .wait(position: 2))
        XCTAssertEqual(queue.arrive(deviceId: "y", address: "10.0.0.6", now: 6, slotFree: true), .proceed)
        XCTAssertEqual(queue.arrive(deviceId: "z", address: "10.0.0.7", now: 7, slotFree: false), .wait(position: 1))
        XCTAssertEqual(queue.arrive(deviceId: "z", address: "10.0.0.7", now: 30, slotFree: true), .proceed,
                       "alone in the queue again: its place was lost, but nobody else waits")
    }

    func testAPCThatDoesNotComeBackLosesItsPlace() {
        var queue = PairingQueue()
        _ = queue.arrive(deviceId: "x", address: "10.0.0.5", now: 0, slotFree: true)
        XCTAssertEqual(queue.arrive(deviceId: "y", address: "10.0.0.6", now: 1, slotFree: false), .wait(position: 1))
        XCTAssertEqual(queue.arrive(deviceId: "z", address: "10.0.0.7", now: 2, slotFree: false), .wait(position: 2))
        // Y went away; after `patience` Z is first
        let later = 2 + PairingQueue.patience + 0.5
        XCTAssertEqual(queue.arrive(deviceId: "z", address: "10.0.0.7", now: later, slotFree: true), .proceed)
    }

    func testAnotherAddressWithTheSameDeviceIdIsSomeoneElse() {
        var queue = PairingQueue()
        _ = queue.arrive(deviceId: "x", address: "10.0.0.5", now: 0, slotFree: true)
        XCTAssertEqual(queue.arrive(deviceId: "y", address: "10.0.0.6", now: 1, slotFree: false), .wait(position: 1))
        // Y's device ID from elsewhere does not take Y's turn
        XCTAssertEqual(queue.arrive(deviceId: "y", address: "10.0.0.66", now: 2, slotFree: true), .wait(position: 2))
    }

    func testTheQueueIsShort() {
        var queue = PairingQueue()
        _ = queue.arrive(deviceId: "pairing", address: "10.0.0.1", now: 0, slotFree: true)
        for i in 1...PairingQueue.maxWaiting {
            XCTAssertEqual(queue.arrive(deviceId: "d\(i)", address: "10.0.0.\(i + 1)", now: 1, slotFree: false),
                           .wait(position: i))
        }
        XCTAssertEqual(queue.arrive(deviceId: "late", address: "10.0.0.99", now: 1, slotFree: false), .full)
        queue.clear()
        XCTAssertEqual(queue.arrive(deviceId: "late", address: "10.0.0.99", now: 2, slotFree: true), .proceed)
    }
}
