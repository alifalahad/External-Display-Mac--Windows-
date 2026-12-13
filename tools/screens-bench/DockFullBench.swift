// =============================================================================
// DockFullBench.swift — The Dock to a PC's screen while this Mac's own screen
// shows a full-screen app, and a shaken pointer's size (screens-bench dockfull)
// =============================================================================
// 1.1.2. About a minute; needs Accessibility for "Screens Bench". A temporary
// PC's screen appears, the pointer moves, and for a moment a full-screen
// window covers this Mac's own screen: nobody should use the Mac meanwhile.
//   1. A shaken pointer: the app's InputInjector moves it to and fro on the
//      PC's screen for 1.5 s, as a PC's fast mouse does. Does WindowServer's
//      cursor scale (PointerScale, what the app sends the PC) follow macOS's
//      "shake to locate" growth, and back?
//   2. The app's way to the Dock: the PC's pointer to the bottom of its screen,
//      then it rests there (EdgeHold) — with this Mac's desktop showing, then
//      with a full-screen window in front on this Mac's own screen (also after
//      a click on the PC's screen, as its user would make).
//   3. With that full-screen window: other motions at the PC's screen's bottom
//      (FullScreenBench's), each after the Dock went back to this Mac's screen.
// The Dock's place is read from this Mac's usable screen area (dockDisplay).
// Measured 2026-12-13 (macOS 27.2): the glide brings the Dock with the desktop
// showing, with windows over the PC's screen, after Mirror and Extend — and
// not while that screen is being captured (every way of capturing it), nor
// while this Mac's own screen shows a full-screen app. `dockpause` below.
// =============================================================================

import AppKit
import ApplicationServices
import CoreGraphics
import IOKit
import IOKit.hidsystem
import ScreenCaptureKit

/// The display the Dock is on now: the one whose usable area leaves room for
/// it (DockBench's dockDisplay; on macOS 27 the Dock draws in one window that
/// covers its whole display, so its windows do not say where it is)
func dockShownOn(_ displays: [CGDirectDisplayID]) -> CGDirectDisplayID? {
    guard let on = dockDisplay() else { return nil }
    return displays.contains(on) ? on : nil
}

