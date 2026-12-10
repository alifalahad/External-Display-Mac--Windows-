// =============================================================================
// HubBench.swift — screens-bench for SCREENS.md S5, on this Mac's real displays
// =============================================================================
//   peek      Screen Recording and Accessibility for "Screens Bench", without
//             asking for either (prints screen-recording=0|1 accessibility=0|1)
//   windows   "Move the front window to ‘PC B’" with the app's WindowMover: a
//             helper app's window goes from this Mac's screen to the middle of
//             a PC's screen, a window too large is made smaller, "the front
//             window" while this program is in front is the helper's, and back
//             to this Mac's screen. Needs Accessibility; about 10 s.
//   sleep     What this Mac's display going to sleep does to a PC's screen: a
//             virtual display with a page scrolling on it, captured as the app
//             does, while `pmset displaysleepnow` puts the displays to sleep for
//             15 s; then they are woken. Holds the app's assertion against idle
//             system sleep meanwhile (KeepAwake). Needs Screen Recording; the
//             Mac's screen goes dark for 15 s (no lock before the Mac's delay).
// Run them through tools/screens-bench.sh, which starts the bench as an app.
// =============================================================================

import AppKit
import ApplicationServices
import CoreGraphics
import ScreenCaptureKit

func runPeek() {
    print("screen-recording=\(CGPreflightScreenCaptureAccess() ? 1 : 0) accessibility=\(AXIsProcessTrusted() ? 1 : 0)")
}

// ── windows ─────────────────────────────────────────────────────────────────

