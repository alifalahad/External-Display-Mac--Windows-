// =============================================================================
// EdgeHold.swift — A PC's pointer held at the Dock's edge of its screen
// =============================================================================
// macOS shows the Dock over a full-screen app, and brings it to another
// display, while the pointer keeps moving at the Dock's edge of that display
// (measured: tools/screens-bench.sh fullscreen). A hand on this Mac does that
// by pushing on. A PC's pointer stops at the edge of the PC's screen and
// Windows reports nothing more, so the Mac never saw it move there. While it
// rests at that edge, the Mac therefore glides it along the edge itself, a
// point at a time and back, for a moment: the Dock comes, as it does for a
// hand on the Mac. (Measured: a wiggle of a point either way shows the Dock
// over a full-screen app, but does not bring it from another display; a
// glide along the edge does both.)
// While it glides, the PC's own moves along that edge (its pushes, at up to
// 120 a second) only move the glide: warped back to the PC's point each time,
// the pointer jumped to and fro instead of gliding. A push after a glide
// starts another one, for a hand that keeps pushing.
// 1.1.2: macOS brings the Dock to no display that ScreenCaptureKit captures
// (measured: `screens-bench.sh dockfull`, every way of capturing it), and a
// PC's screen is captured while its PC shows it: the glide alone never brought
// the Dock there. macOS decides as the pointer reaches the edge (`dockpause`:
// the capture stopped before that, the Dock came 0.45 s later even with the
// capture running again 0.1 s after; stopped 0.3 s after, it did not come).
// So a pointer that comes to the edge waits two points inside it (offEdge)
// until it has rested there (`after`) and its screen's capture has stopped
// (DockPause; `.ready`, at most `gateWait`), and only then glides onto it. The
// capture runs again a quarter of a second later: the picture stands still for
// about a third of a second, and the PC sees the Dock come.
// While an app is full screen on the display the Dock is on, nothing brings it
// elsewhere: not the glide, not moves posted as a mouse's (IOHIDPostEvent),
// captured or not (`dockfull`, `dockhid`). The capture does not pause then.
//
// EdgeHold and DockPause decide (pure, unit-tested); InputInjector runs the
// glide, ScreenStream the pause.
// =============================================================================

import AppKit
import CoreGraphics

/// The edge the Dock is at (System Settings → Desktop & Dock)
enum DockEdge: String {
    case bottom, left, right

    /// Read again at most every 5 s (it is asked at every mouse move)
    static var current: DockEdge {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let now = CFAbsoluteTimeGetCurrent()
        if now - cachedAt > 5 {
            let value = CFPreferencesCopyAppValue("orientation" as CFString, "com.apple.dock" as CFString) as? String
            cached = value.flatMap(DockEdge.init(rawValue:)) ?? .bottom
            cachedAt = now
        }
        return cached
    }
    private static var cached = DockEdge.bottom
    private static var cachedAt = -Double.infinity
    private static let cacheLock = NSLock()
}

struct EdgeHold {
    /// Within this many points of the edge counts as at it
    static let reach: CGFloat = 3
    /// Only a pointer that stays this long is held there (one passing by is not)
    static let after = 0.08
    /// How long it glides, once
    static let lasting = 2.0
    /// How far it glides along the edge before it turns, in points
    static let glide = 30
    /// The longest it waits for its screen to be ready (its capture stopped)
    static let gateWait = 0.15

    private(set) var since: Double?            // when it came to the edge; nil: it is not there
    private(set) var point = CGPoint.zero      // on the edge's last row of points
    private(set) var gliding = false           // from its arrival until the glide is over
    private var step = 0
    private var readyAt: Double?               // `.ready` told; nil: not yet
    private var pushingSince: Double?          // its first push onto the edge

    /// Where `point` is at the Dock's edge of `bounds`: there, on its last
    /// row. nil: not at the edge.
    static func onEdge(_ point: CGPoint, of bounds: CGRect, edge: DockEdge) -> CGPoint? {
        guard bounds.width > 1, bounds.height > 1 else { return nil }
        switch edge {
        case .bottom: return point.y >= bounds.maxY - 1 - reach ? CGPoint(x: point.x, y: bounds.maxY - 1) : nil
        case .left:   return point.x <= bounds.minX + reach ? CGPoint(x: bounds.minX, y: point.y) : nil
        case .right:  return point.x >= bounds.maxX - 1 - reach ? CGPoint(x: bounds.maxX - 1, y: point.y) : nil
        }
    }

    /// Where a pointer that just came to the edge waits until it glides: two
    /// points inside it, so that macOS does not see it at the edge before its
    /// screen's capture has stopped
    static func offEdge(_ point: CGPoint, of bounds: CGRect, edge: DockEdge) -> CGPoint {
        switch edge {
        case .bottom: return CGPoint(x: point.x, y: min(point.y, bounds.maxY - 3))
        case .left:   return CGPoint(x: max(point.x, bounds.minX + 2), y: point.y)
        case .right:  return CGPoint(x: min(point.x, bounds.maxX - 3), y: point.y)
        }
    }