/// The pointer as drawn on a display now: the pixels in which a capture with
/// the pointer differs from one without (its size in pixels), nil: none found
func drawnPointerSize(on display: CGDirectDisplayID) -> CGSize? {
    var result: CGSize?
    var done = false
    Task {
        defer { done = true }
        guard #available(macOS 14.0, *),
              let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let listed = content.displays.first(where: { $0.displayID == display }) else { return }
        let filter = SCContentFilter(display: listed, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.width = listed.width * 2
        config.height = listed.height * 2
        config.showsCursor = true
        guard let with = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else { return }
        config.showsCursor = false
        guard let without = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else { return }
        let a = Bitmap(with), b = Bitmap(without)
        guard a.width == b.width, a.height == b.height else { return }
        var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
        for y in 0..<a.height {
            for x in 0..<a.width {
                let i = (y * a.width + x) * 4
                if abs(Int(a.pixels[i]) - Int(b.pixels[i])) + abs(Int(a.pixels[i + 1]) - Int(b.pixels[i + 1]))
                    + abs(Int(a.pixels[i + 2]) - Int(b.pixels[i + 2])) > 48 {
                    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                }
            }
        }
        if maxX >= minX, maxY >= minY { result = CGSize(width: maxX - minX + 1, height: maxY - minY + 1) }
    }
    _ = waitFor(4) { done }
    return result
}

func runDockFull() {
    startAppKit()
    NSApp.setActivationPolicy(.regular)   // a full-screen window needs a regular app
    report.line("screens-bench dockfull — \(stamp()) — \(machineLine())")
    guard AXIsProcessTrusted() else {
        report.line("NEEDS Accessibility for \"Screens Bench\" (System Settings → Privacy & Security → Accessibility)")
        exit(2)
    }
    let saved = CGEvent(source: nil)?.location ?? .zero
    let mainID = CGMainDisplayID()
    let pc = VirtualDisplayManager()
    let size = ScreenSize(width: 1536, height: 864)
    let identity = VirtualDisplayManager.Identity(name: "Dock Full Bench", product: 0xEDCC,
                                                  serial: ScreenPlan.serial(deviceId: "dockfull-bench"))
    var ready: Bool?
    guard pc.createDisplay(width: size.width, height: size.height, refreshHz: 60, identity: identity, sizes: [size],
                           retina: true, retinaSizes: [size]) else { report.line("NOT MADE"); exit(1) }
    pc.whenActive { ready = $0 }
    _ = waitFor(6) { ready != nil }
    let id = pc.virtualDisplayID
    pump(1.5)
    let displays = [mainID, id]
    func dockText() -> String {
        guard let on = dockShownOn(displays) else { return "not showing" }
        return on == id ? "on the PC's screen" : "on this Mac's screen"
    }
    report.line("PC's screen: \(describe(id))")
    report.line("The Dock now: \(dockText()); its edge: \(DockEdge.current.rawValue)")

    let injector = InputInjector()
    injector.displayID = id
    func move(_ x: Float, _ y: Float, push: Float = 0) {
        var p = InputEventPayload()
        p.eventType = InputEventType.mouseMove.rawValue
        p.x = x
        p.y = y
        p.scrollDeltaY = push
        injector.processEvent(p)
    }

    // 1. A shaken pointer
    report.line("")
    move(0.5, 0.5)
    pump(0.5)
    let restSize = drawnPointerSize(on: id)
    let atRest = PointerScale.current
    var most = atRest
    // As a hand shakes a mouse: to and fro about four times a second, ±300 points, 120 moves a second
    // (what a PC sends)
    var i = 0
    let shakeStart = CACurrentMediaTime()
    func shakeStep() {
        let t = CACurrentMediaTime() - shakeStart
        move(Float(0.5 + 0.2 * sin(2 * Double.pi * 4 * t)), 0.5 + Float(0.03 * sin(2 * Double.pi * 7 * t)))
        pump(1.0 / 120)
        most = max(most, PointerScale.current)
        i += 1
    }
    while CACurrentMediaTime() - shakeStart < 1.2 { shakeStep() }
    // The pointer as drawn now, while it still shakes (the capture takes a moment)
    var shakenSize: CGSize?
    var captured = false
    Task { @MainActor in shakenSize = drawnPointerSize(on: id); captured = true }
    while !captured && CACurrentMediaTime() - shakeStart < 4 { shakeStep() }
    func sizeText(_ s: CGSize?) -> String { s.map { "\(Int($0.width))×\(Int($0.height)) px" } ?? "not found" }
    report.line("   the pointer as drawn on the PC's screen (Retina pixels): \(sizeText(restSize)) at rest, "
                + "\(sizeText(shakenSize)) while shaken")
    var after: [CGFloat] = []
    for _ in 0..<45 {
        pump(1.0 / 30)
        after.append(PointerScale.current)
    }
    report.line("1. A shaken pointer: WindowServer's scale \(f(Double(atRest), 2)) at rest, at most \(f(Double(most), 2)) "
                + "while shaken, \(f(Double(after.first ?? 0), 2)) right after, \(f(Double(after.last ?? 0), 2)) 1.5 s later"
                + (most > atRest + 0.2 ? ": it follows the growth" : ": it does NOT follow the growth"))

    // The Dock back on this Mac's screen: a glide at the bottom of this Mac's screen
    let macInjector = InputInjector()
    macInjector.displayID = mainID
    func dockToMac() {
        for k in 0...12 {
            var p = InputEventPayload()
            p.eventType = InputEventType.mouseMove.rawValue
            p.x = 0.5
            p.y = 0.5 + 0.5 * Float(k) / 12
            macInjector.processEvent(p)
            pump(1.0 / 60)
        }
        pump(2.6)
        var p = InputEventPayload()   // away from the edge again
        p.eventType = InputEventType.mouseMove.rawValue
        p.x = 0.5
        p.y = 0.5
        macInjector.processEvent(p)
        pump(0.8)
    }
    /// The app's way: the PC's pointer to the bottom, then it rests (EdgeHold glides it)
    func restAtPCBottom() {
        for k in 0...12 {
            move(0.5, 0.5 + 0.5 * Float(k) / 12)
            pump(1.0 / 60)
        }
        pump(2.6)
    }

    // 2. The app's way, desktop showing
    report.line("")
    dockToMac()
    report.line("2. Before: the Dock \(dockText())")
    restAtPCBottom()
    let desktopWorked = dockShownOn(displays) == id
    report.line("   the PC's pointer rests at the bottom, this Mac's desktop showing: the Dock \(dockText())")
    // With a window over the PC's screen: an app's window filling its usable area, and a borderless one
    // over all of it (as run-loopback.sh's scrolling page)
    if let pcScreen = screen(for: id) {
        for (label, borderless) in [("an app's window filling it", false), ("a borderless window over all of it", true)] {
            dockToMac()
            let w = NSWindow(contentRect: borderless ? pcScreen.frame : pcScreen.visibleFrame,
                             styleMask: borderless ? [.borderless] : [.titled, .resizable], backing: .buffered,
                             defer: false, screen: pcScreen)
            w.isReleasedWhenClosed = false
            w.backgroundColor = NSColor(calibratedRed: 0.2, green: 0.3, blue: 0.5, alpha: 1)
            w.setFrame(borderless ? pcScreen.frame : pcScreen.visibleFrame, display: true)
            w.orderFrontRegardless()
            pump(0.6)
            restAtPCBottom()
            report.line("   …with \(label) on the PC's screen: the Dock \(dockText())")
            w.orderOut(nil)
            pump(0.3)
        }
    }

    // With the PC's screen being captured, as the app captures it while its PC shows it — and variants
    dockToMac()
    var content: SCShareableContent?
    var listed = false
    SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { c, _ in DispatchQueue.main.async { content = c; listed = true } }
    _ = waitFor(4) { listed }
    if let scDisplay = content?.displays.first(where: { $0.displayID == id }) {
        let dockApp = content?.applications.first { $0.bundleIdentifier == "com.apple.dock" }
        typealias Variant = (label: String, filter: SCContentFilter, cursor: Bool)
        var variants: [Variant] = [("as the app (pointer left out)", SCContentFilter(display: scDisplay, excludingWindows: []), false),
                                   ("with the pointer in the picture", SCContentFilter(display: scDisplay, excludingWindows: []), true)]
        if let dockApp {
            variants.append(("without the Dock's windows", SCContentFilter(display: scDisplay, excludingApplications: [dockApp],
                                                                           exceptingWindows: []), false))
        }
        for variant in variants {
            dockToMac()
            let config = streamConfiguration(width: 1920, height: 1080, fps: 60)
            config.showsCursor = variant.cursor
            let capture = SCStream(filter: variant.filter, configuration: config, delegate: nil)
            let watcher = ChangeWatcher()
            try? capture.addStreamOutput(watcher, type: .screen, sampleHandlerQueue: DispatchQueue(label: "bench.dockfull.capture"))
            var started = false
            capture.startCapture { _ in DispatchQueue.main.async { started = true } }
            _ = waitFor(4) { started }
            pump(0.5)
            restAtPCBottom()
            report.line("   …with the PC's screen being captured, \(variant.label): the Dock \(dockText())")
            var stopped = false
            capture.stopCapture { _ in DispatchQueue.main.async { stopped = true } }
            _ = waitFor(3) { stopped }
            pump(0.5)
        }
    }

    // After the PC's screen was mirrored with this Mac's and on its own again (Mirror, then Extend)
    func mirror(_ on: Bool) {
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else { return }
        CGConfigureDisplayMirrorOfDisplay(config, id, on ? mainID : kCGNullDirectDisplay)
        CGCompleteDisplayConfiguration(config, .forSession)
        pump(1.5)
    }
    dockToMac()
    mirror(true)
    mirror(false)
    report.line("   mirrored and on its own again: \(describe(id)); the Dock \(dockText())")
    restAtPCBottom()
    report.line("   …then the PC's pointer rests at the bottom: the Dock \(dockText())")
    let mirrorWorked = dockShownOn(displays) == id
    if !mirrorWorked {
        dockToMac()
        restAtPCBottom()
        report.line("   …and once more: the Dock \(dockText())")
    }

    // …and with a full-screen window on this Mac's own screen
    dockToMac()
    guard let macScreen = screen(for: mainID) else { report.line("AppKit does not list this Mac's screen"); exit(1) }
    let full = FullScreenWindow(on: macScreen)
    guard full.enter() else {
        report.line("   the window did not go full screen")
        full.leave()
        CGWarpMouseCursorPosition(saved)
        pc.destroyDisplay()
        exit(1)
    }
    pump(1.5)
    report.line("   a full-screen window on this Mac's screen; the Dock \(dockText())")
    CGWarpMouseCursorPosition(CGPoint(x: CGDisplayBounds(id).midX, y: CGDisplayBounds(id).midY))
    pump(0.5)
    restAtPCBottom()
    var fullWorked = dockShownOn(displays) == id
    report.line("   the PC's pointer rests at the bottom, full screen on this Mac: the Dock \(dockText())")
    // As in real use: the PC's user clicks on the PC's screen first (its Space comes to the front)
    if !fullWorked {
        dockToMac()
        func click(_ x: Float, _ y: Float) {
            for type in [InputEventType.mouseDown, .mouseUp] {
                var p = InputEventPayload()
                p.eventType = type.rawValue
                p.x = x
                p.y = y
                p.button = 0
                injector.processEvent(p)
                pump(0.05)
            }
        }
        move(0.5, 0.3)
        pump(0.2)
        click(0.5, 0.3)   // the PC's screen's desktop
        pump(0.8)
        restAtPCBottom()
        fullWorked = dockShownOn(displays) == id
        report.line("   …after a click on the PC's screen (its Space in front): the Dock \(dockText())")
    }

    // 3. Other motions, while this Mac shows the full-screen window
    var worked: [String] = []
    if !fullWorked {
        report.line("")
        report.line("3. Other motions at the PC's screen's bottom, full screen on this Mac:")
        let b = CGDisplayBounds(id)
        for push in pushes(injector: injector) {
            dockToMac()
            CGWarpMouseCursorPosition(CGPoint(x: b.midX, y: b.midY))
            pump(0.4)
            push.run(b, 1.5)
            pump(1.0)
            let came = dockShownOn(displays) == id
            if came { worked.append(push.name) }
            report.line("   \(push.name): the Dock " + (came ? "CAME" : dockText()))
        }
    }

    full.leave()
    pump(1.0)
    CGWarpMouseCursorPosition(saved)
    pc.destroyDisplay()
    _ = waitFor(3) { !activeDisplays().contains(id) }
    pump(1.0)
    report.line("")
    report.line("Summary: shaken pointer \(most > atRest + 0.2 ? "followed" : "NOT followed") by the scale; the app's way "
                + "\(desktopWorked ? "works" : "FAILS") with the desktop showing and \(fullWorked ? "works" : "FAILS") with full "
                + "screen on this Mac" + (fullWorked ? "" : "; other motions that worked then: "
                                          + (worked.isEmpty ? "none" : worked.joined(separator: " | "))))
    report.line("DONE")
    exit(0)
}

// =============================================================================
// screens-bench dockpause — the capture of a PC's screen paused for the glide
// =============================================================================
// 1.1.2. About 30 s; Accessibility and Screen Recording for "Screens Bench". A
// temporary PC's screen appears and the pointer moves. While ScreenCaptureKit
// captures a display, macOS does not bring the Dock there (dockfull). Is a
// pause of the capture enough, how long must it last, and does the Dock stay
// when the capture starts again?
//   0. no capture (as dockfull: the Dock comes)
//   1. captured all along (as the app until 1.1.1: it does not)
//   2. the capture stopped as the pointer reaches the bottom, started again
//      once the Dock is there
//   3. the capture stopped while the glide is already under way
//   4. the capture started again as soon as the Dock begins to come
//   5. the capture stopped for 0.3 s only, as the pointer reaches the bottom
//      (the glide goes on: does the Dock still come?)
//   6. captured all along, moves posted as a mouse's (IOHIDPostEvent) instead
//      of the glide
// Only meaningful while this Mac's screen shows a desktop (an app in full
// screen there keeps the Dock: dockfull, dockhid): it waits up to 2 minutes
// for one before it starts.
// Each: how long the PC's picture stood still (no frames), and whether the Dock
// is still on the PC's screen 1.5 s after the capture runs again.
// =============================================================================

/// The display the Dock's own window covers (on macOS 27 one window, layer 20,
/// as large as its display): would tell where the Dock is also when it hides
/// itself (autohide), when the usable areas say nothing
func dockWindowDisplay(_ displays: [CGDirectDisplayID]) -> CGDirectDisplayID? {
    let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
    for w in list where (w[kCGWindowOwnerName as String] as? String) == "Dock"
        && (w[kCGWindowLayer as String] as? Int) == 20 {
        guard let b = w[kCGWindowBounds as String] as? [String: Any],
              let x = (b["X"] as? NSNumber)?.doubleValue, let y = (b["Y"] as? NSNumber)?.doubleValue else { continue }
        let frame = CGRect(x: x, y: y, width: (b["Width"] as? NSNumber)?.doubleValue ?? 0,
                           height: (b["Height"] as? NSNumber)?.doubleValue ?? 0)
        if let on = displays.first(where: { CGDisplayBounds($0) == frame }) { return on }
    }
    return nil
}

/// Counts a capture's complete frames (any thread)
final class FrameCounter: NSObject, SCStreamOutput {
    private let lock = NSLock()
    private var count = 0
    private var last = 0.0
    var frames: Int { lock.lock(); defer { lock.unlock() }; return count }
    var lastFrameAt: Double { lock.lock(); defer { lock.unlock() }; return last }
    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let list = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[String: Any]],
              let raw = list.first?[SCStreamFrameInfo.status.rawValue] as? Int,
              SCFrameStatus(rawValue: raw) == .complete else { return }
        lock.lock(); count += 1; last = CACurrentMediaTime(); lock.unlock()
    }
}

