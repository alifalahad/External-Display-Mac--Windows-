// =============================================================================
// FullScreenBench.swift — the Dock in full screen, resolutions, mirroring
// (screens-bench fullscreen)
// =============================================================================
// What macOS does with a PC's screen, in one run of about two minutes:
//   A  the Dock over a full-screen app: on a PC's screen and on this Mac's
//      own, the pointer pushed against the bottom edge in several ways (the
//      app's own InputInjector first)
//   B  a virtual display with several resolutions: which modes macOS lists,
//      and switching between them
//   C  System Settings' mirroring with a PC's screen: what the display APIs
//      say, what a running capture of it delivers, and a capture of the
//      display it mirrors
// Pictures go to --shots=<folder>. Temporary screens come and go, and the
// pointer moves: nobody should use the Mac meanwhile. Needs Accessibility and
// Screen Recording for "Screens Bench".
// =============================================================================

import AppKit
import ApplicationServices
import CoreGraphics
import CoreImage
import ScreenCaptureKit

// ── The Dock ────────────────────────────────────────────────────────────────

/// The Dock's windows on screen now: layer and place
func dockWindowList() -> [(layer: Int, bounds: CGRect, alpha: Double)] {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return [] }
    return list.compactMap { info in
        guard (info[kCGWindowOwnerName as String] as? String) == "Dock",
              let dict = info[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: dict) else { return nil }
        return (info[kCGWindowLayer as String] as? Int ?? 0, rect, info[kCGWindowAlpha as String] as? Double ?? 1)
    }
}

func dockText(on display: CGDirectDisplayID) -> String {
    let b = CGDisplayBounds(display)
    let mine = dockWindowList().filter { $0.bounds.intersects(b) }
    return mine.isEmpty ? "no Dock window" : mine.map {
        "layer \($0.layer) \(Int($0.bounds.width))×\(Int($0.bounds.height)) at (\(Int($0.bounds.minX)), \(Int($0.bounds.minY)))"
    }.joined(separator: "; ")
}

var shotsFolder: String?
private var shotNumber = 0

/// A picture of a display, to look at afterwards
func shot(_ display: CGDirectDisplayID, _ name: String) {
    guard let folder = shotsFolder else { return }
    shotNumber += 1
    let path = "\(folder)/\(String(format: "%02d", shotNumber))-\(name).png"
    var done = false
    Task {
        defer { done = true }
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let listed = content.displays.first(where: { $0.displayID == display }) else {
            report.line("    (no picture \(name): ScreenCaptureKit does not list display \(display))")
            return
        }
        let config = SCStreamConfiguration()
        config.width = listed.width
        config.height = listed.height
        config.showsCursor = true
        if #available(macOS 14.0, *) {
            guard let image = try? await SCScreenshotManager.captureImage(
                contentFilter: SCContentFilter(display: listed, excludingWindows: []), configuration: config) else { return }
            savePNG(image, path)
        }
    }
    _ = waitFor(3) { done }
}

func savePNG(_ image: CGImage, _ path: String) {
    guard let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil)
    else { return }
    CGImageDestinationAddImage(destination, image, nil)
    CGImageDestinationFinalize(destination)
}

/// A window full screen on a display (its own Space), for the Dock test
final class FullScreenWindow: NSObject, NSWindowDelegate {
    let window: NSWindow
    private(set) var isFull = false

    init(on screen: NSScreen) {
        let f = screen.frame
        window = NSWindow(contentRect: NSRect(x: f.midX - 300, y: f.midY - 200, width: 600, height: 400),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        super.init()
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenPrimary]
        window.title = "Screens Bench full screen"
        window.backgroundColor = NSColor(calibratedRed: 0.15, green: 0.35, blue: 0.25, alpha: 1)
        window.delegate = self
        window.setFrameOrigin(NSPoint(x: f.midX - 300, y: f.midY - 200))
    }

    func windowDidEnterFullScreen(_ notification: Notification) { isFull = true }
    func windowDidExitFullScreen(_ notification: Notification) { isFull = false }

    func enter() -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        pump(0.5)
        window.toggleFullScreen(nil)
        return waitFor(6) { self.isFull }
    }

    func leave() {
        window.toggleFullScreen(nil)
        _ = waitFor(6) { !self.isFull }
        pump(0.5)
        window.orderOut(nil)
        pump(0.3)
    }
}

// ── A: the Dock over a full-screen app ──────────────────────────────────────

