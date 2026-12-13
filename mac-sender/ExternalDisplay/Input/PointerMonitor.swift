// =============================================================================
// PointerMonitor.swift — The Mac's pointer, for receivers that draw it
// =============================================================================
// docs/SMOOTHNESS.md, step 1. When the receiver announces localCursor
// (RECEIVER_CAPS), capture leaves the pointer out of the video and this
// monitor sends it separately:
//   CURSOR_SHAPE     when the pointer image changes (NSCursor.currentSystem)
//   CURSOR_POSITION  when the pointer moves on the Mac (trackpad, Mac mouse),
//                    polled 120 times per second
// Moves that InputInjector made for the PC's own mouse are not echoed back:
// the receiver already shows those under Windows' own pointer.
// The pointer's size: Accessibility's pointer size (PointerScale) and, while
// it is shaken, the growth macOS gives it to be found (ShakeGrowth:
// WindowServer does not say so, so it is seen here). It goes into
// CURSOR_SHAPE's scale, so every receiver draws the pointer as large as the
// Mac does (before, always at the standard size). macOS grows it only for the
// Mac's own mouse or trackpad (measured: `screens-bench.sh dockfull`, the
// app's moves for a PC's mouse never do); the PC's pointer grows for either,
// as a Mac's user expects of a shaken pointer.
// =============================================================================

import AppKit
import CoreGraphics
import QuartzCore

/// Where InputInjector last put the pointer (global points). Written on the
/// network queue, read on the monitor's queue. Keeps two points: a poll
/// between recording a warp and the warp itself still sees the previous one.
final class PointerEcho {
    private let lock = NSLock()
    private var points: [CGPoint] = []

    /// Call before warping
    func record(_ p: CGPoint) {
        lock.lock()
        points = [points.last, p].compactMap { $0 }
        lock.unlock()
    }

    var recent: [CGPoint] {
        lock.lock()
        defer { lock.unlock() }
        return points
    }
}

/// Which pointer positions to report (no AppKit; tested)
struct PointerTracker {
    /// A warp lands on the pixel grid: closer than this is the injected point
    static let echoTolerance: CGFloat = 1.0

    private var lastLocation: CGPoint?
    private var lastSent: CursorPositionPayload?

    /// Whether the last update saw the pointer move
    private(set) var moved = false

    /// Report everything again (new connection)
    mutating func reset() {
        lastLocation = nil
        lastSent = nil
    }

    /// location: global points, y down (CGEvent). bounds: the streamed
    /// display. injected: InputInjector's recent warps. Returns what to send.
    mutating func update(location: CGPoint, bounds: CGRect, injected: [CGPoint]) -> CursorPositionPayload? {
        let first = lastLocation == nil
        moved = first || hypot(location.x - lastLocation!.x, location.y - lastLocation!.y) > 0.01
        lastLocation = location
        guard moved else { return nil }

        if !first, injected.contains(where: {
            hypot(location.x - $0.x, location.y - $0.y) <= Self.echoTolerance
        }) {
            // The PC's mouse put it there. The receiver now knows a newer
            // position than our last report, so the next real move must go out.
            lastSent = nil
            return nil
        }

        var payload = CursorPositionPayload()
        if !bounds.isEmpty && bounds.contains(location) {
            // Inverse of InputInjector.normalizedToDisplay (last pixel = 1.0)
            func unit(_ v: CGFloat, _ origin: CGFloat, _ size: CGFloat) -> Float {
                Float(min(max((v - origin) / max(size - 1, 1), 0), 1))
            }
            payload.x = unit(location.x, bounds.minX, bounds.width)
            payload.y = unit(location.y, bounds.minY, bounds.height)
            payload.flags = CursorPositionPayload.visible
        }
        guard payload != lastSent else { return nil }   // e.g. moving around on another display
        lastSent = payload
        return payload
    }
}

/// The size macOS draws the pointer at now (1 = standard): Accessibility →
/// Display → Pointer size, times the growth of a shaken pointer ("Shake mouse
/// pointer to locate"). WindowServer's cursor scale (CGSGetCursorScale, the
/// private call Accessibility tools use, looked up at run time); 1 when it is
/// not there.
enum PointerScale {
    private typealias Connection = @convention(c) () -> Int32
    private typealias GetScale = @convention(c) (Int32, UnsafeMutablePointer<Float>) -> Int32
    private static let calls: (connection: Connection, get: GetScale)? = {
        guard let cg = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY),
              let connection = dlsym(cg, "CGSMainConnectionID"), let get = dlsym(cg, "CGSGetCursorScale") else { return nil }
        return (unsafeBitCast(connection, to: Connection.self), unsafeBitCast(get, to: GetScale.self))
    }()

    /// Now, within 0.5…8
    static var current: CGFloat {
        guard let calls else { return 1 }
        var scale: Float = 1
        guard calls.get(calls.connection(), &scale) == 0, scale.isFinite, scale > 0 else { return 1 }
        return CGFloat(min(max(scale, 0.5), 8))
    }

    /// In steps of a tenth: a pointer that grows and shrinks goes out a few
    /// times, not with every frame of its animation
    static func step(_ scale: CGFloat) -> CGFloat { (scale * 10).rounded() / 10 }
}

