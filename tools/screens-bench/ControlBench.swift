// =============================================================================
// ControlBench.swift — screens-bench control: the pointer, the keyboard focus
// and typing follow control (SCREENS.md S3), on this Mac's real displays
// =============================================================================
// The loopback test checks who has control over the network; this checks what
// the app then does on the Mac, with the app's own code compiled in
// (ControlHandover, InputInjector, WindowRescuer, VirtualDisplayManager):
//   1. two PCs' screens (virtual displays, as the app makes them);
//   2. on each, a window of a helper app (this program as `window-host`, a
//      process of its own, so focus has to move between apps);
//   3. the pointer to the middle of each screen;
//   4. the keyboard focus to the front window on each screen;
//   5. typing (the app's InputInjector) lands in the focused window only —
//      typed only after checking that a helper window has the focus, never
//      into another app;
//   6. keys and buttons still held are let go when control moves;
//   7. a click from a PC focuses the window under it on that PC's screen;
//   8. a screen that goes: its windows come back to the Mac's screen.
// Needs Accessibility for "Screens Bench" (System Settings → Privacy &
// Security → Accessibility): run it through tools/screens-bench.sh, which
// starts it as an app. Takes about 15 seconds; do not use the Mac meanwhile.
// =============================================================================

import AppKit
import ApplicationServices
import CoreGraphics
import Carbon.HIToolbox

// ── The helper app: one window with a text field ────────────────────────────

/// `window-host X Y W H TITLE`: a window at that place (global display
/// points, y down) whose text field has the keyboard. Prints "ready <pid>",
/// then "text <contents>" when the text changes and "active yes|no" when the
/// app comes to the front or leaves it. Quits when its input closes.
func runWindowHost(_ args: [String]) {
    guard args.count >= 5, let x = Double(args[0]), let y = Double(args[1]), let w = Double(args[2]),
          let h = Double(args[3]) else { exit(1) }
    let title = args[4...].joined(separator: " ")
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    NSApp.finishLaunching()
    let primary = NSScreen.screens.first { $0.frame.origin == .zero } ?? NSScreen.screens[0]
    let cocoa = NSRect(x: x, y: primary.frame.height - y - h, width: w, height: h)
    let window = NSWindow(contentRect: cocoa, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.title = title
    window.isReleasedWhenClosed = false
    window.setFrame(cocoa, display: true)
    let field = NSTextField(frame: NSRect(x: 20, y: 20, width: w - 40, height: 28))
    field.font = .systemFont(ofSize: 18)
    window.contentView?.addSubview(field)
    window.orderFrontRegardless()
    window.makeFirstResponder(field)
    print("ready \(getpid())")
    var lastText = "", lastActive: Bool?
    Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { _ in
        if field.stringValue != lastText {
            lastText = field.stringValue
            print("text \(lastText)")
        }
        if NSApp.isActive != lastActive {
            lastActive = NSApp.isActive
            if NSApp.isActive { window.makeFirstResponder(field) }
            print("active \(NSApp.isActive ? "yes" : "no")")
        }
    }
    FileHandle.standardInput.readabilityHandler = { handle in
        if handle.availableData.isEmpty { exit(0) }
    }
    NSApp.run()
}

/// The bench's side of a helper app
final class WindowHost {
    let process = Process()
    private let input = Pipe(), output = Pipe()
    private let lock = NSLock()
    private var _pid: pid_t = 0
    private var _text = ""
    private var _active = false
    private var buffer = ""

    var pid: pid_t { lock.lock(); defer { lock.unlock() }; return _pid }
    var text: String { lock.lock(); defer { lock.unlock() }; return _text }
    var active: Bool { lock.lock(); defer { lock.unlock() }; return _active }

    init?(rect: CGRect, title: String) {
        process.executableURL = URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0])
        process.arguments = ["window-host", "\(Int(rect.minX))", "\(Int(rect.minY))", "\(Int(rect.width))",
                             "\(Int(rect.height))", title]
        process.standardInput = input
        process.standardOutput = output
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self, !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
            self.lock.lock()
            self.buffer += chunk
            while let newline = self.buffer.firstIndex(of: "\n") {
                let line = String(self.buffer[..<newline])
                self.buffer.removeSubrange(...newline)
                if line.hasPrefix("ready ") { self._pid = pid_t(line.dropFirst(6)) ?? 0 }
                else if line.hasPrefix("text ") { self._text = String(line.dropFirst(5)) }
                else if line == "text" { self._text = "" }
                else if line.hasPrefix("active ") { self._active = line.hasSuffix("yes") }
            }
            self.lock.unlock()
        }
        do { try process.run() } catch { return nil }
    }

    func stop() {
        try? input.fileHandleForWriting.close()
        process.terminate()
    }
}

