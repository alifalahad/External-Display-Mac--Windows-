// =============================================================================
// InputInjector.swift — Injects mouse/keyboard events via CGEvent
// =============================================================================
// Receives InputEventPayload from Windows receiver and creates corresponding
// macOS CGEvent objects to simulate input on the Mac.
//
// Coordinate mapping: Windows sends normalized (0.0–1.0) coords.
// We map these to the Mac display pixel coordinates.
//
// The Dock: a pointer that rests at the Dock's edge of a PC's screen glides a
// little along it (EdgeHold.swift), which brings the Dock as a hand's push does
// (its screen's capture pauses meanwhile: onDockGlide, DockPause).
//
// Key mapping: Windows VK codes → macOS kVK keycodes.
// Ctrl→Cmd remapping for natural Mac feel (Ctrl+C → Cmd+C).
// =============================================================================

import Foundation
import CoreGraphics
import Carbon.HIToolbox
import ApplicationServices
import QuartzCore

/// What a PC holds down, and where its pointer was last. The injectors of one
/// PC's two screens share it (SCREENS.md S6): a drag that starts on its first
/// monitor and ends on its second stays a drag, and when control moves, what
/// it held is let go whichever screen it was on. Network queue only.
final class HeldInput {
    var left = false
    var right = false
    var middle = false
    var keys = Set<CGKeyCode>()
    var lastMousePos = CGPoint(x: 960, y: 600)
}

final class InputInjector {

    // ── Configuration ───────────────────────────────────────────────────────

    /// The display to inject events to (main display by default)
    var displayWidth: CGFloat = 1920
    var displayHeight: CGFloat = 1200

    /// Display origin offset (for virtual display coordinate mapping)
    /// When a virtual display is positioned to the right of the main display,
    /// these values offset mouse events to the correct screen region.
    var displayOriginX: CGFloat = 0
    var displayOriginY: CGFloat = 0

    /// The captured display. When set, its current bounds replace the values
    /// above, so input follows the display when the displays are rearranged.
    var displayID: CGDirectDisplayID = 0

    /// Buttons and keys held, the last pointer position: shared with the
    /// injector of the same PC's other screen (S6; the engine sets it before
    /// the screen takes input)
    var held = HeldInput()

    /// Track mouse position for delta-based events
    private var lastMousePos: CGPoint {
        get { held.lastMousePos }
        set { held.lastMousePos = newValue }
    }

    /// Every warp is recorded here, so PointerMonitor does not report the
    /// PC's own mouse moves back to the PC
    var echo: PointerEcho?

    /// The pointer rested at the Dock's edge (true: it glides onto it once
    /// openDockGate() is called, its screen's capture stopped) or its glide is
    /// over (false). Called on the injector's queues: hand it on, do not wait.
    /// nil: it glides at once.
    var onDockGlide: ((Bool) -> Void)?

    /// Track button state for drag detection
    private var leftButtonDown: Bool {
        get { held.left }
        set { held.left = newValue }
    }
    private var rightButtonDown: Bool {
        get { held.right }
        set { held.right = newValue }
    }
    private var middleButtonDown: Bool {
        get { held.middle }
        set { held.middle = newValue }
    }
    /// Keys pressed and not yet released (Mac key codes): let go when control
    /// moves to another PC (SCREENS.md S3)
    private var keysDown: Set<CGKeyCode> {
        get { held.keys }
        set { held.keys = newValue }
    }

    /// Whether we have Accessibility permission
    private var hasAccessibility = false

    // ── The pointer at the Dock's edge (EdgeHold) ───────────────────────────

    /// Held around every pointer event: the network queue's, and the ones made
    /// here while the pointer rests at the edge (holdQueue)
    private let pointerLock = NSLock()
    private var hold = EdgeHold()
    private var holdTimer: DispatchSourceTimer?
    private var glideTold = false   // onDockGlide(true) was called for this glide
    private var dockGateOpen = true  // its screen is ready for the pointer at the edge
    private static let holdQueue = DispatchQueue(label: "com.externaldisplay.edge", qos: .userInteractive)

    // ── Event Source ────────────────────────────────────────────────────────

    private let eventSource: CGEventSource?