func runWindows() {
    startAppKit()
    WindowMover.track()
    report.line("screens-bench windows — \(stamp()) — \(machineLine())")
    report.line("SCREENS.md S5 on this Mac's displays: the front window to a PC's screen (the app's WindowMover).")
    report.line("")
    guard AXIsProcessTrusted() else {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        AXIsProcessTrustedWithOptions(options)
        report.line("NEEDS ACCESSIBILITY: System Settings → Privacy & Security → Accessibility → turn on")
        report.line("\"Screens Bench\", then run the same command again.")
        exit(2)
    }
    let savedFront = NSWorkspace.shared.frontmostApplication
    var failures = 0
    func check(_ ok: Bool, _ text: String) {
        report.line((ok ? "  ok    " : "  FAIL  ") + text)
        if !ok { failures += 1 }
    }

    report.line("1. Two PCs' screens (the app's VirtualDisplayManager)")
    let pcA = VirtualDisplayManager(), pcB = VirtualDisplayManager()
    func identity(_ device: String, _ name: String) -> VirtualDisplayManager.Identity {
        VirtualDisplayManager.Identity(name: name, product: 0xEDC5, serial: ScreenPlan.serial(deviceId: device))
    }
    var listedA: Bool?, listedB: Bool?
    let madeA = pcA.createDisplay(width: 1280, height: 720, refreshHz: 60, identity: identity("hub-bench-a", "Hub Bench PC A"))
    let madeB = pcB.createDisplay(width: 1440, height: 900, refreshHz: 60, identity: identity("hub-bench-b", "Hub Bench PC B"))
    pcA.whenActive { listedA = $0 }
    pcB.whenActive { listedB = $0 }
    _ = waitFor(6) { listedA != nil && listedB != nil }
    let displayA = pcA.virtualDisplayID, displayB = pcB.virtualDisplayID
    check(madeA && listedA == true && madeB && listedB == true, "PC A's screen \(describe(displayA)); PC B's \(describe(displayB))")
    guard madeA && listedA == true && madeB && listedB == true else {
        pcA.destroyDisplay(); pcB.destroyDisplay()
        report.line("Stopped: no screens."); exit(1)
    }
    pump(1.0)

    report.line("2. A helper app's window on this Mac's screen, in front")
    let main = CGDisplayBounds(CGMainDisplayID())
    let small = WindowHost(rect: CGRect(x: main.minX + 80, y: main.minY + 120, width: 600, height: 260),
                           title: "Hub bench: a window to send")
    var hosts = [small].compactMap { $0 }
    func cleanUp() {
        hosts.forEach { $0.stop() }
        hosts = []
        pcA.destroyDisplay()
        pcB.destroyDisplay()
        _ = waitFor(3) { !activeDisplays().contains(displayA) && !activeDisplays().contains(displayB) }
        if let savedFront {
            if #available(macOS 14, *) { savedFront.activate() } else { savedFront.activate(options: []) }
        }
    }
    func bring(_ host: WindowHost) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: host.pid) else { return false }
        if #available(macOS 14, *) { app.activate() } else { app.activate(options: [.activateIgnoringOtherApps]) }
        return waitFor(3) { frontmostPid() == host.pid }
    }
    guard let small, waitFor(8, { small.pid != 0 && windowBounds(of: small.pid) != nil }), bring(small) else {
        check(false, "the helper window did not appear in front")
        cleanUp(); exit(1)
    }
    let before = windowBounds(of: small.pid)!
    check(main.contains(CGPoint(x: before.midX, y: before.midY)),
          "helper (pid \(small.pid)) in front, its window on this Mac's screen at \(Int(before.minX)),\(Int(before.minY))")

    /// In the middle of that screen (its centre within 4 points of the screen's: the window
    /// server's rectangle and Accessibility's differ by a few points between screens of other
    /// scales) and inside it
    func landed(_ host: WindowHost, on display: CGDirectDisplayID, size: CGSize) -> (Bool, String) {
        let bounds = WindowMover.usableBounds(of: display)   // without its menu bar (and the Dock)
        var frame = windowBounds(of: host.pid)
        _ = waitFor(2) {
            frame = windowBounds(of: host.pid)
            return frame.map { bounds.contains(CGPoint(x: $0.midX, y: $0.midY)) } == true
        }
        guard let frame else { return (false, "no window") }
        let want = WindowMover.place(size, on: bounds)
        let centred = abs(frame.midX - bounds.midX) <= 4 && abs(frame.midY - bounds.midY) <= 4
        let inside = bounds.insetBy(dx: -4, dy: -4).contains(frame)
        return (centred && inside, "at \(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))×\(Int(frame.height)) "
                + "(the middle: \(Int(want.minX)),\(Int(want.minY)) \(Int(want.width))×\(Int(want.height)))")
    }

    report.line("3. Move the front window to PC A's screen")
    var start = CACurrentMediaTime()
    var outcome = WindowMover.moveFrontWindow(to: displayA)
    var (ok, text) = landed(small, on: displayA, size: before.size)
    var movedIt = false
    if case .moved = outcome { movedIt = true }
    check(movedIt, "WindowMover: \(outcome) after \(ms(since: start))")
    check(ok, "the window is in the middle of PC A's screen, " + text)

    report.line("4. A window larger than PC B's screen is made smaller")
    let large = WindowHost(rect: CGRect(x: main.minX + 40, y: main.minY + 40, width: 1500, height: 1000),
                           title: "Hub bench: a large window")
    if let large { hosts.append(large) }
    if let large, waitFor(8, { large.pid != 0 && windowBounds(of: large.pid) != nil }), bring(large) {
        let bounds = WindowMover.usableBounds(of: displayB)
        start = CACurrentMediaTime()
        outcome = WindowMover.moveFrontWindow(to: displayB)
        let want = WindowMover.place(CGSize(width: 1500, height: 1000), on: bounds)
        (ok, text) = landed(large, on: displayB, size: CGSize(width: 1500, height: 1000))
        check(ok, "\(outcome) after \(ms(since: start)): 1500×1000 → \(Int(want.width))×\(Int(want.height)) on "
              + "PC B's screen (\(Int(bounds.width))×\(Int(bounds.height)) below its menu bar), " + text)
    } else {
        check(false, "the large helper window did not appear in front")
    }

    report.line("5. This program in front (its menu was clicked): the window of the app in front before goes")
    // As a click on its menu would: this program in front (Accessibility, as ControlHandover brings an app forward)
    AXUIElementSetAttributeValue(AXUIElementCreateApplication(getpid()), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    let usFront = waitFor(3) { frontmostPid() == getpid() }
    let other = WindowMover.frontApp()?.processIdentifier
    if usFront, let large {
        outcome = WindowMover.moveFrontWindow(to: displayA)
        (ok, text) = landed(large, on: displayA, size: CGSize(width: 1500, height: 1000))
        check(other == large.pid && ok, "front: this program; the front window is taken from pid \(other ?? 0) "
              + "(the large helper, \(large.pid)): \(outcome), " + text)
    } else {
        check(false, "this program did not come to the front (front: pid \(frontmostPid())), or no helper")
    }

    report.line("6. Back to this Mac's screen")
    if bring(small) {
        outcome = WindowMover.moveFrontWindow(to: CGMainDisplayID())
        (ok, text) = landed(small, on: CGMainDisplayID(), size: before.size)
        check(ok, "\(outcome): the window is in the middle of this Mac's screen, " + text)
    } else {
        check(false, "the small helper did not come to the front")
    }

    cleanUp()
    report.line("")
    report.line(failures == 0 ? "PASSED" : "FAILED (\(failures))")
    let warnings = BenchLog.take()
    if !warnings.isEmpty { report.line(""); warnings.forEach { report.line("app log: " + $0) } }
    exit(failures == 0 ? 0 : 1)
}