/// macOS's "Shake mouse pointer to locate", for the PC's picture of the
/// pointer. WindowServer grows a pointer that a hand shakes on the Mac's own
/// mouse or trackpad, but its cursor scale does not show it, and a pointer the
/// PC's mouse moves (injected) never grows (both measured: `screens-bench
/// dockfull`). So the pointer's moves are watched here, the Mac's own and the
/// PC's: swung to and fro fast, the pointer grows quickly to `largest` times
/// its size, and shrinks back a moment after the shaking stops. Off when
/// macOS's setting is off (CGDisableCursorLocationMagnification). Pure; tested.
struct ShakeGrowth {
    static let reversals = 3                // changes of direction within `window` that are shaking
    static let window = 0.8                 // seconds
    static let minSwing: CGFloat = 50       // points between two changes of direction
    static let minSpeed: CGFloat = 1000     // points a second over such a swing
    static let largest: CGFloat = 4
    static let growPerSecond: CGFloat = 15
    static let shrinkPerSecond: CGFloat = 6

    private(set) var factor: CGFloat = 1
    private var lastX: CGFloat?
    private var lastTime = 0.0
    private var direction = 0
    private var swingStart: (x: CGFloat, time: Double)?
    private var turns: [Double] = []
    private var lastUpdate: Double?

    /// The pointer at `x` now (global points; nil: it did not move); the
    /// factor to draw it larger by
    mutating func update(x: CGFloat?, now: Double, enabled: Bool = true) -> CGFloat {
        if let x {
            if let lastX, abs(x - lastX) >= 0.5 {
                let heading = x > lastX ? 1 : -1
                if direction == 0 {
                    direction = heading
                    swingStart = (lastX, lastTime)
                } else if heading != direction {
                    // It turned at lastX: a fast, long enough swing since the last turn counts
                    if let start = swingStart {
                        let swing = abs(lastX - start.x), took = max(lastTime - start.time, 0.001)
                        if swing >= Self.minSwing && swing / CGFloat(took) >= Self.minSpeed { turns.append(lastTime) }
                    }
                    swingStart = (lastX, lastTime)
                    direction = heading
                }
            }
            lastX = x
            lastTime = now
        }
        turns.removeAll { now - $0 > Self.window }
        let shaking = enabled && turns.count >= Self.reversals
        let dt = CGFloat(min(max(now - (lastUpdate ?? now), 0), 0.1))
        lastUpdate = now
        let target: CGFloat = shaking ? Self.largest : 1
        factor = factor < target ? min(target, factor + Self.growPerSecond * dt) : max(target, factor - Self.shrinkPerSecond * dt)
        return factor
    }

    /// macOS's own switch (Accessibility → Display → Pointer: "Shake mouse pointer to locate")
    static var macOSGrowsShakenPointer: Bool {
        settingLock.lock()
        defer { settingLock.unlock() }
        let now = CFAbsoluteTimeGetCurrent()
        if now - settingReadAt > 5 {
            let off = CFPreferencesCopyValue("CGDisableCursorLocationMagnification" as CFString, kCFPreferencesAnyApplication,
                                             kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? Bool ?? false
            setting = !off
            settingReadAt = now
        }
        return setting
    }
    private static var setting = true
    private static var settingReadAt = -Double.infinity
    private static let settingLock = NSLock()
}

/// NSCursor → CURSOR_SHAPE bitmap
enum PointerImage {
    /// streamPixelsPerPoint: stream width / display width in points;
    /// pointerScale: the size macOS draws it at (PointerScale), in its scale
    static func render(_ cursor: NSCursor, streamPixelsPerPoint: CGFloat, pointerScale: CGFloat = 1) -> CursorShapePayload? {
        let size = cursor.image.size
        guard size.width >= 1, size.height >= 1, streamPixelsPerPoint > 0, pointerScale > 0 else { return nil }

        // 2 pixels per point (the Retina image), more for a larger pointer (up to
        // 4: a shaken one is upscaled the rest); less for very large pointers
        let maxSide = CGFloat(CursorShapePayload.maxSide)
        let bitmapScale = min(2 * min(max(pointerScale, 1), 2), maxSide / max(size.width, size.height))
        let w = max(1, min(CursorShapePayload.maxSide, Int((size.width * bitmapScale).rounded(.up))))
        let h = max(1, min(CursorShapePayload.maxSide, Int((size.height * bitmapScale).rounded(.up))))

        // BGRA in memory, premultiplied: what the receiver uploads
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                            | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        cursor.image.draw(in: CGRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.current = previous

        // Row 0 of a bitmap context is the top of the image
        guard let base = ctx.data else { return nil }
        var pixels = Data(capacity: w * h * 4)
        for row in 0..<h {
            pixels.append(base.advanced(by: row * ctx.bytesPerRow).assumingMemoryBound(to: UInt8.self),
                          count: w * 4)
        }

        // NSCursor's hot spot is measured from the top-left
        let hot = cursor.hotSpot
        var shape = CursorShapePayload()
        shape.width = UInt16(w)
        shape.height = UInt16(h)
        shape.hotspotX = UInt16(min(max(Int((hot.x * bitmapScale).rounded()), 0), w - 1))
        shape.hotspotY = UInt16(min(max(Int((hot.y * bitmapScale).rounded()), 0), h - 1))
        shape.scale = Float(streamPixelsPerPoint * pointerScale / bitmapScale)
        shape.pixels = pixels
        shape.id = shape.computeId()
        return shape
    }
}

/// Polls the pointer while a receiver draws it. start/stop on the main thread.
final class PointerMonitor {
    /// Main thread
    var onShape: ((CursorShapePayload) -> Void)?
    /// Monitor queue
    var onPosition: ((CursorPositionPayload) -> Void)?