// ── Helpers ─────────────────────────────────────────────────────────────────

/// The frame of the process's first on-screen window (global points, y down)
func windowBounds(of pid: pid_t) -> CGRect? {
    ControlHandover.windowsOnScreen().first { $0.pid == pid && $0.layer == 0 }?.bounds
}

func frontmostPid() -> pid_t { NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0 }

func pointerLocation() -> CGPoint { CGEvent(source: nil)?.location ?? .zero }

func ms(since start: Double) -> String { f((CACurrentMediaTime() - start) * 1000, 0) + " ms" }

/// An injector for one PC's screen, as ScreenStream sets it up
func injector(for display: CGDirectDisplayID) -> InputInjector {
    let injector = InputInjector()
    let bounds = CGDisplayBounds(display)
    injector.displayID = display
    injector.displayWidth = bounds.width
    injector.displayHeight = bounds.height
    injector.displayOriginX = bounds.minX
    injector.displayOriginY = bounds.minY
    return injector
}

func key(_ injector: InputInjector, _ vk: UInt16, down: Bool) {
    var event = InputEventPayload()
    event.eventType = (down ? InputEventType.keyDown : .keyUp).rawValue
    event.keyCode = vk
    injector.processEvent(event)
}

func mouse(_ injector: InputInjector, _ type: InputEventType, at point: CGPoint, on display: CGDirectDisplayID) {
    let bounds = CGDisplayBounds(display)
    var event = InputEventPayload()
    event.eventType = type.rawValue
    event.x = Float((point.x - bounds.minX) / max(bounds.width - 1, 1))
    event.y = Float((point.y - bounds.minY) / max(bounds.height - 1, 1))
    injector.processEvent(event)
}

// ── The run ─────────────────────────────────────────────────────────────────