// ── sleep ───────────────────────────────────────────────────────────────────

/// What ScreenCaptureKit says when it stops a stream by itself
final class StopWatcher: NSObject, SCStreamDelegate {
    var stops: [String] = []
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        let text = "stopped by itself: \((error as NSError).domain) \((error as NSError).code) \(error.localizedDescription)"
        DispatchQueue.main.async { self.stops.append(text) }
    }
}

func runSleep(dark: Int) {
    startAppKit()
    report.line("screens-bench sleep — \(stamp()) — \(machineLine())")
    report.line("SCREENS.md S5: does a PC's screen keep its frames while this Mac's display sleeps, and after?")
    report.line("One virtual display, a page scrolling on it, captured as the app does; the app's assertion")
    report.line("against idle system sleep held; `pmset displaysleepnow` at 5 s, woken \(dark) s later; 8 s after")
    report.line("the wake, a capture that delivers nothing is started again (stop, start), as the app could.")
    report.line("")
    guard CGPreflightScreenCaptureAccess() else {
        _ = CGRequestScreenCaptureAccess()
        report.line("NO SCREEN RECORDING PERMISSION. Allow “Screens Bench” in System Settings → Privacy & Security →")
        report.line("Screen & System Audio Recording, then run the same command again.")
        exit(2)
    }
    let awake = KeepAwake()
    awake.apply(.init(system: true, display: false))
    let display = VirtualScreen(name: "Screens Bench sleep", width: 1280, height: 720, product: 0xEDC6, serial: 0x5C00_0900)
    guard display.create() else { report.line("the virtual display was not made"); exit(1) }
    pump(1.5)
    guard let image = grayImage(Page(width: 1280, height: 720 * 3)), let screen = screen(for: display.id) else {
        report.line("no page, or AppKit does not list the display"); _ = display.destroy(); exit(1)
    }
    let window = scrollingWindow(on: screen, image: image)
    pump(0.5)

    let watcher = StopWatcher()
    /// A capture of the display, started (nil: it did not start)
    func startCapture() -> CaptureScreen? {
        var content: SCShareableContent?
        var listed = false
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { c, _ in
            DispatchQueue.main.async { content = c; listed = true }
        }
        while !listed { pump(0.05) }
        guard let scDisplay = content?.displays.first(where: { $0.displayID == display.id }),
              let capture = try? CaptureScreen(index: 1, width: 1280, height: 720, fps: 60) else { return nil }
        let stream = SCStream(filter: SCContentFilter(display: scDisplay, excludingWindows: []),
                              configuration: streamConfiguration(width: 1280, height: 720, fps: 60), delegate: watcher)
        guard (try? stream.addStreamOutput(capture, type: .screen, sampleHandlerQueue: capture.queue)) != nil else { return nil }
        var started = false, failed = false
        stream.startCapture { error in DispatchQueue.main.async { failed = error != nil; started = true } }
        while !started { pump(0.05) }
        guard !failed else { return nil }
        capture.stream = stream
        return capture
    }
    guard var capture = startCapture() else { report.line("ScreenCaptureKit did not capture the display"); _ = display.destroy(); exit(1) }

    var events: [String] = []
    let center = NSWorkspace.shared.notificationCenter
    for (name, label) in [(NSWorkspace.screensDidSleepNotification, "displays asleep"),
                          (NSWorkspace.screensDidWakeNotification, "displays awake"),
                          (NSWorkspace.willSleepNotification, "MAC GOES TO SLEEP")] {
        center.addObserver(forName: name, object: nil, queue: .main) { _ in events.append(label) }
    }

    report.line("| Second | Phase | Frames | Idle | This Mac's display asleep | PC's screen asleep | Events |")
    report.line("|---|---|---|---|---|---|---|")
    var perPhase: [String: [Int]] = [:]
    let wake = 5 + dark, restartAt = wake + 8, end = wake + 20
    var framesSinceWake = 0
    let begin = Date()
    for second in 1...end {
        pump(max(0.01, begin.addingTimeInterval(Double(second)).timeIntervalSinceNow))
        if second == 5 { _ = shell("/usr/bin/pmset", ["displaysleepnow"]) }
        if second == wake { _ = shell("/usr/bin/caffeinate", ["-u", "-t", "1"]) }   // as a key press: the displays wake
        let s = capture.second()
        if second > wake { framesSinceWake += s.captured }
        var note = events.joined(separator: ", ")
        if !watcher.stops.isEmpty { note += (note.isEmpty ? "" : ", ") + watcher.stops.joined(separator: ", "); watcher.stops = [] }
        if second == restartAt && framesSinceWake == 0 {
            capture.stop()
            if let again = startCapture() {
                capture = again
                note += (note.isEmpty ? "" : ", ") + "nothing since the wake: capture started again"
            } else {
                note += (note.isEmpty ? "" : ", ") + "nothing since the wake: capture DID NOT start again"
            }
        }
        let phase = second <= 5 ? "before" : second <= wake ? "display asleep"
            : second <= restartAt ? "after the wake" : "after starting again"
        if second > 2 && second != 5 && second != 6 && second != wake && second != wake + 1 && second != restartAt + 1 {
            perPhase[phase, default: []].append(s.captured)
        }
        let mainAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0, pcAsleep = CGDisplayIsAsleep(display.id) != 0
        report.line("| \(second) | \(phase) | \(s.captured) | \(s.idle) | \(mainAsleep ? "yes" : "no") | "
                    + "\(pcAsleep ? "yes" : "no") | \(note) |")
        events = []
    }
    capture.stop()
    window.orderOut(nil)
    _ = display.destroy()
    awake.apply(.init())

    func avg(_ phase: String) -> Double { average(perPhase[phase]?.map(Double.init) ?? []) }
    report.line("")
    report.line("Frames a second: before \(f(avg("before"), 0)), while this Mac's display slept \(f(avg("display asleep"), 0)), "
                + "after the wake \(f(avg("after the wake"), 0)), after starting the capture again \(f(avg("after starting again"), 0)).")
    report.line(avg("display asleep") < avg("before") * 0.5
                ? "RESULT: the PC's screen gets no frames while this Mac's display sleeps — the app must keep it on."
                : "RESULT: the PC's screen keeps its frames while this Mac's display sleeps — it may sleep.")
    if avg("after the wake") < avg("before") * 0.5 {
        report.line(avg("after starting again") >= avg("before") * 0.5
                    ? "RESULT: after the wake the capture stays silent until it is started again — the app must restart it."
                    : "RESULT: after the wake the capture stays silent, also when started again.")
    }
    exit(0)
}
