// =============================================================================
// WindowMover.swift — Send the front window to a PC's screen (SCREENS.md S5)
// =============================================================================
// "Move the front window to ‘PC B’" (the menu bar's External Display menu,
// the app's Screens menu, a screen's row in the window): the front window of
// the app you work in goes to the middle of that screen, made smaller first
// if it does not fit, then raised. Clicking this app's own window or menu
// makes this app the front one: "the front window" is then the one of the app
// that was in front before (`lastOtherApp`, kept up to date by `track()`).
// Through the Accessibility API, the permission the app already has for the
// PCs' mouse and keyboard. Main thread.
// =============================================================================

import AppKit
import ApplicationServices

enum WindowMover {
    enum Outcome: Equatable {
        case moved(app: String)
        case noWindow            // no app in front, or it has no window to move
        case notAllowed          // no Accessibility permission
        case refused(app: String) // the app (or a full-screen window) does not move
    }

    /// Where a window of `size` goes on a screen with these bounds: in the
    /// middle, at most the screen less `margin` on each side (top-left
    /// corner and size, global display coordinates)
    static func place(_ size: CGSize, on screen: CGRect, margin: CGFloat = 24) -> CGRect {
        let width = min(size.width, max(screen.width - 2 * margin, 1))
        let height = min(size.height, max(screen.height - 2 * margin, 1))
        let x = screen.minX + ((screen.width - width) / 2).rounded(.down)
        let y = screen.minY + ((screen.height - height) / 2).rounded(.down)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// The part of a display windows may use: without its menu bar, and the
    /// Dock when it is there (global display coordinates, y down)
    static func usableBounds(of display: CGDirectDisplayID) -> CGRect {
        let full = CGDisplayBounds(display)
        guard let screen = NSScreen.screens.first(where: {
                  ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display }),
              let primary = NSScreen.screens.first(where: { $0.frame.origin == .zero }) else { return full }
        let visible = screen.visibleFrame   // AppKit's: y up, from the primary screen's bottom
        let usable = CGRect(x: visible.minX, y: primary.frame.height - visible.maxY, width: visible.width, height: visible.height)
        return usable.width > 0 && usable.height > 0 && full.contains(CGPoint(x: usable.midX, y: usable.midY)) ? usable : full
    }

    // ── The app in front ────────────────────────────────────────────────────

    /// The app that was in front last, other than this one
    private(set) static var lastOtherApp: NSRunningApplication?
    private static var observer: NSObjectProtocol?

    /// Keeps lastOtherApp up to date (once, at the start)
    static func track() {
        guard observer == nil else { return }
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid() {
            lastOtherApp = front
        }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != getpid() else { return }
            lastOtherApp = app
        }
    }

    /// The app whose window counts as the front window
    static func frontApp() -> NSRunningApplication? {
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid() { return front }
        guard let last = lastOtherApp, !last.isTerminated else { return nil }
        return last
    }

    // ── Moving it ───────────────────────────────────────────────────────────

    /// The front window to the middle of `display` (made smaller if it does not fit), raised
    @discardableResult
    static func moveFrontWindow(to display: CGDirectDisplayID) -> Outcome {
        guard AXIsProcessTrusted() else { return .notAllowed }
        guard let app = frontApp() else { return .noWindow }
        let name = app.localizedName ?? "the app in front"
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 1.0)   // an app that does not answer holds nothing up for long
        guard let window = frontWindow(of: element), let frame = WindowRescuer.frame(of: window) else { return .noWindow }
        let bounds = usableBounds(of: display)
        let target = place(frame.size, on: bounds)
        // Its size first, while it is still on its own screen: moved first, a window too large for
        // the new screen is fitted to it by AppKit, which then keeps that width
        if target.size != frame.size { setSize(window, target.size) }
        let sized = WindowRescuer.frame(of: window)?.size ?? target.size
        guard setPosition(window, place(sized, on: bounds).origin) else { return .refused(app: name) }
        // Fitted to the screen anyway (or not resizable): its size again, then in the middle once more
        if let moved = WindowRescuer.frame(of: window), moved.width > target.width + 1 || moved.height > target.height + 1 {
            setSize(window, target.size)
            if let again = WindowRescuer.frame(of: window) { _ = setPosition(window, place(again.size, on: bounds).origin) }
        }
        guard let now = WindowRescuer.frame(of: window),
              CGDisplayBounds(display).contains(CGPoint(x: now.midX, y: now.midY)) else { return .refused(app: name) }
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        if #available(macOS 14, *) {
            app.activate()
        } else {
            app.activate(options: [.activateIgnoringOtherApps])
        }
        Log.info(.display, "Moved the front window of \(name) to display \(display)")
        return .moved(app: name)
    }

    @discardableResult
    private static func setPosition(_ window: AXUIElement, _ point: CGPoint) -> Bool {
        var origin = point
        guard let value = AXValueCreate(.cgPoint, &origin) else { return false }
        return AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value) == .success
    }

    private static func setSize(_ window: AXUIElement, _ size: CGSize) {
        var wanted = size
        if let value = AXValueCreate(.cgSize, &wanted) {
            _ = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value)
        }
    }

    /// Its focused window, else its main window, else its first one
    private static func frontWindow(of app: AXUIElement) -> AXUIElement? {
        for attribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(app, attribute as CFString, &value) == .success, let value,
               CFGetTypeID(value) == AXUIElementGetTypeID() {
                return (value as! AXUIElement)
            }
        }
        var list: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &list) == .success,
              let windows = list as? [AXUIElement] else { return nil }
        return windows.first
    }
}