    init() {
        eventSource = CGEventSource(stateID: .combinedSessionState)
        eventSource?.localEventsSuppressionInterval = 0.0

        // Check Accessibility permission — required for CGEvent.post (clicks + keyboard)
        // CGWarpMouseCursorPosition works without it (mouse movement only)
        hasAccessibility = AXIsProcessTrusted()
        if hasAccessibility {
            Log.info(.input, "Accessibility permission granted")
        } else {
            Log.warning(.input, "Accessibility permission missing — clicks and keyboard from Windows will not work. "
                        + "System Settings → Privacy & Security → Accessibility: add this app, then restart it")
            // Show the system prompt to guide the user
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            AXIsProcessTrustedWithOptions(options)
        }
    }

    // ── Process Input Event ─────────────────────────────────────────────────

    func processEvent(_ payload: InputEventPayload) {
        guard let eventType = InputEventType(rawValue: payload.eventType) else {
            return
        }

        switch eventType {
        case .mouseMove:
            handleMouseMove(payload)
        case .mouseDown:
            handleMouseDown(payload)
        case .mouseUp:
            handleMouseUp(payload)
        case .scroll:
            handleScroll(payload)
        case .keyDown:
            handleKeyDown(payload)
        case .keyUp:
            handleKeyUp(payload)
        }
    }

    // ── Mouse Handling ──────────────────────────────────────────────────────

