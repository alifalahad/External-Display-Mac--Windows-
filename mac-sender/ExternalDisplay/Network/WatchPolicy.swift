// =============================================================================
// WatchPolicy.swift — Watching another screen (SCREENS.md S4): the rules
// =============================================================================
// A PC that may ("May watch other screens" in Paired PCs, off by default)
// shows another PC's screen, or this Mac's own, instead of its own. Each
// screen keeps one capture and one encoder; every PC that shows it gets the
// same frames, each encrypted with that PC's own key.
//   - the list a PC gets: the screens of the other PCs that show their own and
//     can tell their users who watches (HELLO feature bit 7), and this Mac's
//     own screen (its window says who watches);
//   - the bitrate follows the slowest PC that shows a screen, but never goes
//     below half of what its owner's link carries (without the owner: the
//     fastest watcher's): one slow watcher cannot spoil the others' picture
//     (rule 2). A watcher below that for 5 s in a row is told it is too slow
//     and goes back to its own screen;
//   - keyframes: at most one per 300 ms while several PCs show a screen
//     (KeyframePacer), every 100 ms as before with one.
// Pure functions, tested (WatchTests).
// =============================================================================

import Foundation

enum WatchPolicy {
    /// The screen key of this Mac's own screen (the others: their PC's device ID)
    static let macScreenKey = "mac"
    /// Its number in SCREEN_LIST (the PCs' screens get 2, 3, … in this run)
    static let macScreenNumber: UInt32 = 1

    /// A watcher may lower the bitrate to this share of the owner's (rule 2)
    static let floorShare = 0.5
    /// Below that for this long in a row: too slow
    static let tooSlowSeconds = 5.0
    /// Keyframes at most this often: several PCs show the screen, or one
    static let keyframeIntervalShared = 0.3
    static let keyframeIntervalAlone = 0.1

    // ── Who may watch what ──────────────────────────────────────────────────

    /// A PC that shows a screen now, as the lists need it
    struct Shown: Equatable {
        let device: String          // the screen's key (S6: "device#2" for a PC's second monitor)
        var owner: String           // its PC's device ID
        let watchAware: Bool        // HELLO bit 7: its user is told who watches
        let showsMacScreen: Bool    // it shows this Mac's screen: that one is listed as the Mac's

        init(device: String, owner: String? = nil, watchAware: Bool, showsMacScreen: Bool) {
            self.device = device
            self.owner = owner ?? device
            self.watchAware = watchAware
            self.showsMacScreen = showsMacScreen
        }
    }

    /// The other PCs' screens `viewer` (a device ID) may choose (this Mac's own
    /// comes on top of these): not its own (S6: neither of them), not one whose
    /// user cannot be told, not a PC that shows this Mac's screen
    static func watchable(by viewer: String, shown: [Shown]) -> [String] {
        shown.filter { $0.owner != viewer && $0.watchAware && !$0.showsMacScreen }.map(\.device)
    }

    enum Answer: Equatable {
        case own                // its own screen (again)
        case watch(String)      // that screen (a device ID, or macScreenKey)
        case refused            // it may not watch other screens: the security record says so
        case unavailable        // no such screen, one PC at a time, or it shows no screen itself
    }

    /// WATCH_REQUEST. wanted: nil = its own screen; a screen key, or "" for a
    /// number this Mac never gave out. watchable: watchable(by:shown:).
    static func request(wanted: String?, viewer: String, mayWatch: Bool, multiScreen: Bool, showsScreen: Bool,
                        watchable: [String]) -> Answer {
        guard let wanted, wanted != viewer else { return .own }
        guard multiScreen, showsScreen else { return .unavailable }
        guard mayWatch else { return .refused }
        if wanted == macScreenKey || watchable.contains(wanted) { return .watch(wanted) }
        return .unavailable
    }

    // ── The slowest watcher, within limits ──────────────────────────────────

    /// The screen's bitrate from what each PC that shows it can carry. owner:
    /// its own PC's (nil: it does not show it now, or this Mac's screen).
    /// nil: nobody shows it (the owner's stays).
    static func bitrate(owner: Int?, watchers: [Int]) -> Int? {
        guard let reference = owner ?? watchers.max() else { return nil }
        let slowest = (watchers + [reference]).min() ?? reference
        return min(reference, max(slowest, Int(Double(reference) * floorShare)))
    }

    /// Far below the others: under the floor bitrate() keeps to
    static func belowFloor(_ watcher: Int, owner: Int?, watchers: [Int]) -> Bool {
        guard let reference = owner ?? watchers.max() else { return false }
        return Double(watcher) < Double(reference) * floorShare
    }

    static func keyframeInterval(viewers: Int) -> Double {
        viewers > 1 ? keyframeIntervalShared : keyframeIntervalAlone
    }
}