/// One way to push at the bottom, for `seconds`
struct Push {
    let name: String
    let run: (_ bounds: CGRect, _ seconds: Double) -> Void
}

func post(_ type: CGEventType, at point: CGPoint, dx: Int64 = 0, dy: Int64 = 0, source: CGEventSource?, tap: CGEventTapLocation) {
    guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left) else { return }
    event.setIntegerValueField(.mouseEventDeltaX, value: dx)
    event.setIntegerValueField(.mouseEventDeltaY, value: dy)
    event.post(tap: tap)
}

func pushes(injector: InputInjector) -> [Push] {
    let combined = CGEventSource(stateID: .combinedSessionState)
    let hid = CGEventSource(stateID: .hidSystemState)
    func input(_ x: Float, _ y: Float, pushY: Float) {
        var p = InputEventPayload()
        p.eventType = InputEventType.mouseMove.rawValue
        p.x = x
        p.y = y
        p.scrollDeltaY = pushY
        injector.processEvent(p)
    }
    /// From the middle down to the bottom, as a hand does (a third of a second)
    func approach(_ move: (CGFloat) -> Void) {
        for i in 0...20 {
            move(0.5 + 0.5 * CGFloat(i) / 20)
            pump(1.0 / 60)
        }
    }
    func loop(_ seconds: Double, _ body: (Int) -> Void) {
        for i in 0..<Int(seconds * 60) {
            body(i)
            pump(1.0 / 60)
        }
    }
    return [
        Push(name: "app: the PC's moves with its push (as now)") { _, s in
            approach { input(0.5, Float($0), pushY: 0) }
            loop(s) { _ in input(0.5, 1, pushY: 8) }
        },
        Push(name: "app: moves along the edge, no push") { _, s in
            approach { input(0.5, Float($0), pushY: 0) }
            loop(s) { i in input(0.5 + Float(i % 30) * 0.001, 1, pushY: 0) }
        },
        Push(name: "events without warping, push 10") { b, s in
            approach { post(.mouseMoved, at: CGPoint(x: b.midX, y: b.minY + (b.height - 1) * $0), dy: 20, source: combined, tap: .cghidEventTap) }
            loop(s) { _ in post(.mouseMoved, at: CGPoint(x: b.midX, y: b.maxY - 1), dy: 10, source: combined, tap: .cghidEventTap) }
        },
        Push(name: "events without warping, below the edge, push 40") { b, s in
            approach { post(.mouseMoved, at: CGPoint(x: b.midX, y: b.minY + (b.height - 1) * $0), dy: 20, source: combined, tap: .cghidEventTap) }
            loop(s) { i in post(.mouseMoved, at: CGPoint(x: b.midX + CGFloat(i % 2), y: b.maxY + 20), dx: i % 2 == 0 ? 1 : -1, dy: 40, source: combined, tap: .cghidEventTap) }
        },
        Push(name: "hardware-state source, at the very last point (maxY - 0.01), push 20") { b, s in
            approach { post(.mouseMoved, at: CGPoint(x: b.midX, y: b.minY + (b.height - 1) * $0), dy: 20, source: hid, tap: .cghidEventTap) }
            loop(s) { i in post(.mouseMoved, at: CGPoint(x: b.midX + CGFloat(i % 2), y: b.maxY - 0.01), dx: i % 2 == 0 ? 1 : -1, dy: 20, source: hid, tap: .cghidEventTap) }
        },
        Push(name: "session tap, push 20, up a little and down again") { b, s in
            approach { post(.mouseMoved, at: CGPoint(x: b.midX, y: b.minY + (b.height - 1) * $0), dy: 20, source: combined, tap: .cgSessionEventTap) }
            loop(s) { i in
                let up = (i / 10) % 2 == 1
                post(.mouseMoved, at: CGPoint(x: b.midX, y: b.maxY - (up ? 4 : 1)), dy: up ? -3 : 20, source: combined, tap: .cgSessionEventTap)
            }
        },
        Push(name: "warp with association off, push 20") { b, s in
            approach { post(.mouseMoved, at: CGPoint(x: b.midX, y: b.minY + (b.height - 1) * $0), dy: 20, source: combined, tap: .cghidEventTap) }
            CGAssociateMouseAndMouseCursorPosition(0)
            loop(s) { i in post(.mouseMoved, at: CGPoint(x: b.midX + CGFloat(i % 2), y: b.maxY - 1), dx: i % 2 == 0 ? 1 : -1, dy: 20, source: combined, tap: .cghidEventTap) }
            CGAssociateMouseAndMouseCursorPosition(1)
        },
    ]
}