func runControl() {
    startAppKit()
    report.line("screens-bench control — \(stamp()) — \(machineLine())")
    report.line("SCREENS.md S3 on this Mac's displays: the pointer, the keyboard focus and typing follow control")
    report.line("(the app's ControlHandover, InputInjector, WindowRescuer and VirtualDisplayManager).")
    report.line("")
    if !AXIsProcessTrusted() {
        // macOS asks once; the test starts by itself 5 s after it is allowed
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        AXIsProcessTrustedWithOptions(options)
        FileHandle.standardError.write(Data("Waiting up to 10 minutes for Accessibility (System Settings → Privacy & Security → Accessibility → Screens Bench)\n".utf8))
        guard waitFor(600, { AXIsProcessTrusted() }) else {
            report.line("NEEDS ACCESSIBILITY: System Settings → Privacy & Security → Accessibility → turn on")
            report.line("\"Screens Bench\", then run the same command again.")
            exit(2)
        }
        report.line("Accessibility allowed: starting in 5 s")
        pump(5)
    }
    let savedPointer = pointerLocation()
    let savedFront = NSWorkspace.shared.frontmostApplication
    var failures = 0
    func check(_ ok: Bool, _ text: String) {
        report.line((ok ? "  ok    " : "  FAIL  ") + text)
        if !ok { failures += 1 }
    }

    // 1. Two PCs' screens
    report.line("1. Two PCs' screens (the app's VirtualDisplayManager)")
    let pcA = VirtualDisplayManager(), pcB = VirtualDisplayManager()
    func identity(_ device: String, _ name: String) -> VirtualDisplayManager.Identity {
        VirtualDisplayManager.Identity(name: name, product: 0xEDC3, serial: ScreenPlan.serial(deviceId: device))
    }
    var listedA: Bool?, listedB: Bool?
    let madeA = pcA.createDisplay(width: 1280, height: 720, refreshHz: 60, identity: identity("control-bench-a", "Control Bench PC A"))
    let madeB = pcB.createDisplay(width: 1440, height: 900, refreshHz: 60, identity: identity("control-bench-b", "Control Bench PC B"))
    pcA.whenActive { listedA = $0 }
    pcB.whenActive { listedB = $0 }
    _ = waitFor(6) { listedA != nil && listedB != nil }
    let displayA = pcA.virtualDisplayID, displayB = pcB.virtualDisplayID
    check(madeA && listedA == true && madeB && listedB == true,
          "PC A's screen \(describe(displayA)); PC B's \(describe(displayB))")
    guard madeA && listedA == true && madeB && listedB == true else {
        pcA.destroyDisplay(); pcB.destroyDisplay()
        report.line("Stopped: no screens."); exit(1)
    }
    pump(1.0)   // macOS settles the arrangement

    // 2. A window of a helper app on each
    report.line("2. A window on each screen, each of its own app")
    let boundsA = CGDisplayBounds(displayA), boundsB = CGDisplayBounds(displayB)
    let hostA = WindowHost(rect: CGRect(x: boundsA.minX + 120, y: boundsA.minY + 120, width: 560, height: 220), title: "Bench window on PC A")
    let hostB = WindowHost(rect: CGRect(x: boundsB.minX + 160, y: boundsB.minY + 160, width: 560, height: 220), title: "Bench window on PC B")
    var hosts: [WindowHost] = [hostA, hostB].compactMap { $0 }
    func cleanUp() {
        hosts.forEach { $0.stop() }
        hosts = []
        pcA.destroyDisplay()
        pcB.destroyDisplay()
        _ = waitFor(3) { !activeDisplays().contains(displayA) && !activeDisplays().contains(displayB) }
        CGWarpMouseCursorPosition(savedPointer)
        if let savedFront {
            if #available(macOS 14, *) { savedFront.activate() } else { savedFront.activate(options: []) }
        }
    }
    guard let hostA, let hostB,
          waitFor(8, { hostA.pid != 0 && hostB.pid != 0 && windowBounds(of: hostA.pid) != nil && windowBounds(of: hostB.pid) != nil }) else {
        check(false, "the helper windows did not appear")
        cleanUp(); exit(1)
    }
    let windowA = windowBounds(of: hostA.pid)!, windowB = windowBounds(of: hostB.pid)!
    check(boundsA.contains(CGPoint(x: windowA.midX, y: windowA.midY)) && boundsB.contains(CGPoint(x: windowB.midX, y: windowB.midY)),
          "helper A (pid \(hostA.pid)) on PC A's screen at \(Int(windowA.minX)),\(Int(windowA.minY)); "
          + "helper B (pid \(hostB.pid)) on PC B's at \(Int(windowB.minX)),\(Int(windowB.minY))")

    // 3. The pointer
    report.line("3. The pointer to the middle of the screen of the PC that takes control")
    for (name, display) in [("B", displayB), ("A", displayA)] {
        ControlHandover.movePointer(toMiddleOf: display)
        let want = ControlHandover.middle(of: CGDisplayBounds(display))
        var now = pointerLocation()
        _ = waitFor(0.5) { now = pointerLocation(); return abs(now.x - want.x) <= 1 && abs(now.y - want.y) <= 1 }
        check(abs(now.x - want.x) <= 1 && abs(now.y - want.y) <= 1,
              "control to PC \(name): pointer at \(Int(now.x)),\(Int(now.y)) (the middle: \(Int(want.x)),\(Int(want.y)))")
    }

    // 4. The keyboard focus
    report.line("4. The keyboard focus to the front window on that PC's screen")
    func focus(_ name: String, _ display: CGDirectDisplayID, _ host: WindowHost) -> Bool {
        let start = CACurrentMediaTime()
        var app: String?
        DispatchQueue.global().async { app = ControlHandover.focusFrontWindow(on: display) ?? "nothing" }   // off the main thread, as the app
        let ok = waitFor(3) { frontmostPid() == host.pid && host.active }
        check(ok, "control to PC \(name): " + (ok ? "its window in front, its app active after \(ms(since: start))"
                                                   : "front: pid \(frontmostPid()), ControlHandover said \(app ?? "–")"))
        return ok
    }
    let focusedB = focus("B", displayB, hostB)
    let focusedA = focus("A", displayA, hostA)

    // 5. Typing lands in the focused window only
    report.line("5. Typing from the PC that has control lands in the window that has the focus")
    let injectorA = injector(for: displayA), injectorB = injector(for: displayB)
    /// Windows VK codes, each typed only while the helper still has the focus
    func type(_ vks: [UInt16], with injector: InputInjector, into host: WindowHost) -> Bool {
        for vk in vks {
            guard frontmostPid() == host.pid else { return false }   // never into another app
            key(injector, vk, down: true)
            key(injector, vk, down: false)
            pump(0.03)
        }
        return true
    }
    if focusedB && focusedA && focus("B", displayB, hostB) {
        let typedB = type([0x42, 0x31], with: injectorB, into: hostB)   // "b1"
        let landedB = typedB && waitFor(2) { hostB.text == "b1" }
        check(landedB && hostA.text.isEmpty, "PC B types \"b1\": B's window has \"\(hostB.text)\", A's \"\(hostA.text)\"")
        if focus("A", displayA, hostA) {
            let typedA = type([0x41, 0x32], with: injectorA, into: hostA)   // "a2"
            let landedA = typedA && waitFor(2) { hostA.text == "a2" }
            check(landedA && hostB.text == "b1", "control to A, A types \"a2\": A's window has \"\(hostA.text)\", B's \"\(hostB.text)\"")
        }
    } else {
        check(false, "not typed: the focus did not move (nothing is typed into another app)")
    }

    // 6. Held keys and buttons are let go when control moves
    report.line("6. What the PC that had control still holds is let go")
    if frontmostPid() == hostA.pid {
        let field = CGPoint(x: windowA.minX + 120, y: windowA.maxY - 40)   // inside A's text field
        mouse(injectorA, .mouseDown, at: field, on: displayA)
        key(injectorA, 0x5A, down: true)   // Z, held
        pump(0.1)
        let heldButton = CGEventSource.buttonState(.combinedSessionState, button: .left)
        let heldKey = CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(kVK_ANSI_Z))
        let released = injectorA.releaseAll()
        pump(0.1)
        let button = CGEventSource.buttonState(.combinedSessionState, button: .left)
        let keyDown = CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(kVK_ANSI_Z))
        check(released == 2 && !button && !keyDown,
              "A held the left button and Z (seen held: \(heldButton) / \(heldKey)): \(released) let go; "
              + "after: button \(button ? "HELD" : "up"), Z \(keyDown ? "HELD" : "up")")
    } else {
        check(false, "not tried: A's window does not have the focus")
    }

    // 7. A click focuses the window under it, on that PC's screen
    report.line("7. A click from PC B lands on PC B's screen and focuses the window there")
    if frontmostPid() == hostA.pid {
        let field = CGPoint(x: windowB.minX + 120, y: windowB.maxY - 40)
        let start = CACurrentMediaTime()
        mouse(injectorB, .mouseDown, at: field, on: displayB)
        mouse(injectorB, .mouseUp, at: field, on: displayB)
        let ok = waitFor(2) { frontmostPid() == hostB.pid }
        let at = pointerLocation()
        check(ok, "clicked at \(Int(field.x)),\(Int(field.y)) (pointer \(Int(at.x)),\(Int(at.y))): "
              + (ok ? "B's window in front after \(ms(since: start))" : "front: pid \(frontmostPid())"))
    } else {
        check(false, "not tried: A's window does not have the focus")
    }

    // 8. A screen that goes: its windows come back to the Mac's screen
    report.line("8. PC B leaves: its windows come back to this Mac's screen (WindowRescuer)")
    let mainBounds = CGDisplayBounds(CGMainDisplayID())
    let moved = WindowRescuer.moveWindows(off: displayB, to: CGMainDisplayID())
    pump(0.3)
    pcB.destroyDisplay()
    let gone = waitFor(3) { !activeDisplays().contains(displayB) }
    pump(0.5)
    let after = windowBounds(of: hostB.pid)
    check(moved == 1 && gone && after.map { mainBounds.contains(CGPoint(x: $0.midX, y: $0.midY)) } == true,
          "\(moved) window moved; the screen " + (gone ? "gone" : "STILL THERE") + "; B's window "
          + (after.map { "on screen at \(Int($0.minX)),\(Int($0.minY)), " + displayName(holding: $0) } ?? "NOT ON SCREEN"))

    let warnings = BenchLog.take()
    if !warnings.isEmpty { report.line(""); warnings.forEach { report.line("app log: " + $0) } }
    cleanUp()
    report.line("")
    report.line(failures == 0 ? "PASSED" : "FAILED (\(failures))")
    exit(failures == 0 ? 0 : 1)
}
