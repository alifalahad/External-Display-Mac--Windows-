// =============================================================================
// ControlHandover.swift — The pointer and the keyboard focus follow control
// =============================================================================
// SCREENS.md S3: when another PC takes this Mac's mouse and keyboard, the
// pointer moves to the middle of that PC's screen, and the keyboard focus to
// the front window on it: its app comes to the front and the window is raised
// (Accessibility API, the permission the app already has for the PCs' input).
// Without the permission only the pointer moves. Typing on the new PC then
// goes to the window in front of it, not to the one the other PC used.
// =============================================================================

import AppKit
import ApplicationServices
import CoreGraphics

enum ControlHandover {

    /// A window as the window server lists it, front to back (tested without AppKit)
    struct WindowInfo: Equatable {
        let pid: pid_t
        let bounds: CGRect      // global points, y down
        let layer: Int
        let alpha: Double
    }

    /// The middle of a display (global points, y down), on the point grid
    static func middle(of bounds: CGRect) -> CGPoint {
        CGPoint(x: bounds.midX.rounded(.down), y: bounds.midY.rounded(.down))
    }

    /// The front normal window whose middle is on the display (the list front
    /// to back, as CGWindowListCopyWindowInfo gives it). Small or invisible
    /// windows (helpers, status items, overlays) do not count.
    static func frontWindow(_ windows: [WindowInfo], on display: CGRect) -> WindowInfo? {
        windows.first {
            $0.layer == 0 && $0.alpha > 0.01 && $0.bounds.width >= 80 && $0.bounds.height >= 60
                && display.contains(CGPoint(x: $0.bounds.midX, y: $0.bounds.midY))
        }
    }

    /// The pointer to the middle of the display. Main thread.
    static func movePointer(toMiddleOf display: CGDirectDisplayID) {
        let bounds = CGDisplayBounds(display)
        guard display != 0, !bounds.isEmpty else { return }
        CGWarpMouseCursorPosition(middle(of: bounds))
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    /// The windows on screen now, front to back
    static func windowsOnScreen() -> [WindowInfo] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        return list.compactMap { info in
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let layer = info[kCGWindowLayer as String] as? Int,
                  let boundsInfo = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsInfo) else { return nil }
            let alpha = (info[kCGWindowAlpha as String] as? Double) ?? 1
            return WindowInfo(pid: pid, bounds: bounds, layer: layer, alpha: alpha)
        }
    }

    /// The front window on the display gets the keyboard focus. Returns its
    /// app's name; nil when no window is there or the permission is missing.
    /// May wait up to about a second for an app that does not answer: call it
    /// off the main thread.
    @discardableResult
    static func focusFrontWindow(on display: CGDirectDisplayID) -> String? {
        let bounds = CGDisplayBounds(display)
        guard display != 0, !bounds.isEmpty, AXIsProcessTrusted(),
              let front = frontWindow(windowsOnScreen(), on: bounds) else { return nil }
        let app = AXUIElementCreateApplication(front.pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        // Its window first: raised, and the app's main window
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
           let windows = value as? [AXUIElement],
           let window = windows.first(where: { WindowRescuer.frame(of: $0).map { WindowRescuer.same($0, front.bounds) } ?? false }) {
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        }
        // Then the app to the front: the window takes the keyboard
        if AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue) != .success {
            DispatchQueue.main.async { activate(front.pid) }
        }
        return NSRunningApplication(processIdentifier: front.pid)?.localizedName ?? "process \(front.pid)"
    }

    /// When Accessibility could not bring the app to the front
    private static func activate(_ pid: pid_t) {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return }
        if #available(macOS 14, *) {
            app.activate()
        } else {
            app.activate(options: [.activateIgnoringOtherApps])
        }
    }
}
