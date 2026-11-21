// =============================================================================
// PairingWindow.swift — When an unknown PC may pair, and in which order
// =============================================================================
// DEVICES.md D5. Pure rules, unit-tested (PairingWindowTests); StreamSender
// applies them at HELLO, before any code exists.
//
// PairingWindow: pairing is closed unless the user opened it ("Pair a new
// PC…", for `duration`) or no PC is paired yet (the first start: open until a
// PC is paired). It closes when a PC is paired, after `maxFailures` failed
// attempts, when its time is up, or when the user closes it. A pairing that
// started inside the window may finish after its time is up.
//
// PairingQueue: one pairing at a time. Unknown PCs that arrive while another
// one pairs are told "busy" and come back; the queue remembers who came first,
// so they get their turn in order. A PC that does not come back within
// `patience` loses its place (it went away).
// =============================================================================

import Foundation

struct PairingWindow: Equatable {
    static let duration: Double = 120
    static let maxFailures = 5

    enum Closed: Equatable {
        case never          // not opened yet
        case byUser
        case timeUp
        case failures       // maxFailures failed attempts
        case paired(String) // the name of the PC that paired
    }

    private(set) var isOpenFlag = false
    private(set) var until: Double?          // nil while open: until a PC is paired
    private(set) var failures = 0
    private(set) var lastClosed: Closed = .never

    /// "Pair a new PC…": open for `seconds` (again from now if already open)
    mutating func open(now: Double, for seconds: Double = PairingWindow.duration) {
        isOpenFlag = true
        until = now + seconds
        failures = 0
    }

    /// The first start, no PC paired yet: open until one is
    mutating func openUntilPaired() {
        isOpenFlag = true
        until = nil
        failures = 0
    }

    func isOpen(now: Double) -> Bool {
        guard isOpenFlag else { return false }
        if let until { return now < until }
        return true
    }

    /// Seconds left; nil when closed or open until a PC is paired
    func secondsLeft(now: Double) -> Double? {
        guard isOpen(now: now), let until else { return nil }
        return max(0, until - now)
    }

    /// Closes it when its time is up. True when this call closed it.
    mutating func expire(now: Double) -> Bool {
        guard isOpenFlag, let until, now >= until else { return false }
        isOpenFlag = false
        lastClosed = .timeUp
        return true
    }

    /// A pairing attempt ended without a pairing (wrong code, cancelled, timed
    /// out, "Not my PC"). True when this closed the window.
    mutating func attemptFailed() -> Bool {
        failures += 1
        guard isOpenFlag, failures >= Self.maxFailures else { return false }
        isOpenFlag = false
        lastClosed = .failures
        return true
    }

    /// A PC was paired: the window has done its job
    mutating func paired(name: String) {
        isOpenFlag = false
        lastClosed = .paired(name)
    }

    mutating func close() {
        guard isOpenFlag else { return }
        isOpenFlag = false
        lastClosed = .byUser
    }
}

struct PairingQueue: Equatable {
    static let maxWaiting = 4
    static let patience: Double = 12   // longer than any receiver's pause between attempts (8 s)

    struct Ticket: Equatable {
        let deviceId: String
        let address: String
        var lastSeen: Double
    }

    enum Turn: Equatable {
        case proceed              // this PC pairs now
        case wait(position: Int)  // told "busy"; 1 = next
        case full                 // told "busy", without a place in the queue
    }

    private(set) var waiting: [Ticket] = []

    /// An unknown PC's HELLO while pairing is open. slotFree: nobody pairs now.
    mutating func arrive(deviceId: String, address: String, now: Double, slotFree: Bool) -> Turn {
        waiting.removeAll { now - $0.lastSeen > Self.patience }
        if let index = waiting.firstIndex(where: { $0.deviceId == deviceId && $0.address == address }) {
            waiting[index].lastSeen = now
            if slotFree && index == 0 {
                waiting.removeFirst()
                return .proceed
            }
            return .wait(position: index + 1)
        }
        if slotFree && waiting.isEmpty { return .proceed }
        guard waiting.count < Self.maxWaiting else { return .full }
        waiting.append(Ticket(deviceId: deviceId, address: address, lastSeen: now))
        return .wait(position: waiting.count)
    }

    /// Pairing closed: whoever waits is told so when it comes back
    mutating func clear() {
        waiting.removeAll()
    }
}