func runDockPause() {
    startAppKit()
    report.line("screens-bench dockpause — \(stamp()) — \(machineLine())")
    guard AXIsProcessTrusted() else {
        report.line("NEEDS Accessibility for \"Screens Bench\" (System Settings → Privacy & Security → Accessibility)")
        exit(2)
    }
    if macScreenState() != "a desktop" {
        report.line("This Mac's screen shows \(macScreenState()): waiting up to 2 minutes for a desktop "
                    + "(Control-← or a swipe; leave the Mac alone after that)…")
        guard waitFor(120, { macScreenState() == "a desktop" }) else {
            report.line("No desktop on this Mac's screen: nothing measured")
            exit(1)
        }
        pump(2.0)   // its Space settled
    }
    report.line("This Mac's screen shows \(macScreenState())")
    let hid = openHIDSystem()
    let saved = CGEvent(source: nil)?.location ?? .zero
    let mainID = CGMainDisplayID()
    let pc = VirtualDisplayManager()
    let size = ScreenSize(width: 1536, height: 864)
    let identity = VirtualDisplayManager.Identity(name: "Dock Pause Bench", product: 0xEDCD,
                                                  serial: ScreenPlan.serial(deviceId: "dockpause-bench"))
    var ready: Bool?
    guard pc.createDisplay(width: size.width, height: size.height, refreshHz: 120, identity: identity, sizes: [size],
                           retina: true, retinaSizes: [size]) else { report.line("NOT MADE"); exit(1) }
    pc.whenActive { ready = $0 }
    _ = waitFor(6) { ready != nil }
    let id = pc.virtualDisplayID
    pump(1.5)
    let displays = [mainID, id]
    func dockText() -> String {
        guard let on = dockShownOn(displays) else { return "not showing" }
        return on == id ? "on the PC's screen" : "on this Mac's screen"
    }
    report.line("PC's screen: \(describe(id))")
    report.line("The Dock now: \(dockText()); its edge: \(DockEdge.current.rawValue)")

    let injector = InputInjector()
    injector.displayID = id
    let macInjector = InputInjector()
    macInjector.displayID = mainID
    func move(_ on: InputInjector, _ x: Float, _ y: Float) {
        var p = InputEventPayload()
        p.eventType = InputEventType.mouseMove.rawValue
        p.x = x
        p.y = y
        on.processEvent(p)
    }
    func dockToMac() {
        for k in 0...12 { move(macInjector, 0.5, 0.5 + 0.5 * Float(k) / 12); pump(1.0 / 60) }
        _ = waitFor(2.6) { dockShownOn(displays) == mainID }
        pump(0.5)
        move(macInjector, 0.5, 0.5)
        pump(0.5)
    }
    /// The PC's pointer to the bottom of its screen (EdgeHold then glides it)
    func toPCBottom() {
        for k in 0...12 { move(injector, 0.5, 0.5 + 0.5 * Float(k) / 12); pump(1.0 / 60) }
    }
    func away() {
        move(injector, 0.5, 0.5)
        pump(0.3)
    }

    var content: SCShareableContent?
    var listed = false
    SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { c, _ in
        DispatchQueue.main.async { content = c; listed = true }
    }
    _ = waitFor(4) { listed }
    guard let scDisplay = content?.displays.first(where: { $0.displayID == id }) else {
        report.line("ScreenCaptureKit does not list the PC's screen (Screen Recording for \"Screens Bench\"?)")
        pc.destroyDisplay()
        exit(1)
    }
    /// As the app captures it (the PC's pixels, 60 FPS, the pointer left out)
    func startCapture(_ counter: FrameCounter) -> SCStream? {
        let capture = SCStream(filter: SCContentFilter(display: scDisplay, excludingWindows: []),
                               configuration: streamConfiguration(width: 1920, height: 1080, fps: 60), delegate: nil)
        try? capture.addStreamOutput(counter, type: .screen, sampleHandlerQueue: DispatchQueue(label: "bench.dockpause.capture"))
        var started: Bool?
        capture.startCapture { error in DispatchQueue.main.async { started = error == nil } }
        _ = waitFor(4) { started != nil }
        return started == true ? capture : nil
    }
    func stop(_ capture: SCStream?) {
        guard let capture else { return }
        var stopped = false
        capture.stopCapture { _ in DispatchQueue.main.async { stopped = true } }
        _ = waitFor(3) { stopped }
    }
    func ms(_ seconds: Double) -> String { "\(Int((seconds * 1000).rounded())) ms" }

    enum When { case never, all, beforeBottom, duringGlide, restartAtOnce, briefly, postedCaptured }
    let cases: [(String, When)] = [("0. no capture", .never),
                                   ("1. captured all along", .all),
                                   ("2. stopped as the pointer reaches the bottom, started after the glide", .beforeBottom),
                                   ("3. stopped 0.3 s into the glide, started after it", .duringGlide),
                                   ("4. stopped at the bottom, started again as soon as the Dock comes", .restartAtOnce),
                                   ("5. stopped for 0.3 s only, as the pointer reaches the bottom", .briefly),
                                   ("6. captured all along, moves posted as a mouse's instead of the glide", .postedCaptured)]
    var results: [String: Bool] = [:]
    for (label, when) in cases {
        report.line("")
        dockToMac()
        away()
        let counter = FrameCounter()
        var capture: SCStream? = when == .never ? nil : startCapture(counter)
        if when != .never && capture == nil { report.line("\(label): the capture did not start"); continue }
        pump(1.0)
        var stoppedAt: Double?
        if when == .beforeBottom || when == .restartAtOnce || when == .briefly {
            stop(capture); capture = nil
            stoppedAt = CACurrentMediaTime()
        }
        if when == .postedCaptured {
            let b = CGDisplayBounds(id)
            CGWarpMouseCursorPosition(CGPoint(x: b.midX, y: b.midY))
            pump(0.2)
            if let hid {
                let pushStart = CACurrentMediaTime()
                var k = 0
                while CACurrentMediaTime() - pushStart < 2.4 && dockShownOn(displays) != id {
                    postMouseMove(hid, dx: k % 2 == 0 ? 1 : -1, dy: 12)
                    k += 1
                    pump(1.0 / 120)
                }
            } else {
                report.line("   (IOHIDSystem did not open)")
            }
        } else {
            toPCBottom()
        }
        let bottomAt = CACurrentMediaTime()
        if when == .duringGlide {
            pump(0.3)
            stop(capture); capture = nil
            stoppedAt = CACurrentMediaTime()
        }
        var stillFor: Double?
        if when == .briefly, let stoppedAt {
            pump(max(0, stoppedAt + 0.3 - CACurrentMediaTime()))
            let againCounter = FrameCounter()
            capture = startCapture(againCounter)
            _ = waitFor(2) { againCounter.frames > 0 }
            stillFor = (againCounter.frames > 0 ? againCounter.lastFrameAt : CACurrentMediaTime()) - stoppedAt
            report.line("   (5: the Dock \(dockText()) as the capture runs again, the picture still for \(ms(stillFor ?? 0)))")
        }
        let came = waitFor(2.6) { dockShownOn(displays) == id }
        let cameAt = CACurrentMediaTime()
        var line = "\(label): the Dock " + (came ? "CAME \(ms(cameAt - bottomAt)) after the pointer reached the bottom"
                                                       + (stoppedAt.map { ", \(ms(cameAt - $0)) after the capture stopped" } ?? "")
                                                : "did NOT come (\(dockText()))")
        if let stoppedAt, stillFor == nil {
            // 2, 3: once the glide is over (as the app would by itself); 4: at once
            if when != .restartAtOnce {
                let glideOver = bottomAt + EdgeHold.after + EdgeHold.lasting
                if CACurrentMediaTime() < glideOver { pump(glideOver - CACurrentMediaTime()) }
            }
            let againCounter = FrameCounter()
            let restartAt = CACurrentMediaTime()
            capture = startCapture(againCounter)
            _ = waitFor(2) { againCounter.frames > 0 }
            let firstFrame = againCounter.frames > 0 ? againCounter.lastFrameAt : CACurrentMediaTime()
            line += "; capturing again \(ms(firstFrame - restartAt)) after its start (first frame): the picture stood "
                + "still \(ms(firstFrame - stoppedAt))"
        }
        pump(1.5)
        let stayed = dockShownOn(displays) == id
        line += came ? "; 1.5 s later: " + (stayed ? "still there" : "GONE (\(dockText()))") : ""
        let window = dockWindowDisplay(displays)
        line += "; its window " + (window == id ? "on the PC's screen" : window == mainID ? "on this Mac's" : "not found")
        line += "; this Mac's screen: \(macScreenState())"
        report.line(line)
        results[label] = came && stayed
        stop(capture)
        away()
    }

    dockToMac()
    if let hid { IOServiceClose(hid) }
    CGWarpMouseCursorPosition(saved)
    pc.destroyDisplay()
    _ = waitFor(3) { !activeDisplays().contains(id) }
    pump(1.0)
    report.line("")
    report.line("Summary: " + cases.map { "\($0.0.prefix(2)) \(results[$0.0] == true ? "comes" : "no")" }.joined(separator: ", "))
    report.line("DONE")
    exit(0)
}

