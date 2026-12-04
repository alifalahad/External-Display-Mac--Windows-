// =============================================================================
// ControlPolicy.swift — Who has this Mac's mouse and keyboard (SCREENS.md S3)
// =============================================================================
// One PC at a time controls the Mac: its mouse, keyboard and clipboard reach
// it (the licence allows one controlling device, and the Mac has one pointer).
// The other PCs that show a screen watch. Pure decisions, unit-tested;
// StreamSender applies them on its network queue.
//
//   - Who: the PC that has control keeps it while it shows a screen, and
//     while its screen is kept after it lost its connection (D8: "away").
//     Otherwise the first PC that shows a screen and may control gets it.
//   - F9 on a PC that watches asks for control. Its setting on the Mac
//     decides: at once, the Mac's user is asked first, or never (view only).
//   - Control is free when nobody has it, when the PC that has it lost its
//     connection, or after `freeAfter` seconds without its input. F9 then
//     takes it without asking.
// =============================================================================

import Foundation

enum ControlPolicy {

    /// After this long without input from the PC that has control, F9 on
    /// another PC takes it without asking (a setting on the Mac)
    static let freeAfterSeconds: Double = 120

    /// A question to the Mac's user that nobody answers is "Not now" after this long
    static let askWithinSeconds: Double = 60

    /// What F9 on a PC does
    enum Answer: Equatable {
        case already        // it has control
        case noScreen       // it shows no screen: nothing to control from
        case notAllowed     // view only (D6), or not allowed yet
        case takeNow        // control moves to it at once
        case ask            // the Mac's user decides
    }

    /// Free: nobody has control, its PC lost its connection, or it has not
    /// used it for `freeAfter` seconds (0 or less: never by time)
    static func isFree(controller: String?, controllerConnected: Bool, idleSeconds: Double, freeAfter: Double) -> Bool {
        guard controller != nil, controllerConnected else { return true }
        return freeAfter > 0 && idleSeconds >= freeAfter
    }

    /// F9 on `requester`. mayControl: allowed, not view only. asksFirst: its
    /// setting "Ask me first". controller: the device that has control (nil:
    /// nobody); controllerConnected: false while its screen is kept for it.
    static func request(requester: String, mayControl: Bool, asksFirst: Bool, showsScreen: Bool,
                        controller: String?, controllerConnected: Bool,
                        idleSeconds: Double, freeAfter: Double) -> Answer {
        guard showsScreen else { return .noScreen }
        if controller == requester { return .already }
        guard mayControl else { return .notAllowed }
        if !asksFirst { return .takeNow }
        return isFree(controller: controller, controllerConnected: controllerConnected,
                      idleSeconds: idleSeconds, freeAfter: freeAfter) ? .takeNow : .ask
    }

    /// One PC that shows a screen, in the order they got one
    struct Shown: Equatable {
        let device: String
        let mayControl: Bool
    }

    /// Who has control after the screens changed: the one that has it while it
    /// shows a screen and may control, or while its screen is kept for it (D8);
    /// else the first PC that shows a screen and may control; else nobody
    static func next(current: String?, showing: [Shown], kept: [String]) -> String? {
        if let current {
            if let shown = showing.first(where: { $0.device == current }) {
                if shown.mayControl { return current }
            } else if kept.contains(current) {
                return current   // away: its PC lost its connection, it comes back to it
            }
        }
        return showing.first(where: \.mayControl)?.device
    }
}
