// =============================================================================
// ScreenContent.swift — Something moving on every PC's screen (real capture)
// =============================================================================
// run-loopback.sh with EXDP_REAL_CAPTURE=1 runs the app's own engine:
// ScreenCaptureKit delivers a frame only when a screen changes, and the app
// leaves its own windows out of the picture. This separate program (a plain
// executable: no bundle, so not "the app") puts a full-screen window that
// scrolls at 60 FPS on every PC's screen the engine makes (vendor ED5F, as
// ScreenPlan), and on new ones as they come, until it is stopped.
//
//   screen-content
// =============================================================================

import AppKit
import QuartzCore

setvbuf(stdout, nil, _IOLBF, 0)
_ = NSApplication.shared
NSApp.setActivationPolicy(.accessory)
NSApp.finishLaunching()

let vendor: UInt32 = 0xED5F   // ScreenPlan.vendor
var windows: [CGDirectDisplayID: NSWindow] = [:]

func screen(for id: CGDirectDisplayID) -> NSScreen? {
    NSScreen.screens.first {
        ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
    }
}

/// A page of stripes and boxes that scrolls up 8 points a frame
func scrollingWindow(on screen: NSScreen) -> NSWindow {
    let frame = screen.frame
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: frame.size), styleMask: [.borderless],
                          backing: .buffered, defer: false, screen: screen)
    window.isReleasedWhenClosed = false
    window.setFrame(frame, display: false)
    window.level = .normal
    let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
    view.wantsLayer = true
    view.layer?.backgroundColor = NSColor(white: 0.93, alpha: 1).cgColor
    let page = CALayer()
    page.anchorPoint = .zero
    page.bounds = CGRect(x: 0, y: 0, width: frame.width, height: frame.height * 3)
    for row in 0..<Int(frame.height * 3 / 40) {   // lines of "text" and a box now and then
        let line = CALayer()
        let shade = CGFloat((row * 37) % 100) / 400
        line.backgroundColor = NSColor(white: 0.2 + shade, alpha: 1).cgColor
        line.frame = CGRect(x: 40 + CGFloat((row * 53) % 120), y: CGFloat(row * 40) + 12,
                            width: frame.width * (0.4 + CGFloat((row * 29) % 50) / 100), height: 14)
        page.addSublayer(line)
        if row % 9 == 0 {
            let box = CALayer()
            box.backgroundColor = NSColor(hue: CGFloat(row % 7) / 7, saturation: 0.6, brightness: 0.8, alpha: 1).cgColor
            box.frame = CGRect(x: frame.width * 0.6, y: CGFloat(row * 40), width: frame.width * 0.3, height: 160)
            page.addSublayer(box)
        }
    }
    page.position = CGPoint(x: 0, y: 0)
    view.layer?.addSublayer(page)
    window.contentView = view
    window.orderFrontRegardless()
    let animation = CABasicAnimation(keyPath: "position.y")
    animation.fromValue = 0
    animation.toValue = -frame.height * 2
    animation.duration = Double(frame.height * 2) / 480
    animation.repeatCount = .infinity
    page.add(animation, forKey: "scroll")
    return window
}

func refresh() {
    var ids = [CGDirectDisplayID](repeating: 0, count: 32)
    var count: UInt32 = 0
    guard CGGetActiveDisplayList(32, &ids, &count) == .success else { return }
    let pcScreens = Set(ids.prefix(Int(count)).filter { CGDisplayVendorNumber($0) == vendor })
    for (id, window) in windows where !pcScreens.contains(id) {
        window.orderOut(nil)
        windows[id] = nil
    }
    for id in pcScreens where windows[id] == nil {
        guard let screen = screen(for: id) else { continue }   // listed by AppKit a moment later
        windows[id] = scrollingWindow(on: screen)
        print("[Content] scrolling page on display \(id) (\(Int(screen.frame.width))×\(Int(screen.frame.height)) pt)")
    }
}

let timer = Timer(timeInterval: 0.3, repeats: true) { _ in refresh() }
RunLoop.main.add(timer, forMode: .common)
refresh()
NSApp.run()