// =============================================================================
// screens-bench dockhid — the Dock brought by moves posted as a mouse's
// =============================================================================
// 1.1.2. About 30 s; Accessibility for "Screens Bench" (and Screen Recording
// for the captured case). The app's glide (CGEvent warps and moves) brings the
// Dock to a PC's screen only while that screen is not captured and no app is
// full screen on this Mac's screen (dockfull, dockpause); a hand's mouse
// brings it there anyway. IOHIDPostEvent with relative moves goes in where a
// mouse's moves go in: does it bring the Dock where the glide cannot?
//   0. this Mac's screen now: a desktop, or an app in full screen
//   1. the app's glide, for comparison
//   2. moves posted as a mouse's, down against the bottom (as a hand pushes on)
//   3. the same while the PC's screen is captured (as the app captures it)
// Each case on a temporary PC's screen of its own: when it goes, the Dock goes
// back to this Mac's screen.
// =============================================================================

/// What this Mac's main display shows now: its current Space (SkyLight, read only)
func macScreenState() -> String {
    typealias CopySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
    typealias MainConnection = @convention(c) () -> Int32
    guard let sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
          let copy = dlsym(sky, "SLSCopyManagedDisplaySpaces"), let main = dlsym(sky, "SLSMainConnectionID"),
          let uuid = CGDisplayCreateUUIDFromDisplayID(CGMainDisplayID())?.takeRetainedValue(),
          let wanted = CFUUIDCreateString(nil, uuid) as String? else { return "not known" }
    let connection = unsafeBitCast(main, to: MainConnection.self)()
    guard let list = unsafeBitCast(copy, to: CopySpaces.self)(connection)?.takeRetainedValue() as? [[String: Any]] else {
        return "not known"
    }
    for display in list {
        let id = display["Display Identifier"] as? String ?? ""
        guard id == wanted || id == "Main" || list.count == 1 else { continue }
        let type = (display["Current Space"] as? [String: Any])?["type"] as? Int
        return type == 4 ? "an app in full screen" : type == 0 ? "a desktop" : "Space type \(type.map(String.init) ?? "?")"
    }
    return "not known"
}