    private let displayID: CGDirectDisplayID
    private let streamWidth: Int
    private let echo: PointerEcho
    private let queue = DispatchQueue(label: "com.externaldisplay.pointer", qos: .userInteractive)

    // Monitor queue
    private var timer: DispatchSourceTimer?
    private var tracker = PointerTracker()
    private var lastShapeCheck: CFTimeInterval = 0
    private var shapeCheckPending = false
    /// The pointer's size in the last shape checked (PointerScale, in steps)
    private var sentScale: CGFloat = 1
    /// A shaken pointer's growth (ShakeGrowth)
    private var shake = ShakeGrowth()

    // Main thread
    private var lastShapeId: UInt64?

    /// streamWidth: stream pixels across the display (sets the pointer's size)
    init(displayID: CGDirectDisplayID, streamWidth: Int, echo: PointerEcho) {
        self.displayID = displayID
        self.streamWidth = streamWidth
        self.echo = echo
    }

    func start() {
        lastShapeId = nil
        queue.async { [weak self] in
            guard let self else { return }
            self.tracker.reset()
            self.lastShapeCheck = 0
            self.sentScale = 1
            self.shake = ShakeGrowth()
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now(), repeating: .microseconds(8333), leeway: .milliseconds(1))
            timer.setEventHandler { [weak self] in self?.poll() }
            timer.resume()
            self.timer = timer
        }
        Log.info(.input, "Pointer sent separately (display \(displayID), stream width \(streamWidth))")
    }

    func stop() {
        onShape = nil
        queue.sync {
            timer?.cancel()
            timer = nil
            onPosition = nil
        }
    }

    private func poll() {
        guard let location = CGEvent(source: nil)?.location else { return }
        let injected = echo.recent
        if let position = tracker.update(location: location, bounds: CGDisplayBounds(displayID),
                                         injected: injected) {
            onPosition?(position)
        }
        // Shaken by the Mac's mouse or trackpad, or by the PC's (macOS grows it only for its own: the PC's
        // pointer grows for both)
        let growth = shake.update(x: tracker.moved ? location.x : nil, now: CACurrentMediaTime(),
                                  enabled: ShakeGrowth.macOSGrowsShakenPointer)

        // The image changes over text, links, edges: check often while it moves,
        // and while its size changes (a shaken pointer grows, then shrinks back
        // after the hand stopped)
        let now = CACurrentMediaTime()
        let scale = PointerScale.step(PointerScale.current * growth)
        let resizing = scale != sentScale
        guard !shapeCheckPending, now - lastShapeCheck >= (tracker.moved || resizing ? 1.0 / 30 : 0.25) else { return }
        lastShapeCheck = now
        shapeCheckPending = true
        sentScale = scale
        DispatchQueue.main.async { [weak self] in
            self?.checkShape(scale: scale)
            self?.queue.async { self?.shapeCheckPending = false }
        }
    }

    /// Main thread: AppKit. scale: the pointer's size now (PointerScale)
    private func checkShape(scale: CGFloat) {
        guard let onShape else { return }   // stopped
        // The only public API for the system-wide pointer image (Chrome Remote
        // Desktop uses it too); Apple marks it "to be deprecated"
        let cursor = NSCursor.currentSystem ?? NSCursor.arrow
        let pointsWide = CGDisplayBounds(displayID).width
        let pixelsPerPoint = pointsWide > 0 && streamWidth > 0 ? CGFloat(streamWidth) / pointsWide : 1
        guard let shape = PointerImage.render(cursor, streamPixelsPerPoint: pixelsPerPoint, pointerScale: scale),
              shape.id != lastShapeId else { return }
        lastShapeId = shape.id
        onShape(shape)
    }
}