func dockSection(on display: CGDirectDisplayID, what: String, short: String, only: Int? = nil) -> [String] {
    var worked: [String] = []
    report.line("")
    report.line("A. \(what): \(describe(display))")
    guard let screen = screen(for: display) else { report.line("  AppKit does not list it"); return [] }
    let full = FullScreenWindow(on: screen)
    guard full.enter() else { report.line("  the window did not go full screen"); full.leave(); return [] }
    pump(1.0)
    let b = CGDisplayBounds(display)
    func rest() {   // the pointer in the middle: the Dock goes again
        CGWarpMouseCursorPosition(CGPoint(x: b.midX, y: b.midY))
        for i in 0..<6 {
            post(.mouseMoved, at: CGPoint(x: b.midX + CGFloat(i), y: b.midY), dx: 1, source: nil, tap: .cghidEventTap)
            pump(1.0 / 60)
        }
        pump(1.2)
    }
    rest()
    let before = dockText(on: display)
    report.line("  full screen, the pointer in the middle: \(before)")
    shot(display, "\(short)-middle")
    let injector = InputInjector()
    injector.displayID = display
    let all = pushes(injector: injector)
    for (i, push) in all.enumerated() where only == nil || i < only! {
        push.run(b, 1.6)
        pump(0.3)
        let now = dockText(on: display)
        let at = CGEvent(source: nil)?.location ?? .zero
        report.line("  \(i + 1). \(push.name): \(now)\(now != before ? "  ← changed" : "") (pointer at \(f(at.x)), \(f(at.y)))")
        shot(display, "\(short)-push\(i + 1)")
        if now != before { worked.append(push.name) }
        rest()
    }
    full.leave()
    return worked
}

// ── C: what a capture delivers ──────────────────────────────────────────────

final class FrameWatch: NSObject, SCStreamOutput {
    private let lock = NSLock()
    private var frames = 0
    private var last: (text: String, buffer: CVPixelBuffer)?
    private static let context = CIContext()

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let all = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let info = all.first, let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let rect = (info[.contentRect] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } ?? .zero
        let text = "\(CVPixelBufferGetWidth(buffer))×\(CVPixelBufferGetHeight(buffer)) px, content rect "
            + "(\(f(rect.minX, 0)), \(f(rect.minY, 0))) \(f(rect.width, 0))×\(f(rect.height, 0)), content scale "
            + "\(info[.contentScale] as? Double ?? 0), scale \(info[.scaleFactor] as? Double ?? 0)"
        lock.lock()
        frames += 1
        last = (text, buffer)
        lock.unlock()
    }

    /// Frames since the last call, and what the last one was
    func take(saveAs name: String? = nil) -> String {
        lock.lock()
        let n = frames, l = last
        frames = 0
        lock.unlock()
        if let name, let folder = shotsFolder, let l {
            let image = CIImage(cvPixelBuffer: l.buffer)
            if let cg = Self.context.createCGImage(image, from: image.extent) {
                shotNumber += 1
                savePNG(cg, "\(folder)/\(String(format: "%02d", shotNumber))-\(name).png")
            }
        }
        return "\(n) frames; last: \(l?.text ?? "none")"
    }
}

func startWatch(_ display: CGDirectDisplayID, width: Int, height: Int) -> (SCStream, FrameWatch)? {
    var content: SCShareableContent?
    var listed = false
    SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { c, _ in
        DispatchQueue.main.async { content = c; listed = true }
    }
    _ = waitFor(4) { listed }
    report.line("    ScreenCaptureKit lists: " + (content?.displays.map { "\($0.displayID) (\($0.width)×\($0.height))" }.joined(separator: ", ") ?? "nothing"))
    guard let scDisplay = content?.displays.first(where: { $0.displayID == display }) else { return nil }
    let watch = FrameWatch()
    let stream = SCStream(filter: SCContentFilter(display: scDisplay, excludingWindows: []),
                          configuration: streamConfiguration(width: width, height: height, fps: 60), delegate: nil)
    do { try stream.addStreamOutput(watch, type: .screen, sampleHandlerQueue: DispatchQueue(label: "bench.frames")) } catch { return nil }
    var started = false, failed: Error?
    stream.startCapture { e in DispatchQueue.main.async { failed = e; started = true } }
    _ = waitFor(5) { started }
    if let failed { report.line("    capture did not start: \(failed.localizedDescription)"); return nil }
    return (stream, watch)
}