    /// What a move of the PC's pointer (no button held) is to the hold
    enum Move: Equatable {
        case away       // not at the edge: nothing held
        case arrived    // came to the edge (or pushed on there after a glide): it waits off the edge, then glides
        case resting    // at the edge while it glides: the glide carries the pointer, not this move
        case stays      // at the edge, its glide over: an ordinary move
    }

    /// The pointer moved, no button held; `pushed`: the PC's mouse pushed on
    /// beyond the edge (its screen stops it there)
    mutating func moved(to point: CGPoint, bounds: CGRect, edge: DockEdge, now: Double, pushed: Bool = false) -> Move {
        guard let there = Self.onEdge(point, of: bounds, edge: edge) else {
            since = nil
            gliding = false
            return .away
        }
        self.point = there
        if gliding { return .resting }
        guard since == nil || pushed else { return .stays }
        since = now
        step = 0
        readyAt = nil
        pushingSince = nil
        gliding = true
        return .arrived
    }

    /// A click, a drag, another PC: not held any more
    mutating func end() {
        since = nil
        gliding = false
    }

    enum Tick: Equatable {
        case wait
        case ready                                 // it rested: its screen gets ready (DockPause), then it glides
        case push(CGPoint, dx: Int64, dy: Int64)   // the pointer there, moved by this much from the last one
        case done                                  // it left, or has been held long enough
    }

    /// Sixty times a second while it is at the edge; `ready`: its screen is
    /// ready for the pointer at the edge (its capture stopped, or no need)
    mutating func tick(now: Double, bounds: CGRect, edge: DockEdge, ready: Bool = true) -> Tick {
        guard gliding, let since, now - since < Self.after + Self.gateWait + Self.lasting else {
            gliding = false
            return .done
        }
        guard now - since >= Self.after else { return .wait }
        guard let readyAt else {
            readyAt = now
            return .ready
        }
        if pushingSince == nil {
            guard ready || now - readyAt >= Self.gateWait else { return .wait }
            pushingSince = now
            // Onto the edge from where it waited, as the PC's move would have taken it there
            switch edge {
            case .bottom: return .push(point, dx: 0, dy: 2)
            case .left:   return .push(point, dx: -2, dy: 0)
            case .right:  return .push(point, dx: 2, dy: 0)
            }
        }
        if let pushingSince, now - pushingSince >= Self.lasting {
            gliding = false
            return .done
        }
        // 0, 1, … glide, glide − 1, … 1, 0, 1, …: along the edge and back
        let phase = step % (2 * Self.glide)
        step += 1
        let offset = CGFloat(phase < Self.glide ? phase : 2 * Self.glide - phase)
        let forward: Int64 = phase < Self.glide ? 1 : -1
        var p = point
        if edge == .bottom {
            // Towards the screen's middle, so that a pointer in a corner glides too
            let towards: CGFloat = p.x > bounds.midX ? -1 : 1
            p.x = min(max(p.x + towards * offset, bounds.minX), bounds.maxX - 1)
            return .push(p, dx: Int64(towards) * forward, dy: 0)
        }
        let towards: CGFloat = p.y > bounds.midY ? -1 : 1
        p.y = min(max(p.y + towards * offset, bounds.minY), bounds.maxY - 1)
        return .push(p, dx: 0, dy: Int64(towards) * forward)
    }
}

