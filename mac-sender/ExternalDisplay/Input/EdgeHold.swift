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
//
// EdgeHold decides (pure, unit-tested); InputInjector runs it.
// =============================================================================

import Foundation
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

    private(set) var since: Double?            // when it came to the edge; nil: it is not there
    private(set) var point = CGPoint.zero      // on the edge's last row of points
    private var step = 0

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

    /// The pointer moved, no button held. True: it is at the edge (and wasn't before)
    mutating func moved(to point: CGPoint, bounds: CGRect, edge: DockEdge, now: Double) -> Bool {
        guard let there = Self.onEdge(point, of: bounds, edge: edge) else {
            since = nil
            return false
        }
        self.point = there
        guard since == nil else { return false }
        since = now
        step = 0
        return true
    }

    /// A click, a drag, another PC: not held any more
    mutating func end() { since = nil }

    enum Tick: Equatable {
        case wait
        case push(CGPoint, dx: Int64, dy: Int64)   // the pointer there, moved by this much from the last one
        case done                                  // it left, or has been held long enough
    }

    /// Sixty times a second while it is at the edge
    mutating func tick(now: Double, bounds: CGRect, edge: DockEdge) -> Tick {
        guard let since, now - since < Self.after + Self.lasting else { return .done }
        guard now - since >= Self.after else { return .wait }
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