private var reconfigurations: [String] = []

func watchReconfigurations() {
    CGDisplayRegisterReconfigurationCallback({ id, flags, _ in
        guard !flags.contains(.beginConfigurationFlag) else { return }
        var names: [String] = []
        for (flag, name) in [(CGDisplayChangeSummaryFlags.movedFlag, "moved"), (.setMainFlag, "main"), (.setModeFlag, "mode"),
                             (.addFlag, "added"), (.removeFlag, "removed"), (.enabledFlag, "enabled"), (.disabledFlag, "disabled"),
                             (.mirrorFlag, "mirror"), (.unMirrorFlag, "unmirror"), (.desktopShapeChangedFlag, "shape")]
        where flags.contains(flag) { names.append(name) }
        reconfigurations.append("display \(id): \(names.joined(separator: " "))")
    }, nil)
}

func takeReconfigurations() -> String {
    defer { reconfigurations = [] }
    return reconfigurations.isEmpty ? "none" : reconfigurations.joined(separator: "; ")
}

func mirrorFacts(_ id: CGDirectDisplayID) -> String {
    var online = [CGDirectDisplayID](repeating: 0, count: 16)
    var n: UInt32 = 0
    CGGetOnlineDisplayList(16, &online, &n)
    return "active \(activeDisplays()), online \(online.prefix(Int(n)).map { $0 }), in a mirror set \(CGDisplayIsInMirrorSet(id) != 0), "
        + "mirrors \(CGDisplayMirrorsDisplay(id)), primary \(CGDisplayPrimaryDisplay(id)), bounds \(Int(CGDisplayBounds(id).width))×"
        + "\(Int(CGDisplayBounds(id).height)), mode " + (VirtualDisplayManager.size(of: id)?.text ?? "none")
}

// ── The run ─────────────────────────────────────────────────────────────────