/// IOHIDSystem, to post events as a device's
func openHIDSystem() -> io_connect_t? {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kIOHIDSystemClass))
    guard service != 0 else { return nil }
    defer { IOObjectRelease(service) }
    var connection: io_connect_t = 0
    guard IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &connection) == KERN_SUCCESS else { return nil }
    return connection
}

/// A mouse's move by (dx, dy) points, through IOHIDSystem
@discardableResult
func postMouseMove(_ connection: io_connect_t, dx: Int32, dy: Int32) -> kern_return_t {
    var data = NXEventData()
    data.mouseMove.dx = dx
    data.mouseMove.dy = dy
    return IOHIDPostEvent(connection, UInt32(NX_MOUSEMOVED), IOGPoint(x: 0, y: 0), &data, UInt32(kNXEventDataVersion), 0,
                          IOOptionBits(kIOHIDSetRelativeCursorPosition))
}

func runDockHID() {
    startAppKit()
    report.line("screens-bench dockhid — \(stamp()) — \(machineLine())")
    guard AXIsProcessTrusted() else {
        report.line("NEEDS Accessibility for \"Screens Bench\" (System Settings → Privacy & Security → Accessibility)")
        exit(2)
    }
    let access = IOHIDCheckAccess(kIOHIDRequestTypePostEvent)
    report.line("Posting events as a device's: " + (access == kIOHIDAccessTypeGranted ? "allowed"
                : access == kIOHIDAccessTypeDenied ? "DENIED" : "not decided yet"))
    guard let hid = openHIDSystem() else { report.line("IOHIDSystem did not open"); exit(1) }
    let saved = CGEvent(source: nil)?.location ?? .zero
    let mainID = CGMainDisplayID()

    enum Way { case glide, posted, postedCaptured }
    let cases: [(String, Way)] = [("1. the app's glide", .glide),
                                  ("2. moves posted as a mouse's, down against the bottom", .posted),
                                  ("3. the same while the PC's screen is captured", .postedCaptured)]
    var results: [String: Bool] = [:]
    for (n, (label, way)) in cases.enumerated() {
        report.line("")
        let pc = VirtualDisplayManager()
        let size = ScreenSize(width: 1536, height: 864)
        let identity = VirtualDisplayManager.Identity(name: "Dock HID Bench", product: 0xEDCE,
                                                      serial: ScreenPlan.serial(deviceId: "dockhid-bench-\(n)"))
        var ready: Bool?
        guard pc.createDisplay(width: size.width, height: size.height, refreshHz: 120, identity: identity, sizes: [size],
                               retina: true, retinaSizes: [size]) else { report.line("\(label): NOT MADE"); continue }
        pc.whenActive { ready = $0 }
        _ = waitFor(6) { ready != nil }
        let id = pc.virtualDisplayID
        pump(1.5)
        let displays = [mainID, id]
        func dockText() -> String {
            guard let on = dockShownOn(displays) else { return "not showing" }
            return on == id ? "on the PC's screen" : "on this Mac's screen"
        }
        report.line("0. this Mac's screen shows \(macScreenState()); the Dock \(dockText()); posting "
                    + (access == kIOHIDAccessTypeGranted ? "allowed" : "not allowed"))

        var capture: SCStream?
        if way == .postedCaptured {
            var content: SCShareableContent?
            var listed = false
            SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { c, _ in
                DispatchQueue.main.async { content = c; listed = true }
            }
            _ = waitFor(4) { listed }
            if let scDisplay = content?.displays.first(where: { $0.displayID == id }) {
                let stream = SCStream(filter: SCContentFilter(display: scDisplay, excludingWindows: []),
                                      configuration: streamConfiguration(width: 1920, height: 1080, fps: 60), delegate: nil)
                try? stream.addStreamOutput(FrameCounter(), type: .screen, sampleHandlerQueue: DispatchQueue(label: "bench.dockhid"))
                var started: Bool?
                stream.startCapture { error in DispatchQueue.main.async { started = error == nil } }
                _ = waitFor(4) { started != nil }
                capture = started == true ? stream : nil
            }
            if capture == nil { report.line("\(label): the capture did not start (Screen Recording?)") }
            pump(1.0)
        }

        let b = CGDisplayBounds(id)
        let start = CACurrentMediaTime()
        switch way {
        case .glide:
            let injector = InputInjector()
            injector.displayID = id
            for k in 0...12 {
                var p = InputEventPayload()
                p.eventType = InputEventType.mouseMove.rawValue
                p.x = 0.5
                p.y = 0.5 + 0.5 * Float(k) / 12
                injector.processEvent(p)
                pump(1.0 / 60)
            }
        case .posted, .postedCaptured:
            // From the middle of the PC's screen, as a hand moves a mouse down and pushes on: 120 moves a second
            CGWarpMouseCursorPosition(CGPoint(x: b.midX, y: b.midY))
            pump(0.2)
            var k = 0
            while CACurrentMediaTime() - start < 2.4 && dockShownOn(displays) != id {
                let kr = postMouseMove(hid, dx: k % 2 == 0 ? 1 : -1, dy: 12)
                if k == 0 && kr != KERN_SUCCESS { report.line("   IOHIDPostEvent: error \(kr)") }
                k += 1
                pump(1.0 / 120)
            }
        }
        let came = waitFor(way == .glide ? 2.6 : 0.6) { dockShownOn(displays) == id }
        let at = CGEvent(source: nil)?.location ?? .zero
        report.line("\(label): the Dock " + (came ? "CAME after \(Int((CACurrentMediaTime() - start) * 1000)) ms" : "did NOT come (\(dockText()))")
                    + "; the pointer at (\(Int(at.x)), \(Int(at.y))), the screen's bottom row \(Int(b.maxY - 1))")
        results[label] = came
        if let capture {
            var stopped = false
            capture.stopCapture { _ in DispatchQueue.main.async { stopped = true } }
            _ = waitFor(3) { stopped }
        }
        CGWarpMouseCursorPosition(saved)
        pc.destroyDisplay()
        _ = waitFor(3) { !activeDisplays().contains(id) }
        pump(1.5)
    }
    IOServiceClose(hid)
    CGWarpMouseCursorPosition(saved)
    report.line("")
    report.line("Summary: " + cases.map { "\($0.0.prefix(2)) \(results[$0.0] == true ? "comes" : "no")" }.joined(separator: ", ")
                + " (this Mac's screen: \(macScreenState()))")
    report.line("DONE")
    exit(0)
}
