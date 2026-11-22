// =============================================================================
// ConnectionPolicy.swift — Who may take the Mac's time, and what a PC gets
// =============================================================================
// DEVICES.md D4. Pure rules, unit-tested (ConnectionPolicyTests); StreamSender
// applies them to every connection.
//
// Until a receiver has proven who it is:
//   - at most maxPending such connections at once. When full, the oldest one
//     that has not even sent HELLO makes room (a real PC sends HELLO at once);
//     otherwise the newcomer is turned away;
//   - HELLO within helloWithin, the handshake within handshakeWithin, a new
//     pairing waiting for the user within userWithin;
//   - an address whose handshakes failed failuresBeforePause times within
//     failureWindow waits `pause`. A connection that sends nothing is not a
//     failure: it costs little and is evicted first.
// Once it has proven who it is (PAIR_CONFIRM verified, or a pairing approved):
//   - nobody shows the display → it shows it;
//   - the PC showing it, again (its device ID: a network drop) → it replaces
//     the old connection at once, as before D4;
//   - another PC that can wait (HELLO feature) → it waits, authenticated, and
//     is told where the display is: it takes it only when its user asks;
//   - another PC that cannot (0.1.0 to D3) → PAIR_REJECT "busy": it retries
//     quietly, as for any refusal it does not know.
// Nothing an unproven connection does touches the PC that shows the display.
//
// D8: when the PC that showed the display loses its connection (it did not
// say DISCONNECT: its PC slept, the network dropped, the Mac slept), the
// display is kept for it for keepForSeconds. Another PC that proves itself
// meanwhile waits as above ("kept for PC A"); PC A shows it again when it is
// back. So when both PCs come back at once, the one that showed it shows it,
// whichever is faster. Enter on the other PC still takes it at once.
// =============================================================================

import Foundation

struct ConnectionPolicy {
    static let maxPending = 8
    static let helloWithin: Double = 3
    static let handshakeWithin: Double = 10
    static let userWithin: Double = 120
    static let failuresBeforePause = 5
    static let failureWindow: Double = 60
    static let pause: Double = 30
    static let keepForSeconds: Double = 30

    /// A connection that has not proven who it is yet
    struct Pending: Equatable {
        let id: Int
        let address: String
        let openedAt: Double
        let sawHello: Bool
    }

    enum Admit: Equatable {
        case accept
        case acceptEvicting(Int)   // close that silent connection first
        case refuse(String)        // why, for the log
    }

    enum Deadline: Equatable {
        case fine
        case expired(String)
    }

    enum AfterProof: Equatable {
        case show            // nobody shows the display
        case replaceActive   // the PC showing it, again
        case standby         // another PC, which can wait
        case busy            // another PC, which cannot
    }

    private var failures: [String: [Double]] = [:]
    private var pausedUntil: [String: Double] = [:]

    mutating func admit(address: String, now: Double, pending: [Pending]) -> Admit {
        if let until = pausedUntil[address] {
            if now < until { return .refuse("\(address) failed too often: it waits \(Int(until - now) + 1) s") }
            pausedUntil[address] = nil
        }
        guard pending.count >= Self.maxPending else { return .accept }
        if let silent = pending.filter({ !$0.sawHello }).min(by: { $0.openedAt < $1.openedAt }) {
            return .acceptEvicting(silent.id)
        }
        return .refuse("\(Self.maxPending) handshakes are already in progress")
    }

    /// A handshake from this address failed (bad message, wrong key, too slow after HELLO)
    mutating func recordFailure(address: String, now: Double) {
        var recent = (failures[address] ?? []).filter { now - $0 < Self.failureWindow }
        recent.append(now)
        if recent.count >= Self.failuresBeforePause {
            pausedUntil[address] = now + Self.pause
            recent = []
        }
        failures[address] = recent
    }

    func isPaused(_ address: String, now: Double) -> Bool {
        (pausedUntil[address] ?? 0) > now
    }

    static func deadline(openedAt: Double, sawHello: Bool, waitingForUser: Bool, now: Double) -> Deadline {
        let age = now - openedAt
        if !sawHello && age > helloWithin { return .expired("no HELLO within \(Int(helloWithin)) s") }
        if waitingForUser {
            return age > userWithin ? .expired("the pairing was not finished within \(Int(userWithin)) s") : .fine
        }
        if age > handshakeWithin { return .expired("the handshake was not finished within \(Int(handshakeWithin)) s") }
        return .fine
    }

    /// keptFor: the PC the display is kept for after it lost its connection (D8)
    static func afterProof(newcomerDevice: String, newcomerCanWait: Bool, activeDevice: String?,
                           keptFor: String? = nil) -> AfterProof {
        if let activeDevice {
            if activeDevice == newcomerDevice { return .replaceActive }
            return newcomerCanWait ? .standby : .busy
        }
        guard let keptFor, keptFor != newcomerDevice else { return .show }
        return newcomerCanWait ? .standby : .busy
    }
}
