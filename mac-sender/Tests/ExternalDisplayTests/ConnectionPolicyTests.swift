// DEVICES.md D4: who may take the Mac's time, and what a PC gets once it has
// proven who it is. The DISPLAY_STATE bytes are checked on Windows too
// (tests/NetworkTests.cpp, the same constant).

import XCTest
@testable import ExternalDisplay

final class ConnectionPolicyTests: XCTestCase {

    private typealias Pending = ConnectionPolicy.Pending

    private func silent(_ id: Int, at time: Double, from address: String = "10.0.0.9") -> Pending {
        Pending(id: id, address: address, openedAt: time, sawHello: false)
    }

    private func helloSent(_ id: Int, at time: Double, from address: String = "10.0.0.9") -> Pending {
        Pending(id: id, address: address, openedAt: time, sawHello: true)
    }

    // ── Admission ───────────────────────────────────────────────────────────

    func testAcceptsWhileFewHandshakesAreOpen() {
        var policy = ConnectionPolicy()
        XCTAssertEqual(policy.admit(address: "10.0.0.2", now: 0, pending: []), .accept)
        let seven = (1...7).map { silent($0, at: Double($0)) }
        XCTAssertEqual(policy.admit(address: "10.0.0.2", now: 8, pending: seven), .accept)
    }

    func testWhenFullTheOldestSilentConnectionMakesRoom() {
        var policy = ConnectionPolicy()
        // 8 open: 3 sent HELLO (one of them the oldest), 5 silent
        var pending = [helloSent(1, at: 0), silent(2, at: 1), helloSent(3, at: 2), silent(4, at: 3),
                       silent(5, at: 4), helloSent(6, at: 5), silent(7, at: 6), silent(8, at: 7)]
        XCTAssertEqual(policy.admit(address: "10.0.0.2", now: 8, pending: pending), .acceptEvicting(2))
        // Every handshake under way: the newcomer waits its turn
        pending = (1...8).map { helloSent($0, at: Double($0)) }
        guard case .refuse = policy.admit(address: "10.0.0.2", now: 9, pending: pending) else {
            return XCTFail("8 handshakes in progress: refused")
        }
    }

    /// 100 connections that never send a byte, then a real PC: it gets in, and
    /// at no time are more than 8 of them open (DEVICES.md D4, "Done when")
    func testHundredHalfOpenConnectionsDoNotLockOutARealPC() {
        var policy = ConnectionPolicy()
        var open: [Pending] = []
        for id in 1...100 {
            let now = Double(id) * 0.01
            switch policy.admit(address: "10.0.0.66", now: now, pending: open) {
            case .accept: break
            case .acceptEvicting(let old): open.removeAll { $0.id == old }
            case .refuse(let why): return XCTFail("silent connection \(id) refused: \(why)")
            }
            open.append(silent(id, at: now))
            XCTAssertLessThanOrEqual(open.count, ConnectionPolicy.maxPending)
        }
        XCTAssertFalse(policy.isPaused("10.0.0.66", now: 1.5), "sending nothing is not a failure")
        // The real PC: admitted (a silent one makes room), then its HELLO protects it
        let admitted = policy.admit(address: "10.0.0.2", now: 1.1, pending: open)
        guard case .acceptEvicting(let old) = admitted else { return XCTFail("real PC: \(admitted)") }
        open.removeAll { $0.id == old }
        open.append(helloSent(1000, at: 1.1, from: "10.0.0.2"))
        // More silent ones arrive: each makes room by closing another silent one, never the PC
        for id in 101...120 {
            let now = 1.1 + Double(id - 100) * 0.01
            guard case .acceptEvicting(let old) = policy.admit(address: "10.0.0.66", now: now, pending: open) else {
                return XCTFail("silent connection \(id)")
            }
            XCTAssertNotEqual(old, 1000)
            open.removeAll { $0.id == old }
            open.append(silent(id, at: now))
        }
        XCTAssertTrue(open.contains { $0.id == 1000 })
    }

    // ── A pause after repeated failures ─────────────────────────────────────

    func testFiveFailuresWithinAMinutePauseThatAddressForThirtySeconds() {
        var policy = ConnectionPolicy()
        for i in 0..<4 { policy.recordFailure(address: "10.0.0.66", now: Double(i)) }
        XCTAssertEqual(policy.admit(address: "10.0.0.66", now: 4, pending: []), .accept)
        policy.recordFailure(address: "10.0.0.66", now: 4.5)
        XCTAssertTrue(policy.isPaused("10.0.0.66", now: 5))
        guard case .refuse = policy.admit(address: "10.0.0.66", now: 5, pending: []) else {
            return XCTFail("paused address admitted")
        }
        // Other addresses are not affected
        XCTAssertEqual(policy.admit(address: "10.0.0.2", now: 5, pending: []), .accept)
        // 30 s later it may try again, with a clean slate
        XCTAssertFalse(policy.isPaused("10.0.0.66", now: 4.5 + ConnectionPolicy.pause + 0.1))
        XCTAssertEqual(policy.admit(address: "10.0.0.66", now: 35, pending: []), .accept)
        policy.recordFailure(address: "10.0.0.66", now: 36)
        XCTAssertFalse(policy.isPaused("10.0.0.66", now: 36.5))
    }

