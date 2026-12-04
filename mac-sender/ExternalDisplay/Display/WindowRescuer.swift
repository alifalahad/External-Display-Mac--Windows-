// =============================================================================
// WindowRescuer.swift — The windows of a screen that goes, back in view
// =============================================================================
// SCREENS.md S1: when a display goes, macOS moves its windows to the built-in
// display, but onto a Space that is not showing: they disappear from view.
// Before a PC's screen is removed for good (SCREENS.md S2), its windows are
// moved to this Mac's main display with the Accessibility API, the
// permission the app already has for the PC's mouse and keyboard. Without it
// nothing is moved, and macOS's own behaviour stays.
// =============================================================================

import Foundation
import ApplicationServices
import CoreGraphics

enum WindowRescuer {

    /// Where a window from the display `from` goes on `to`: the same relative
    /// place, kept inside `to` (top-left corners, global display coordinates)
    static func place(_ window: CGRect, from: CGRect, to: CGRect) -> CGPoint {
        guard from.width > 0, from.height > 0 else { return to.origin }
        var x = to.minX + (window.minX - from.minX) / from.width * to.width
        var y = to.minY + (window.minY - from.minY) / from.height * to.height
        x = min(max(x, to.minX), max(to.minX, to.maxX - window.width))
        y = min(max(y, to.minY), max(to.minY, to.maxY - window.height))
        return CGPoint(x: x.rounded(), y: y.rounded())
    }

    /// Moves every normal window whose middle is on `display` to `target`.
    /// Main thread, before the display goes. Returns how many were moved.
    @discardableResult
    static func moveWindows(off display: CGDirectDisplayID, to target: CGDirectDisplayID = CGMainDisplayID()) -> Int {
        guard display != 0, display != target else { return 0 }
        guard AXIsProcessTrusted() else {
            Log.info(.display, "Windows on display \(display) stay where macOS puts them (no Accessibility permission)")
            return 0
        }
        let from = CGDisplayBounds(display), to = CGDisplayBounds(target)
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return 0 }
        var onIt: [pid_t: [CGRect]] = [:]
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds),
                  from.contains(CGPoint(x: rect.midX, y: rect.midY)) else { continue }
            onIt[pid, default: []].append(rect)
        }
        var moved = 0
        for (pid, rects) in onIt {
            let app = AXUIElementCreateApplication(pid)
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
                  let windows = value as? [AXUIElement] else { continue }
            for window in windows {
                guard let frame = frame(of: window), rects.contains(where: { same($0, frame) }) else { continue }
                var point = place(frame, from: from, to: to)
                if let position = AXValueCreate(.cgPoint, &point),
                   AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position) == .success {
                    moved += 1
                }
            }
        }
        if moved > 0 { Log.info(.display, "Moved \(moved) window(s) from display \(display) to display \(target)") }
        return moved
    }

    /// An Accessibility window's frame (global points, y down), or nil
    static func frame(of window: AXUIElement) -> CGRect? {
        var positionValue: CFTypeRef?, sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &positionValue) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeValue) == .success,
              let positionValue, let sizeValue,
              CFGetTypeID(positionValue) == AXValueGetTypeID(), CFGetTypeID(sizeValue) == AXValueGetTypeID() else { return nil }
        var position = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &position),
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: position, size: size)
    }

    /// The window server's rectangle and Accessibility's, for the same window
    static func same(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 2 && abs(a.minY - b.minY) < 2 && abs(a.width - b.width) < 2 && abs(a.height - b.height) < 2
    }
}