func runFullScreen() {
    startAppKit()
    NSApp.setActivationPolicy(.regular)
    for arg in positional where arg.hasPrefix("shots=") { shotsFolder = String(arg.dropFirst(6)) }
    report.line("screens-bench fullscreen — \(stamp()) — \(machineLine())")
    guard AXIsProcessTrusted(), CGPreflightScreenCaptureAccess() else {
        report.line("NEEDS Accessibility (\(AXIsProcessTrusted())) and Screen Recording (\(CGPreflightScreenCaptureAccess())) for \"Screens Bench\"")
        exit(2)
    }
    watchReconfigurations()
    let saved = CGEvent(source: nil)?.location ?? .zero
    let mainID = CGMainDisplayID()

    // B first: the screen the other parts use
    report.line("")
    report.line("B. A PC's screen with several resolutions")
    let pc = VirtualDisplayManager()
    let sizes = ScreenPlan.resolutions(automatic: ScreenSize(width: 1536, height: 864), pixelsWide: 1920, pixelsHigh: 1080)
    let identity = VirtualDisplayManager.Identity(name: "Full Screen Bench", product: 0xEDC7, serial: ScreenPlan.serial(deviceId: "fullscreen-bench"))
    var ready: Bool?
    guard pc.createDisplay(width: 1536, height: 864, refreshHz: 60, identity: identity, sizes: sizes) else {
        report.line("  NOT MADE"); exit(1)
    }
    pc.whenActive { ready = $0 }
    _ = waitFor(6) { ready != nil }
    let id = pc.virtualDisplayID
    pump(1.0)
    report.line("  asked for: \(sizes.map(\.text).joined(separator: ", "))")
    report.line("  made: \(describe(id))")
    let modes = (CGDisplayCopyAllDisplayModes(id, nil) as? [CGDisplayMode]) ?? []
    report.line("  macOS lists: " + modes.map { "\($0.width)×\($0.height)" + ($0.pixelWidth != $0.width ? " (\($0.pixelWidth) px)" : "") + "@\(Int($0.refreshRate))" }.joined(separator: ", "))
    _ = takeReconfigurations()
    for size in [ScreenSize(width: 1920, height: 1080), ScreenSize(width: 2560, height: 1440), ScreenSize(width: 1536, height: 864)] {
        let start = CACurrentMediaTime()
        let ok = pc.setSize(size)
        let ms = (CACurrentMediaTime() - start) * 1000
        let at = VirtualDisplayManager.size(of: id)
        pump(0.6)
        report.line("  → \(size.text): \(ok ? "yes" : "NO"), \(f(ms, 0)) ms; right after: \(at?.text ?? "?"), bounds "
                    + "\(Int(CGDisplayBounds(id).width))×\(Int(CGDisplayBounds(id).height)); changes: \(takeReconfigurations())")
    }

    // A: the Dock
    let onPC = dockSection(on: id, what: "The Dock over a full-screen app on a PC's screen", short: "pc")
    let onMac = dockSection(on: mainID, what: "The Dock over a full-screen app on this Mac's own screen", short: "mac", only: 5)
    CGWarpMouseCursorPosition(saved)
    pump(0.5)

    // C: System Settings' mirroring
    report.line("")
    report.line("C. A PC's screen mirroring this Mac's (System Settings → Displays)")
    _ = pc.setSize(ScreenSize(width: 1920, height: 1080))
    pump(0.6)
    if let (stream, watch) = startWatch(id, width: 1920, height: 1080) {
        pump(1.0)
        report.line("  before: \(watch.take(saveAs: "mirror-before"))")
        _ = takeReconfigurations()
        var config: CGDisplayConfigRef?
        if CGBeginDisplayConfiguration(&config) == .success, let config {
            CGConfigureDisplayMirrorOfDisplay(config, id, mainID)
            let result = CGCompleteDisplayConfiguration(config, .forAppOnly)
            pump(1.5)
            report.line("  mirrored (result \(result.rawValue)); changes: \(takeReconfigurations())")
            report.line("    PC's screen: \(mirrorFacts(id))")
            report.line("    this Mac's:  \(mirrorFacts(mainID))")
            report.line("  the capture that ran already: \(watch.take(saveAs: "mirror-running"))")
            for i in 0..<30 {   // something moves on this Mac's screen
                CGWarpMouseCursorPosition(CGPoint(x: 300 + i * 5, y: 300))
                pump(0.03)
            }
            report.line("  … a second later: \(watch.take(saveAs: "mirror-running-2"))")
            var stopped = false
            stream.stopCapture { _ in DispatchQueue.main.async { stopped = true } }
            _ = waitFor(3) { stopped }
            report.line("  a new capture of the PC's screen:")
            if let (again, w2) = startWatch(id, width: 1920, height: 1080) {
                pump(1.0)
                report.line("    \(w2.take(saveAs: "mirror-new"))")
                again.stopCapture { _ in }
                pump(0.5)
            } else { report.line("    not possible") }
            report.line("  a new capture of this Mac's screen:")
            let own = CGDisplayBounds(mainID)
            if let (mac, w3) = startWatch(mainID, width: Int(own.width), height: Int(own.height)) {
                pump(1.0)
                report.line("    \(w3.take(saveAs: "mirror-mac"))")
                mac.stopCapture { _ in }
                pump(0.5)
            } else { report.line("    not possible") }
        }
        var undo: CGDisplayConfigRef?
        if CGBeginDisplayConfiguration(&undo) == .success, let undo {
            CGConfigureDisplayMirrorOfDisplay(undo, id, kCGNullDirectDisplay)
            CGCompleteDisplayConfiguration(undo, .forAppOnly)
        }
        pump(1.0)
        report.line("  mirroring off; changes: \(takeReconfigurations()); PC's screen: \(mirrorFacts(id))")
    } else {
        report.line("  the PC's screen could not be captured")
    }

    CGWarpMouseCursorPosition(saved)
    pc.destroyDisplay()
    _ = waitFor(3) { !activeDisplays().contains(id) }
    pump(1.0)
    report.line("")
    report.line("Displays after: \(activeDisplays().count); the Dock is on \(dockDisplay().map(describe) ?? "no screen")")
    report.line("Dock on the PC's screen: \(onPC.isEmpty ? "NOTHING WORKED" : onPC.joined(separator: " | "))")
    report.line("Dock on this Mac's screen: \(onMac.isEmpty ? "NOTHING WORKED" : onMac.joined(separator: " | "))")
    report.line("DONE")
    exit(0)
}

// ── dockhold: which motion at the bottom edge brings the Dock from this Mac's screen ──