    func testFailuresOlderThanAMinuteAreForgotten() {
        var policy = ConnectionPolicy()
        for i in 0..<4 { policy.recordFailure(address: "10.0.0.66", now: Double(i)) }
        policy.recordFailure(address: "10.0.0.66", now: 70)   // the first four are over a minute old
        XCTAssertFalse(policy.isPaused("10.0.0.66", now: 70.5))
        XCTAssertEqual(policy.admit(address: "10.0.0.66", now: 71, pending: []), .accept)
    }

    // ── Deadlines ───────────────────────────────────────────────────────────

    func testDeadlines() {
        typealias P = ConnectionPolicy
        XCTAssertEqual(P.deadline(openedAt: 0, sawHello: false, waitingForUser: false, now: 2.9), .fine)
        XCTAssertNotEqual(P.deadline(openedAt: 0, sawHello: false, waitingForUser: false, now: 3.1), .fine)
        // After HELLO: the whole handshake within 10 s
        XCTAssertEqual(P.deadline(openedAt: 0, sawHello: true, waitingForUser: false, now: 9.9), .fine)
        XCTAssertNotEqual(P.deadline(openedAt: 0, sawHello: true, waitingForUser: false, now: 10.1), .fine)
        // A new pairing whose code is on the Mac's screen: people take their time
        XCTAssertEqual(P.deadline(openedAt: 0, sawHello: true, waitingForUser: true, now: 119), .fine)
        XCTAssertNotEqual(P.deadline(openedAt: 0, sawHello: true, waitingForUser: true, now: 121), .fine)
    }

    // ── Once a PC has proven who it is ──────────────────────────────────────

    func testAfterProof() {
        typealias P = ConnectionPolicy
        XCTAssertEqual(P.afterProof(newcomerDevice: "a", newcomerCanWait: false, activeDevice: nil), .show)
        XCTAssertEqual(P.afterProof(newcomerDevice: "a", newcomerCanWait: true, activeDevice: nil), .show)
        // The same PC again (a network drop): at once, as before D4
        XCTAssertEqual(P.afterProof(newcomerDevice: "a", newcomerCanWait: true, activeDevice: "a"), .replaceActive)
        XCTAssertEqual(P.afterProof(newcomerDevice: "a", newcomerCanWait: false, activeDevice: "a"), .replaceActive)
        // Another PC never pushes the current one out
        XCTAssertEqual(P.afterProof(newcomerDevice: "b", newcomerCanWait: true, activeDevice: "a"), .standby)
        XCTAssertEqual(P.afterProof(newcomerDevice: "b", newcomerCanWait: false, activeDevice: "a"), .busy)
    }

    // ── On the wire ─────────────────────────────────────────────────────────

    func testDisplayStateBytesSharedWithWindows() {
        let moved = DisplayStatePayload(state: .movedTo, otherName: "Office PC")
        var expected = Data([2, 0, 0, 0])
        expected.append(Data("Office PC".utf8))
        expected.append(Data(count: 64 - 9))
        XCTAssertEqual(moved.serialize(), expected)
        XCTAssertEqual(moved.serialize().count, DisplayStatePayload.size)
        XCTAssertEqual(DisplayStatePayload.deserialize(from: moved.serialize()), moved)

        let free = DisplayStatePayload(state: .free)
        XCTAssertEqual(free.serialize().prefix(4), Data([3, 0, 0, 0]))
        XCTAssertEqual(DisplayStatePayload.deserialize(from: free.serialize()), free)

        // A long name keeps whole characters within 63 bytes
        let long = DisplayStatePayload(state: .inUse, otherName: String(repeating: "é", count: 40))
        let parsed = DisplayStatePayload.deserialize(from: long.serialize())
        XCTAssertEqual(parsed?.otherName, String(repeating: "é", count: 31))

        // Nonsense is refused
        XCTAssertNil(DisplayStatePayload.deserialize(from: Data([1, 0, 0])))
        XCTAssertNil(DisplayStatePayload.deserialize(from: Data([9]) + Data(count: 67)))
    }

    func testNewMessageTypesAndFeature() {
        XCTAssertEqual(MessageType.displayState.rawValue, 0x93)
        XCTAssertEqual(MessageType.takeDisplay.rawValue, 0x94)
        XCTAssertEqual(PairRejectReason.busy.rawValue, 5)
        XCTAssertEqual(HandshakeExtension.featureDisplayHandoff, 2)
        // A D4 receiver's HELLO extension: both features
        let hello = HandshakeExtension.encode(HandshakeExtension.Hello(
            appVersion: "0.2.0", features: HandshakeExtension.featureMacIdentity | HandshakeExtension.featureDisplayHandoff))
        XCTAssertEqual(HandshakeExtension.parseHello(hello)?.features, 3)
    }
}