/// Where the Dock is now. Main thread (AppKit).
enum DockPlace {
    /// The display whose usable area leaves room for the Dock; nil: none does
    /// (it hides itself: System Settings → Desktop & Dock → "Automatically
    /// hide and show the Dock")
    static func display() -> CGDirectDisplayID? {
        for screen in NSScreen.screens {
            let f = screen.frame, v = screen.visibleFrame
            if max(v.minY - f.minY, v.minX - f.minX, f.maxX - v.maxX) > 20 {
                return (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
            }
        }
        return nil
    }

    /// "Displays have separate Spaces" off (Desktop & Dock): the Dock stays on
    /// the main display whatever the pointer does
    static var spansDisplays: Bool {
        CFPreferencesCopyAppValue("spans-displays" as CFString, "com.apple.spaces" as CFString) as? Bool ?? false
    }

    /// An app is full screen on `display` now (its current Space is a
    /// full-screen one): macOS then keeps the Dock there. False when not known.
    /// WindowServer's list of Spaces (read only; no public API says it).
    static func showsFullScreen(_ display: CGDirectDisplayID) -> Bool {
        guard let spaces, let uuid = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue(),
              let wanted = CFUUIDCreateString(nil, uuid) as String?,
              let list = spaces.copy(spaces.connection())?.takeRetainedValue() as? [[String: Any]] else { return false }
        for entry in list {
            let id = entry["Display Identifier"] as? String ?? ""
            // One entry named "Main" when the displays share their Spaces
            guard id == wanted || id == "Main" || list.count == 1 else { continue }
            return ((entry["Current Space"] as? [String: Any])?["type"] as? Int) == 4
        }
        return false
    }

    private typealias CopySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias Connection = @convention(c) () -> Int32
    private static let spaces: (connection: Connection, copy: CopySpaces)? = {
        guard let sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let connection = dlsym(sky, "SLSMainConnectionID"),
              let copy = dlsym(sky, "SLSCopyManagedDisplaySpaces") else { return nil }
        return (unsafeBitCast(connection, to: Connection.self), unsafeBitCast(copy, to: CopySpaces.self))
    }()
}

/// A PC's screen's capture, paused as its pointer comes to the Dock's edge
/// while the Dock is on another display: macOS brings the Dock to no display
/// that is being captured, and decides as the pointer reaches the edge. So the
/// capture stops first, the pointer then glides onto the edge, and the capture
/// runs again `resumeAfter` later (or as soon as the Dock is there): the PC
/// sees the Dock come. Not while an app is full screen on the Dock's display
/// (nothing brings it then), and when the Dock did not come after all, not
/// again for a while, so that the picture does not stand still for nothing at
/// every push.
struct DockPause {
    /// After the pointer reached the edge, the capture runs again: macOS has
    /// decided by then (`screens-bench.sh dockpause`: captured again 0.1 s
    /// after, the Dock still came 0.45 s after; captured until 0.3 s after, it
    /// did not come)
    static let resumeAfter = 0.25
    /// The Dock comes about 0.45 s after the pointer reached the edge: not by
    /// this, it is not coming
    static let comesWithin = 1.5
    /// After a pause that did not bring it
    static let notAgainFor = 60.0

    private(set) var since: Double?        // the capture paused since; nil: capturing
    private(set) var edgeAt: Double?       // the pointer went onto the edge (the capture had stopped)
    private var watchingSince: Double?     // captured again, the Dock not there yet
    private var failedAt: Double?

    /// The PC's pointer rested at the Dock's edge of `display`; the Dock is on
    /// `dockOn` (nil: not known, it hides itself); `heldByFullScreen`: an app
    /// is full screen on that display. True: pause the capture now.
    mutating func glideStarted(on display: CGDirectDisplayID, dockOn: CGDirectDisplayID?, spansDisplays: Bool,
                               heldByFullScreen: Bool = false, now: Double) -> Bool {
        guard since == nil, watchingSince == nil, !spansDisplays, !heldByFullScreen,
              let dockOn, dockOn != display else { return false }
        if let failedAt, now - failedAt < Self.notAgainFor { return false }
        since = now
        edgeAt = nil
        return true
    }

    /// The capture stopped: the pointer goes onto the edge now
    mutating func pointerOnEdge(now: Double) {
        if since != nil, edgeAt == nil { edgeAt = now }
    }

    /// While paused, every few hundredths of a second. `.capture`: capture again now.
    mutating func tick(on display: CGDirectDisplayID, dockOn: CGDirectDisplayID?, now: Double) -> Bool {
        guard let since else { return true }
        if dockOn == display {
            self.since = nil
            edgeAt = nil
            failedAt = nil
            return true
        }
        if let edgeAt {
            guard now - edgeAt >= Self.resumeAfter else { return false }
            watchingSince = edgeAt   // macOS has decided: the Dock comes, or not
            self.since = nil
            self.edgeAt = nil
            return true
        }
        guard now - since >= Self.comesWithin else { return false }   // the capture never stopped
        self.since = nil
        failedAt = now
        return true
    }

    enum Watch: Equatable {
        case idle      // nothing to watch
        case waiting   // it may still come
        case came
        case failed    // it did not come: no pause for a while
    }

    /// Captured again before the Dock came: whether it came after all
    mutating func watch(on display: CGDirectDisplayID, dockOn: CGDirectDisplayID?, now: Double) -> Watch {
        guard let watchingSince else { return .idle }
        if dockOn == display {
            self.watchingSince = nil
            failedAt = nil
            return .came
        }
        guard now - watchingSince >= Self.comesWithin else { return .waiting }
        self.watchingSince = nil
        failedAt = now
        return .failed
    }

    /// The glide is over (the pointer left the edge, a click, its time): true
    /// when it was paused, to capture again now (not a failure: it left)
    mutating func glideEnded() -> Bool {
        guard since != nil else { return false }
        since = nil
        edgeAt = nil
        return true
    }

    /// The capture runs again for another reason (made again, stopped)
    mutating func end() {
        since = nil
        edgeAt = nil
        watchingSince = nil
    }
}