    /// For virtual displays, CGEvent alone may not move the cursor:
    /// CGWarpMouseCursorPosition forces it onto the target display.
    private func warp(to point: CGPoint) {
        lastMousePos = point
        echo?.record(point)
        CGWarpMouseCursorPosition(point)
        // Prevent macOS from suppressing events after warp
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    /// How far a move went (the fields mouse events carry, which some apps
    /// follow), and how far the PC's mouse pushed beyond its screen's edge (a
    /// PC sends that in the scroll fields of a move): pushed at the bottom of a
    /// PC's screen, the Dock comes to that screen. Every other push is one
    /// point to the side and back, for the Dock: it follows a pointer that
    /// moves along the edge.
    static func moveDeltas(from old: CGPoint, to new: CGPoint, push: (x: Float, y: Float),
                           step: Int) -> (x: Int64, y: Int64, sideways: CGFloat) {
        func whole(_ v: Float) -> CGFloat { v.isFinite ? CGFloat(max(-1000, min(1000, v))) : 0 }
        let px = whole(push.x), py = whole(push.y)
        let sideways: CGFloat = px != 0 || py != 0 ? (step.isMultiple(of: 2) ? 1 : -1) : 0
        return (Int64((new.x - old.x + px).rounded()), Int64((new.y - old.y + py).rounded()), sideways)
    }

    private func handleMouseMove(_ p: InputEventPayload) {
        var point = normalizedToDisplay(x: p.x, y: p.y)
        let bounds = displayBounds
        let delta = Self.moveDeltas(from: lastMousePos, to: point, push: (p.scrollDeltaX, p.scrollDeltaY), step: pushStep)
        pointerLock.lock()
        defer { pointerLock.unlock() }
        switch holdAtEdge(point, bounds: bounds, pushed: delta.sideways != 0) {
        case .resting:
            lastMousePos = point   // the glide carries the pointer there now (holdTick), from this point
            return
        case .arrived:
            // It waits just inside the edge: macOS decides about the Dock as the pointer reaches the
            // edge, and its screen's capture must stop first (EdgeHold, DockPause)
            point = EdgeHold.offEdge(point, of: bounds, edge: DockEdge.current)
        case .away, .stays:
            break
        }
        if delta.sideways != 0 {
            pushStep += 1
            point.x = min(max(point.x + delta.sideways, bounds.minX), bounds.maxX - 1)
            Log.every(30, key: "edge-push", .info, .input, "The PC's mouse pushes at the edge of its screen "
                      + "(\(Int(p.scrollDeltaX)), \(Int(p.scrollDeltaY)))")
        }
        warp(to: point)

        let type: CGEventType = leftButtonDown ? .leftMouseDragged :
                                rightButtonDown ? .rightMouseDragged : .mouseMoved

        guard let event = CGEvent(mouseEventSource: eventSource,
                                   mouseType: type,
                                   mouseCursorPosition: point,
                                   mouseButton: .left) else { return }
        event.setIntegerValueField(.mouseEventDeltaX, value: delta.x)
        event.setIntegerValueField(.mouseEventDeltaY, value: delta.y)
        event.post(tap: .cghidEventTap)

        Log.every(2, key: "mouse-move", .trace, .input,
                  "Mouse → (\(String(format: "%.0f", point.x)), \(String(format: "%.0f", point.y))) [norm: \(String(format: "%.3f", p.x)), \(String(format: "%.3f", p.y))]")
    }

    /// The pointer of a PC is (or is not) at the Dock's edge of its screen
    /// now: held there while it rests (pointerLock held). `.resting`: the
    /// glide carries it, the move itself is not made.
    private func holdAtEdge(_ point: CGPoint, bounds: CGRect, pushed: Bool) -> EdgeHold.Move {
        guard !leftButtonDown, !rightButtonDown, !middleButtonDown else {
            hold.end()
            return .away
        }
        let edge = DockEdge.current
        let move = hold.moved(to: point, bounds: bounds, edge: edge, now: CACurrentMediaTime(), pushed: pushed)
        guard move == .arrived else { return move }
        holdTimer?.cancel()
        if glideTold {   // a push after a glide: the last one is over
            glideTold = false
            onDockGlide?(false)
        }
        let timer = DispatchSource.makeTimerSource(queue: Self.holdQueue)
        timer.schedule(deadline: .now() + EdgeHold.after, repeating: 1.0 / 60)
        timer.setEventHandler { [weak self] in self?.holdTick(edge) }
        timer.resume()
        holdTimer = timer
        return move
    }

    /// holdQueue: the resting pointer's next little move
    private func holdTick(_ edge: DockEdge) {
        pointerLock.lock()
        defer { pointerLock.unlock() }
        switch hold.tick(now: CACurrentMediaTime(), bounds: displayBounds, edge: edge, ready: dockGateOpen) {
        case .wait:
            break
        case .ready:
            guard let onDockGlide else { break }   // nobody to wait for
            dockGateOpen = false
            glideTold = true
            onDockGlide(true)
        case .done:
            holdTimer?.cancel()
            holdTimer = nil
            if glideTold {
                glideTold = false
                onDockGlide?(false)
            }
        case .push(let point, let dx, let dy):
            Log.every(30, key: "edge-hold", .info, .input, "The PC's pointer rests at the Dock's edge (\(edge.rawValue)) "
                      + "of its screen: the Dock comes")
            echo?.record(point)   // not a move of the Mac's own mouse
            CGWarpMouseCursorPosition(point)
            CGAssociateMouseAndMouseCursorPosition(1)
            guard let event = CGEvent(mouseEventSource: eventSource, mouseType: .mouseMoved,
                                      mouseCursorPosition: point, mouseButton: .left) else { return }
            event.setIntegerValueField(.mouseEventDeltaX, value: dx)
            event.setIntegerValueField(.mouseEventDeltaY, value: dy)
            event.post(tap: .cghidEventTap)
        }
    }

    /// Its screen is ready for the pointer at the Dock's edge (its capture
    /// stopped, or no need): the glide goes onto the edge. Any thread.
    func openDockGate() {
        pointerLock.lock()
        dockGateOpen = true
        pointerLock.unlock()
    }

    private func handleMouseDown(_ p: InputEventPayload) {
        let point = normalizedToDisplay(x: p.x, y: p.y)
        pointerLock.lock()
        defer { pointerLock.unlock() }
        hold.end()
        warp(to: point)

        let button = p.button
        if button == 0 {
            // Left click
            leftButtonDown = true
            guard let event = CGEvent(mouseEventSource: eventSource,
                                       mouseType: .leftMouseDown,
                                       mouseCursorPosition: point,
                                       mouseButton: .left) else { return }
            event.post(tap: .cghidEventTap)
        } else if button == 1 {
            // Right click
            rightButtonDown = true
            guard let event = CGEvent(mouseEventSource: eventSource,
                                       mouseType: .rightMouseDown,
                                       mouseCursorPosition: point,
                                       mouseButton: .right) else { return }
            event.post(tap: .cghidEventTap)
        } else if button == 2 {
            // Middle click
            middleButtonDown = true
            guard let event = CGEvent(mouseEventSource: eventSource,
                                       mouseType: .otherMouseDown,
                                       mouseCursorPosition: point,
                                       mouseButton: .center) else { return }
            event.post(tap: .cghidEventTap)
        }
    }

    private func handleMouseUp(_ p: InputEventPayload) {
        let point = normalizedToDisplay(x: p.x, y: p.y)
        pointerLock.lock()
        defer { pointerLock.unlock() }
        warp(to: point)

        let button = p.button
        if button == 0 {
            leftButtonDown = false
            guard let event = CGEvent(mouseEventSource: eventSource,
                                       mouseType: .leftMouseUp,
                                       mouseCursorPosition: point,
                                       mouseButton: .left) else { return }
            event.post(tap: .cghidEventTap)
        } else if button == 1 {
            rightButtonDown = false
            guard let event = CGEvent(mouseEventSource: eventSource,
                                       mouseType: .rightMouseUp,
                                       mouseCursorPosition: point,
                                       mouseButton: .right) else { return }
            event.post(tap: .cghidEventTap)
        } else if button == 2 {
            middleButtonDown = false
            guard let event = CGEvent(mouseEventSource: eventSource,
                                       mouseType: .otherMouseUp,
                                       mouseCursorPosition: point,
                                       mouseButton: .center) else { return }
            event.post(tap: .cghidEventTap)
        }
    }

    // ── Scroll Handling ─────────────────────────────────────────────────────

    private func handleScroll(_ p: InputEventPayload) {
        // CGEvent scroll uses integer values; multiply for finer control
        let scrollY = Int32(p.scrollDeltaY * 10)
        let scrollX = Int32(p.scrollDeltaX * 10)

        guard let event = CGEvent(scrollWheelEvent2Source: eventSource,
                                   units: .line,
                                   wheelCount: 2,
                                   wheel1: scrollY,
                                   wheel2: scrollX,
                                   wheel3: 0) else { return }
        event.post(tap: .cghidEventTap)
    }

    // ── Keyboard Handling ───────────────────────────────────────────────────

    private func handleKeyDown(_ p: InputEventPayload) {
        guard let macKeyCode = windowsVKToMacKeyCode(p.keyCode) else {
            Log.debug(.input, "Key down: Windows key code 0x\(String(p.keyCode, radix: 16)) has no Mac equivalent")
            return
        }

        guard let event = CGEvent(keyboardEventSource: eventSource,
                                   virtualKey: CGKeyCode(macKeyCode),
                                   keyDown: true) else { return }
        applyModifiers(event, modifiers: p.modifiers)
        event.post(tap: .cghidEventTap)
        keysDown.insert(CGKeyCode(macKeyCode))
        // No per-key logging: the log would become a keylogger
    }

    private func handleKeyUp(_ p: InputEventPayload) {
        guard let macKeyCode = windowsVKToMacKeyCode(p.keyCode) else { return }

        guard let event = CGEvent(keyboardEventSource: eventSource,
                                   virtualKey: CGKeyCode(macKeyCode),
                                   keyDown: false) else { return }
        applyModifiers(event, modifiers: p.modifiers)
        event.post(tap: .cghidEventTap)
        keysDown.remove(CGKeyCode(macKeyCode))
    }

    /// Control moved to another PC (SCREENS.md S3): the buttons and keys this
    /// PC still holds are let go, so nothing stays pressed for the next one.
    /// The same queue as processEvent. Returns how many were let go.
    @discardableResult
    func releaseAll() -> Int {
        pointerLock.lock()
        defer { pointerLock.unlock() }
        hold.end()
        var released = 0
        let buttons: [(Bool, CGEventType, CGMouseButton)] = [
            (leftButtonDown, .leftMouseUp, .left), (rightButtonDown, .rightMouseUp, .right),
            (middleButtonDown, .otherMouseUp, .center)]
        for (down, type, button) in buttons where down {
            CGEvent(mouseEventSource: eventSource, mouseType: type, mouseCursorPosition: lastMousePos,
                    mouseButton: button)?.post(tap: .cghidEventTap)
            released += 1
        }
        leftButtonDown = false
        rightButtonDown = false
        middleButtonDown = false
        for key in keysDown {
            CGEvent(keyboardEventSource: eventSource, virtualKey: key, keyDown: false)?.post(tap: .cghidEventTap)
            released += 1
        }
        keysDown.removeAll()
        if released > 0 { Log.info(.input, "Let go of \(released) button(s) and key(s) the PC still held") }
        return released
    }

    private func applyModifiers(_ event: CGEvent, modifiers: UInt32) {
        var flags = CGEventFlags()

        // Windows Ctrl → Mac Cmd (natural mapping)
        if modifiers & InputModifiers.ctrl.rawValue != 0 {
            flags.insert(.maskCommand)
        }
        // Windows Shift → Mac Shift
        if modifiers & InputModifiers.shift.rawValue != 0 {
            flags.insert(.maskShift)
        }
        // Windows Alt → Mac Option
        if modifiers & InputModifiers.alt.rawValue != 0 {
            flags.insert(.maskAlternate)
        }
        // Windows Win → Mac Control
        if modifiers & InputModifiers.win.rawValue != 0 {
            flags.insert(.maskControl)
        }

        event.flags = flags
    }

    // ── Coordinate Mapping ──────────────────────────────────────────────────

    /// Pushes at an edge so far (moveDeltas): network queue
    private var pushStep = 0

    /// Where the streamed display is now (it follows the displays' arrangement)
    private var displayBounds: CGRect {
        if displayID != 0 {
            let live = CGDisplayBounds(displayID)
            if !live.isEmpty { return live }
        }
        return CGRect(x: displayOriginX, y: displayOriginY, width: displayWidth, height: displayHeight)
    }

    /// Receiver coordinates (0…1 across the streamed display) → global Mac
    /// points. Clamped: the pointer can never leave the streamed display,
    /// whatever the receiver sends (NaN counts as 0).
    func normalizedToDisplay(x: Float, y: Float) -> CGPoint {
        func unit(_ v: Float) -> CGFloat { v.isNaN ? 0 : CGFloat(min(max(v, 0), 1)) }
        let bounds = displayBounds
        // The last pixel row/column is width-1 / height-1
        return CGPoint(
            x: bounds.minX + unit(x) * max(bounds.width - 1, 0),
            y: bounds.minY + unit(y) * max(bounds.height - 1, 0)
        )
    }

    // ── Windows VK → macOS Key Code Mapping ─────────────────────────────────

    // swiftlint:disable cyclomatic_complexity function_body_length
    func windowsVKToMacKeyCode(_ vk: UInt16) -> UInt16? {
        switch vk {
        // Letters A-Z (Windows VK_A=0x41 → VK_Z=0x5A)
        case 0x41: return UInt16(kVK_ANSI_A)
        case 0x42: return UInt16(kVK_ANSI_B)
        case 0x43: return UInt16(kVK_ANSI_C)
        case 0x44: return UInt16(kVK_ANSI_D)
        case 0x45: return UInt16(kVK_ANSI_E)
        case 0x46: return UInt16(kVK_ANSI_F)
        case 0x47: return UInt16(kVK_ANSI_G)
        case 0x48: return UInt16(kVK_ANSI_H)
        case 0x49: return UInt16(kVK_ANSI_I)
        case 0x4A: return UInt16(kVK_ANSI_J)
        case 0x4B: return UInt16(kVK_ANSI_K)
        case 0x4C: return UInt16(kVK_ANSI_L)
        case 0x4D: return UInt16(kVK_ANSI_M)
        case 0x4E: return UInt16(kVK_ANSI_N)
        case 0x4F: return UInt16(kVK_ANSI_O)
        case 0x50: return UInt16(kVK_ANSI_P)
        case 0x51: return UInt16(kVK_ANSI_Q)
        case 0x52: return UInt16(kVK_ANSI_R)
        case 0x53: return UInt16(kVK_ANSI_S)
        case 0x54: return UInt16(kVK_ANSI_T)
        case 0x55: return UInt16(kVK_ANSI_U)
        case 0x56: return UInt16(kVK_ANSI_V)
        case 0x57: return UInt16(kVK_ANSI_W)
        case 0x58: return UInt16(kVK_ANSI_X)
        case 0x59: return UInt16(kVK_ANSI_Y)
        case 0x5A: return UInt16(kVK_ANSI_Z)

        // Numbers 0-9 (Windows VK_0=0x30 → VK_9=0x39)
        case 0x30: return UInt16(kVK_ANSI_0)
        case 0x31: return UInt16(kVK_ANSI_1)
        case 0x32: return UInt16(kVK_ANSI_2)
        case 0x33: return UInt16(kVK_ANSI_3)
        case 0x34: return UInt16(kVK_ANSI_4)
        case 0x35: return UInt16(kVK_ANSI_5)
        case 0x36: return UInt16(kVK_ANSI_6)
        case 0x37: return UInt16(kVK_ANSI_7)
        case 0x38: return UInt16(kVK_ANSI_8)
        case 0x39: return UInt16(kVK_ANSI_9)

        // Function keys
        case 0x70: return UInt16(kVK_F1)
        case 0x71: return UInt16(kVK_F2)
        case 0x72: return UInt16(kVK_F3)
        case 0x73: return UInt16(kVK_F4)
        case 0x74: return UInt16(kVK_F5)
        case 0x75: return UInt16(kVK_F6)
        case 0x76: return UInt16(kVK_F7)
        case 0x77: return UInt16(kVK_F8)
        case 0x78: return UInt16(kVK_F9)
        case 0x79: return UInt16(kVK_F10)
        case 0x7A: return UInt16(kVK_F11)
        case 0x7B: return UInt16(kVK_F12)

        // Special keys
        case 0x0D: return UInt16(kVK_Return)       // Enter
        case 0x20: return UInt16(kVK_Space)        // Space
        case 0x08: return UInt16(kVK_Delete)       // Backspace
        case 0x2E: return UInt16(kVK_ForwardDelete)// Delete
        case 0x09: return UInt16(kVK_Tab)          // Tab
        case 0x1B: return UInt16(kVK_Escape)       // Escape
        case 0x14: return UInt16(kVK_CapsLock)     // Caps Lock

        // Arrow keys
        case 0x25: return UInt16(kVK_LeftArrow)    // Left
        case 0x26: return UInt16(kVK_UpArrow)      // Up
        case 0x27: return UInt16(kVK_RightArrow)   // Right
        case 0x28: return UInt16(kVK_DownArrow)    // Down

        // Navigation
        case 0x24: return UInt16(kVK_Home)         // Home
        case 0x23: return UInt16(kVK_End)          // End
        case 0x21: return UInt16(kVK_PageUp)       // Page Up
        case 0x22: return UInt16(kVK_PageDown)     // Page Down

        // Punctuation & symbols
        case 0xBA: return UInt16(kVK_ANSI_Semicolon)    // ;:
        case 0xBB: return UInt16(kVK_ANSI_Equal)        // =+
        case 0xBC: return UInt16(kVK_ANSI_Comma)        // ,<
        case 0xBD: return UInt16(kVK_ANSI_Minus)        // -_
        case 0xBE: return UInt16(kVK_ANSI_Period)       // .>
        case 0xBF: return UInt16(kVK_ANSI_Slash)        // /?
        case 0xC0: return UInt16(kVK_ANSI_Grave)        // `~
        case 0xDB: return UInt16(kVK_ANSI_LeftBracket)  // [{
        case 0xDC: return UInt16(kVK_ANSI_Backslash)    // \|
        case 0xDD: return UInt16(kVK_ANSI_RightBracket) // ]}
        case 0xDE: return UInt16(kVK_ANSI_Quote)        // '"

        // Modifier keys (forwarded but also tracked via modifier flags)
        case 0x10, 0xA0, 0xA1: return UInt16(kVK_Shift)     // VK_SHIFT/LSHIFT/RSHIFT
        case 0x11, 0xA2, 0xA3: return UInt16(kVK_Command)   // VK_CONTROL → Cmd
        case 0x12, 0xA4, 0xA5: return UInt16(kVK_Option)    // VK_MENU/ALT → Option
        case 0x5B, 0x5C:       return UInt16(kVK_Control)   // VK_LWIN/RWIN → Ctrl

        default: return nil
        }
    }
    // swiftlint:enable cyclomatic_complexity function_body_length
}
