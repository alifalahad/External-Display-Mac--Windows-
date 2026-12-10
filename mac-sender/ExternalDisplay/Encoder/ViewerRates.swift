// =============================================================================
// ViewerRates.swift — One screen, several PCs that show it (SCREENS.md S4)
// =============================================================================
// The screen's own PC steers its bitrate as before (BitrateGovernor, from its
// RATE_FEEDBACK or QUALITY_REPORT). Each PC that watches the screen gets a
// delay controller of its own, fed by its RATE_FEEDBACK and started at the
// screen's bitrate (a watcher is as good as the owner until its reports say
// otherwise). The encoder gets WatchPolicy.bitrate: the slowest, never under
// half the owner's. A watcher under that half for WatchPolicy.tooSlowSeconds
// in a row is reported once (onTooSlow): the sender takes its own screen back
// to it. KeyframePacer: at most one keyframe per interval; one asked for
// within it is made at its end instead of being dropped.
// Thread-safe: reports come on the network queue, the rest on any thread.
// =============================================================================

import Foundation
import QuartzCore

final class ViewerRates {
    /// The encoder's bitrate changed (called on the thread of the change)
    var onBitrate: ((Int) -> Void)?
    /// This watcher's link is far slower than the screen's owner's (device ID; once)
    var onTooSlow: ((String) -> Void)?

    private let lock = NSLock()
    private var preset: QualityPreset
    private var ownerTarget: Int
    private var ownerShows = true
    private var watchers: [String: DelayRateController] = [:]
    private var belowSince: [String: Double] = [:]
    private var reported: Set<String> = []
    private var applied: Int

    init(preset: QualityPreset) {
        self.preset = preset
        ownerTarget = preset.startBitrateBps
        applied = preset.startBitrateBps
    }

    /// The bitrate the encoder has now
    var bitrate: Int { lock.lock(); defer { lock.unlock() }; return applied }
    /// What its own PC's link carries (its governor's choice)
    var ownerBitrate: Int { lock.lock(); defer { lock.unlock() }; return ownerTarget }
    /// The watchers counted now
    var watcherIds: [String] { lock.lock(); defer { lock.unlock() }; return watchers.keys.sorted() }
    /// What one watcher's link carries, as its controller says (nil: not a watcher)
    func target(of watcher: String) -> Int? {
        lock.lock(); defer { lock.unlock() }
        return watchers[watcher]?.targetBps
    }

    /// The owner's governor chose a bitrate
    func setOwnerTarget(_ bps: Int) {
        lock.lock()
        ownerTarget = bps
        let change = recompute()
        lock.unlock()
        if let change { onBitrate?(change) }
    }

    /// Who shows the screen now: its owner (or not), and the watchers' device IDs
    func setViewers(ownerShows shows: Bool, watchers ids: [String]) {
        lock.lock()
        ownerShows = shows
        let wanted = Set(ids)
        for id in watchers.keys where !wanted.contains(id) {
            watchers[id] = nil
            belowSince[id] = nil
            reported.remove(id)
        }
        for id in wanted where watchers[id] == nil {
            watchers[id] = DelayRateController(preset: preset, startBps: applied)
        }
        let change = recompute()
        lock.unlock()
        if let change { onBitrate?(change) }
    }

    func apply(_ preset: QualityPreset) {
        lock.lock()
        self.preset = preset
        for controller in watchers.values { _ = controller.apply(preset) }
        let change = recompute()
        lock.unlock()
        if let change { onBitrate?(change) }
    }

    /// RATE_FEEDBACK from a PC that watches the screen. encoderBps: what the
    /// encoder produced lately.
    func feedback(from watcher: String, _ f: RateFeedbackPayload, encoderBps: Int, now: Double = CACurrentMediaTime()) {
        lock.lock()
        guard let controller = watchers[watcher] else { lock.unlock(); return }
        _ = controller.onFeedback(f, encoderBps: encoderBps, now: now)
        let change = recompute()
        var tooSlow = false
        let owner = ownerShows ? ownerTarget : nil
        let all = watchers.values.map(\.targetBps)
        if WatchPolicy.belowFloor(controller.targetBps, owner: owner, watchers: all) {
            let since = belowSince[watcher] ?? now
            belowSince[watcher] = since
            if now - since >= WatchPolicy.tooSlowSeconds && !reported.contains(watcher) {
                reported.insert(watcher)
                tooSlow = true
            }
        } else {
            belowSince[watcher] = nil
        }
        lock.unlock()
        if let change { onBitrate?(change) }
        if tooSlow {
            Log.info(.quality, "A PC that watches this screen is too slow: \(controller.targetBps / 1000) kbps "
                     + "against \(((owner ?? all.max()) ?? 0) / 1000) kbps")
            onTooSlow?(watcher)
        }
    }

    /// Under the lock: the encoder's bitrate, when it changes
    private func recompute() -> Int? {
        let owner = ownerShows || watchers.isEmpty ? ownerTarget : nil
        guard let wanted = WatchPolicy.bitrate(owner: owner, watchers: watchers.values.map(\.targetBps)),
              wanted != applied else { return nil }
        applied = wanted
        return wanted
    }
}

/// At most one keyframe per interval (SCREENS.md S4: several PCs asking at
/// once get one). A request within the interval is served at its end: never dropped.
final class KeyframePacer {
    private let lock = NSLock()
    private var last = -Double.infinity
    private var waiting = false
    private var _interval = WatchPolicy.keyframeIntervalAlone

    var interval: Double {
        get { lock.lock(); defer { lock.unlock() }; return _interval }
        set { lock.lock(); _interval = newValue; lock.unlock() }
    }

    /// A keyframe is wanted at `now`: 0 = make it now; > 0 = in that many
    /// seconds (then call made()); nil = one is waiting already
    func request(now: Double) -> Double? {
        lock.lock()
        defer { lock.unlock() }
        if waiting { return nil }
        let wait = last + _interval - now
        if wait <= 0 {
            last = now
            return 0
        }
        waiting = true
        return wait
    }

    /// The waiting one was made
    func made(now: Double) {
        lock.lock()
        waiting = false
        last = now
        lock.unlock()
    }
}