/// A fresh PC's screen for each try (the Dock goes back to this Mac's screen when it goes)
func runDockHold() {
    startAppKit()
    report.line("screens-bench dockhold — \(stamp()) — \(machineLine())")
    guard AXIsProcessTrusted() else { report.line("NEEDS Accessibility for \"Screens Bench\""); exit(2) }
    let saved = CGEvent(source: nil)?.location ?? .zero
    let source = CGEventSource(stateID: .combinedSessionState)
    func move(_ p: CGPoint, dx: Int64, dy: Int64) {
        CGWarpMouseCursorPosition(p)
        CGAssociateMouseAndMouseCursorPosition(1)
        post(.mouseMoved, at: p, dx: dx, dy: dy, source: source, tap: .cghidEventTap)
    }
    typealias Try = (name: String, run: (CGRect, CGDirectDisplayID) -> Void)
    let tries: [Try] = [
        ("yesterday's bench: +1 pt a frame, a jump back every 120 pt, 1.5 s", { b, _ in
            var x = b.midX
            for _ in 0..<90 { x += 1; if x > b.midX + 60 { x = b.midX - 60 }; move(CGPoint(x: x, y: b.maxY - 1), dx: 1, dy: 0); pump(1.0 / 60) }
        }),
        ("the app: the PC's pointer to the bottom, then it rests (EdgeHold)", { b, id in
            let injector = InputInjector()
            injector.displayID = id
            for i in 0...12 {
                var p = InputEventPayload()
                p.eventType = InputEventType.mouseMove.rawValue
                p.x = 0.5
                p.y = 0.5 + 0.5 * Float(i) / 12
                injector.processEvent(p)
                pump(1.0 / 60)
            }
            pump(2.4)
        }),
        ("the app: the PC pushes on at the bottom, 120 a second for 1.5 s (1.1.1: its taskbar over its window)", { _, id in
            let injector = InputInjector()
            injector.displayID = id
            for i in 0..<180 {
                var p = InputEventPayload()
                p.eventType = InputEventType.mouseMove.rawValue
                p.x = 0.5
                p.y = i < 6 ? 0.9 + 0.02 * Float(i) : 1.0
                p.scrollDeltaY = i < 6 ? 0 : 3   // beyond the bottom: what a PC sends for a push
                injector.processEvent(p)
                pump(1.0 / 120)
            }
            pump(1.0)
        }),
        ("a steady glide of 2 pt a frame, one way, 1.5 s", { b, _ in
            for i in 0..<90 { move(CGPoint(x: b.midX - 90 + CGFloat(2 * i), y: b.maxY - 1), dx: 2, dy: 0); pump(1.0 / 60) }
        }),
        ("+1 pt a frame and a push down of 8, 1.5 s", { b, _ in
            for i in 0..<90 { move(CGPoint(x: b.midX + CGFloat(i % 60), y: b.maxY - 1), dx: 1, dy: 8); pump(1.0 / 60) }
        }),
        ("a wiggle of 1 pt and a push down of 8, 1.5 s", { b, _ in
            for i in 0..<90 { move(CGPoint(x: b.midX + CGFloat(i % 2), y: b.maxY - 1), dx: i % 2 == 0 ? 1 : -1, dy: 8); pump(1.0 / 60) }
        }),
    ]
    var worked: [String] = []
    for (index, attempt) in tries.enumerated() {
        let pc = VirtualDisplayManager()
        let identity = VirtualDisplayManager.Identity(name: "Dock Hold Bench", product: 0xEDC8,
                                                      serial: ScreenPlan.serial(deviceId: "dockhold-bench-\(index)"))
        var listed: Bool?
        guard pc.createDisplay(width: 1280, height: 720, refreshHz: 60, identity: identity) else { report.line("no screen"); exit(1) }
        pc.whenActive { listed = $0 }
        _ = waitFor(6) { listed != nil }
        let id = pc.virtualDisplayID
        pump(1.5)
        let b = CGDisplayBounds(id)
        let before = dockDisplay()
        attempt.run(b, id)
        pump(1.0)
        let after = dockDisplay()
        let moved = after == id
        report.line("\(index + 1). \(attempt.name): the Dock " + (moved ? "CAME (to the PC's screen)" : "stayed on "
                    + (after.map { $0 == CGMainDisplayID() ? "this Mac's screen" : "display \($0)" } ?? "no screen"))
                    + (before == id ? " (it was there already)" : ""))
        if moved { worked.append(attempt.name) }
        CGWarpMouseCursorPosition(saved)
        pc.destroyDisplay()
        _ = waitFor(3) { !activeDisplays().contains(id) }
        pump(1.5)
    }
    CGWarpMouseCursorPosition(saved)
    report.line("Worked: " + (worked.isEmpty ? "NOTHING" : worked.joined(separator: " | ")))
    report.line("DONE")
    exit(0)
}
