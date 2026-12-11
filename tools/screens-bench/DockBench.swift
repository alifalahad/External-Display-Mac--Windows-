// =============================================================================
// DockBench.swift — does the Dock come to a PC's screen? (screens-bench dock)
// =============================================================================
// macOS moves the Dock to another display when the pointer keeps pushing
// against that display's bottom edge (with "Displays have separate Spaces").
// Moves the app makes for a PC are posted at the place the pointer should be:
// at the edge they do not push. This tries, at the bottom of a temporary PC
// screen: moves as the app posts them, then the same moves carrying a
// downward delta (what a mouse pushed against the edge reports), and beyond
// the edge. Where the Dock is: the screen whose usable area leaves room for
// it. The pointer moves; the temporary screen goes at the end (and the Dock
// comes back with it). About 10 s. Needs Accessibility for "Screens Bench".
// =============================================================================

import AppKit
import ApplicationServices
import CoreGraphics

/// The display that shows the Dock (its usable area leaves room for it), nil when hidden
func dockDisplay() -> CGDirectDisplayID? {
    for screen in NSScreen.screens {
        let f = screen.frame, v = screen.visibleFrame
        let inset = max(v.minY - f.minY, v.minX - f.minX, f.maxX - v.maxX)
        if inset > 20 {
            return (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        }
    }
    return nil
}

func runDock() {
    startAppKit()
    report.line("screens-bench dock — \(stamp()) — \(machineLine())")
    guard AXIsProcessTrusted() else {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        AXIsProcessTrustedWithOptions(options)
        report.line("NEEDS ACCESSIBILITY: System Settings → Privacy & Security → Accessibility → turn on")
        report.line("\"Screens Bench\", then run the same command again.")
        exit(2)
    }
    let spaces = UserDefaults(suiteName: "com.apple.spaces")?.object(forKey: "spans-displays") as? Bool
    report.line("Displays have separate Spaces: \(spaces == true ? "no (the Dock stays on the main display)" : "yes")")
    let pc = VirtualDisplayManager()
    let identity = VirtualDisplayManager.Identity(name: "Dock Bench", product: 0xEDC6, serial: ScreenPlan.serial(deviceId: "dock-bench"))
    var listed: Bool?
    let made = pc.createDisplay(width: 1280, height: 720, refreshHz: 60, identity: identity)
    pc.whenActive { listed = $0 }
    _ = waitFor(6) { listed != nil }
    let id = pc.virtualDisplayID
    guard made && listed == true else { report.line("FAILED: no screen"); exit(1) }
    pump(1.5)
    let saved = CGEvent(source: nil)?.location ?? .zero
    let b = CGDisplayBounds(id)
    report.line("PC's screen \(describe(id)); the Dock is on \(dockDisplay().map(describe) ?? "no screen (hidden)")")
    let source = CGEventSource(stateID: .combinedSessionState)
    /// Moves at the bottom edge for `seconds` at 60 Hz; true when the Dock is on the PC's screen after
    func push(_ name: String, seconds: Double, y: CGFloat, deltaY: Int64, warp: Bool) -> Bool {
        let end = Date(timeIntervalSinceNow: seconds)
        var x = b.midX
        while Date() < end {
            x += 1   // small horizontal moves, as a hand does
            if x > b.midX + 60 { x = b.midX - 60 }
            let point = CGPoint(x: x, y: y)
            if warp {
                CGWarpMouseCursorPosition(point)
                CGAssociateMouseAndMouseCursorPosition(1)
            }
            if let event = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point,
                                   mouseButton: .left) {
                event.setIntegerValueField(.mouseEventDeltaY, value: deltaY)
                event.setIntegerValueField(.mouseEventDeltaX, value: 1)
                event.post(tap: .cghidEventTap)
            }
            pump(1.0 / 60)
        }
        pump(1.0)
        let at = dockDisplay()
        report.line("  \(name): the Dock is on \(at.map(describe) ?? "no screen")\(at == id ? "  ← moved" : "")")
        return at == id
    }
    let edge = b.maxY - 1
    var worked: String?
    for (name, deltaY, y) in [("as the app posts them (no push)", Int64(0), edge),
                              ("with a downward push of 10", Int64(10), edge),
                              ("with a push of 40", Int64(40), edge),
                              ("push 10, positions below the edge", Int64(10), b.maxY + 10)] where worked == nil {
        if push(name, seconds: 1.5, y: y, deltaY: deltaY, warp: true) { worked = name }
    }
    if worked == nil, push("a push of 10 without warping", seconds: 1.5, y: edge, deltaY: 10, warp: false) {
        worked = "a push of 10 without warping"
    }
    CGWarpMouseCursorPosition(saved)
    pump(0.5)
    pc.destroyDisplay()
    _ = waitFor(3) { !activeDisplays().contains(id) }
    pump(1.0)
    report.line("After: the Dock is on \(dockDisplay().map(describe) ?? "no screen")")
    report.line(worked.map { "PASSED: \($0)" } ?? "FAILED: nothing moved the Dock to the PC's screen")
    exit(worked == nil ? 1 : 0)
}
