// =============================================================================
// VirtualDisplayManager.swift — One virtual macOS display
// =============================================================================
// Uses the private CGVirtualDisplay API (same as BetterDisplay / hidpi-mirror)
// to create a virtual display that macOS treats as a real one. Since
// SCREENS.md S2 there is one per PC, each with its own identity
// (ScreenPlan: name, product, serial number).
//
// API structure (reverse-engineered; the class list was checked again in S1):
//
//   CGVirtualDisplayDescriptor:
//     - name, maxPixelsWide, maxPixelsHigh, sizeInMillimeters
//     - vendorID, productID, serialNum
//     - queue (DispatchQueue for events), terminationHandler
//   CGVirtualDisplayMode:
//     - initWithWidth:height:refreshRate:
//     (step 7: a 120 Hz and a 60 Hz mode; setRefreshRate switches between
//     them with the public CGConfigureDisplayWithDisplayMode)
//   CGVirtualDisplaySettings:
//     - modes (NSArray of CGVirtualDisplayMode), hiDPI (BOOL)
//   CGVirtualDisplay:
//     - initWithDescriptor:, applySettings:, displayID (readonly)
//     - no method to remove it: the display goes when the object is freed
//
// What SCREENS.md S1 measured, and this class follows:
// - The display goes only when its object is freed. The objects are made
//   through the Objective-C runtime (perform) with balanced references, inside
//   an autorelease pool: the private classes hand out autoreleased references
//   that would otherwise keep it alive. Before S2 one reference too many kept
//   every display until the app quit ("Remove" left an invisible display).
// - macOS refuses a second display with the same vendor, product and serial
//   number (initWithDescriptor: returns nil), and keeps a display's place by
//   them.
// - macOS changes displays in a transaction that waits for every app's main
//   thread: nothing here waits on the main thread. createDisplay returns at
//   once; whenActive() calls back once macOS lists the display.
// - A new display starts at its highest refresh rate, whatever the order of
//   the modes: whenActive() switches it to the one asked for.
//
// Resolutions: a display has a mode for each size it offers (`sizes`, at 60
// and 120 Hz), so its user changes its resolution without it being made again
// (its windows stay on it) — in the app (setSize) or in System Settings →
// Displays, which ScreenCaptureEngine notices and follows.
//
// Retina (ROADMAP R12): with `hiDPI` on, macOS offers every size both at one
// pixel a point and as Retina (twice the pixels each way), as long as the
// Retina pixels fit the descriptor's maxPixels (measured with
// `tools/screens-bench.sh sharpness screen`: the modes are handed over in
// points; a Retina 1920×1080 needs maxPixels 3840×2160, and macOS refuses to
// switch to a Retina 3840×2160). Its Retina modes are listed only with
// kCGDisplayShowDuplicateLowResolutionModes. A size asked for `retina` gets
// its Retina mode when there is one, else its 1× mode.
// =============================================================================

import Foundation
import CoreGraphics
import Combine
import QuartzCore

final class VirtualDisplayManager: ObservableObject {

    /// What macOS knows the display by (SCREENS.md S2: one per PC)
    struct Identity: Equatable {
        var name: String
        var vendor: UInt32 = ScreenPlan.vendor
        var product: UInt32
        var serial: UInt32

        /// The single display of the app before S2: the same for every PC
        static func legacy(width: Int) -> Identity {
            Identity(name: "External Display (Windows)", product: ScreenPlan.product(width: width), serial: 0)
        }
    }

    // ── Published State (main thread) ───────────────────────────────────────

    @Published private(set) var isActive = false
    @Published private(set) var virtualDisplayID: CGDirectDisplayID = 0
    @Published private(set) var errorMessage: String?

    /// Resolution of the virtual display
    @Published private(set) var width: Int = 1920
    @Published private(set) var height: Int = 1080
    /// Refresh rate in effect (docs/SMOOTHNESS.md, step 7: 120 Hz for 120 FPS)
    @Published private(set) var refreshHz: Double = 60
    @Published private(set) var identity = Identity.legacy(width: 1920)

    // ── Private State ───────────────────────────────────────────────────────

    /// The CGVirtualDisplay: its only strong reference, so letting go removes it
    private var virtualDisplay: AnyObject?
    /// The refresh rate and the size asked for: applied once macOS lists the display
    private var wantedRefreshHz: Double = 60
    private var wantedSize = ScreenSize(width: 1920, height: 1080)
    private var wantedRetina = false

    /// Dispatch queue for the display's events
    private static let displayQueue = DispatchQueue(label: "com.externaldisplay.virtualdisplay")

    deinit {
        virtualDisplay = nil   // macOS removes the display
    }

    // ── Create ──────────────────────────────────────────────────────────────

    /// Main thread. Makes the display and returns at once: macOS lists it a
    /// fraction of a second later (whenActive). refreshHz: 120 for a stream at
    /// up to 120 FPS (step 7), else 60; both modes are offered, so
    /// setRefreshRate() can switch later. sizes: every resolution it offers
    /// (setSize, System Settings); it starts at width × height, as Retina when
    /// `retina` (R12). retinaSizes: the sizes also offered as Retina (their
    /// pixels set maxPixels).
    @discardableResult
    func createDisplay(width: Int, height: Int, refreshHz: Double = 60, identity: Identity? = nil,
                       sizes: [ScreenSize] = [], retina: Bool = false, retinaSizes: [ScreenSize] = []) -> Bool {
        guard virtualDisplay == nil else {
            Log.debug(.display, "Already made")
            return false
        }
        let identity = identity ?? .legacy(width: width)
        let first = ScreenSize(width: width, height: height)
        let offered = [first] + sizes.filter { $0 != first }
        guard let descriptorClass = NSClassFromString("CGVirtualDisplayDescriptor"),
              let modeClass = NSClassFromString("CGVirtualDisplayMode"),
              let settingsClass = NSClassFromString("CGVirtualDisplaySettings"),
              let displayClass = NSClassFromString("CGVirtualDisplay") else {
            setError("CGVirtualDisplay API not available on this macOS version")
            return false
        }

        let maxPixels = Self.maxPixels(offered: offered, retina: (retina ? [first] : []) + retinaSizes)
        var madeID: CGDirectDisplayID = 0
        let made: AnyObject? = autoreleasepool {
            guard let descriptor = Self.make(descriptorClass) else { return nil }
            descriptor.setValue(maxPixels.width as NSNumber, forKey: "maxPixelsWide")
            descriptor.setValue(maxPixels.height as NSNumber, forKey: "maxPixelsHigh")
            descriptor.setValue(identity.name as NSString, forKey: "name")
            descriptor.setValue(identity.product as NSNumber, forKey: "productID")
            descriptor.setValue(identity.vendor as NSNumber, forKey: "vendorID")
            descriptor.setValue(identity.serial as NSNumber, forKey: "serialNum")
            // Physical size: a 24" display, for a realistic pixel density
            let aspect = Double(width) / Double(height)
            let heightMM = 24.0 * 25.4 / (1 + aspect * aspect).squareRoot()
            descriptor.setValue(NSValue(size: NSSize(width: heightMM * aspect, height: heightMM)),
                                forKey: "sizeInMillimeters")
            descriptor.setValue(Self.displayQueue, forKey: "queue")

            // nil: macOS refused it (another display has this vendor, product and serial)
            guard let display = Self.make(displayClass, initWith: descriptor) else { return nil }
            if let settings = Self.make(settingsClass) {
                let rates = refreshHz > 60 ? [refreshHz, 60.0] : [60.0, 120.0]
                let modes = offered.flatMap { size in
                    rates.compactMap { Self.mode(modeClass, size.width, size.height, $0) }
                }
                if modes.isEmpty { Log.warning(.display, "Could not make a display mode; going on without") }
                settings.setValue(modes, forKey: "modes")
                // R12: every size also as Retina, where its pixels fit maxPixels
                settings.setValue(1 as NSNumber, forKey: "hiDPI")
                _ = display.perform(NSSelectorFromString("applySettings:"), with: settings)
            }
            let idSelector = NSSelectorFromString("displayID")
            if display.responds(to: idSelector) {
                typealias Getter = @convention(c) (AnyObject, Selector) -> UInt32
                madeID = unsafeBitCast(display.method(for: idSelector), to: Getter.self)(display, idSelector)
            }
            return display
        }

        guard let display = made else {
            setError("macOS refused the display \(identity.name) (\(width)×\(height), product "
                     + "\(String(identity.product, radix: 16)), serial \(String(identity.serial, radix: 16))): "
                     + "is another display using the same identity?")
            return false
        }
        guard madeID != 0 else {
            setError("The display has no ID: check System Settings → Displays")
            return false   // `display` goes with this scope: macOS removes it
        }
        virtualDisplay = display
        wantedRefreshHz = refreshHz
        wantedSize = first
        wantedRetina = retina
        self.identity = identity
        self.width = width
        self.height = height
        self.virtualDisplayID = madeID
        self.isActive = true
        self.errorMessage = nil
        Log.info(.display, "Created '\(identity.name)': \(width)×\(height)" + (retina ? " (Retina)" : "")
                 + ", ID \(madeID), serial " + String(identity.serial, radix: 16)
                 + ", up to \(maxPixels.width)×\(maxPixels.height) pixels")
        return true
    }

    /// The descriptor's largest picture: the largest size offered, and twice
    /// each Retina size (R12), within what macOS switches to (a Retina
    /// 3840×2160 it refuses: then that size stays 1×)
    static func maxPixels(offered: [ScreenSize], retina: [ScreenSize]) -> ScreenSize {
        let doubled = retina.map { ScreenSize(width: $0.width * 2, height: $0.height * 2) }
            .filter { $0.width <= retinaLimit.width && $0.height <= retinaLimit.height }
        let all = offered + doubled
        return ScreenSize(width: all.map(\.width).max() ?? 1920, height: all.map(\.height).max() ?? 1080)
    }

    /// The largest Retina picture asked for (macOS switched to a Retina
    /// 1920×1080, 3840×2160 pixels, and refused a Retina 3840×2160)
    static let retinaLimit = ScreenSize(width: 5120, height: 2880)

    /// Main thread. `done(true)` once macOS lists the display (and its refresh
    /// rate is the one asked for), `done(false)` after `timeout` seconds or if
    /// it was removed meanwhile. Never blocks: macOS needs this thread to
    /// finish adding the display.
    func whenActive(timeout: Double = 5, _ done: @escaping (Bool) -> Void) {
        let started = CACurrentMediaTime()
        func check() {
            guard isActive, virtualDisplayID != 0 else { return done(false) }
            if Self.activeDisplayIDs().contains(virtualDisplayID) {
                refreshHz = Self.switchMode(of: virtualDisplayID, to: wantedSize, retina: wantedRetina, hz: wantedRefreshHz)
                return done(true)
            }
            guard CACurrentMediaTime() - started < timeout else {
                Log.warning(.display, "Display \(virtualDisplayID) not listed by macOS after \(Int(timeout)) s")
                return done(false)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { check() }
        }
        check()
    }

    // ── Remove ──────────────────────────────────────────────────────────────

    /// Lets go of the display: macOS removes it within a few tens of ms
    /// (S1: 26–82). Windows on it move to another display.
    func destroyDisplay() {
        guard virtualDisplay != nil else { return }
        let id = virtualDisplayID
        virtualDisplay = nil
        isActive = false
        virtualDisplayID = 0
        errorMessage = nil
        Log.info(.display, "Removed display \(id) ('\(identity.name)')")
    }

    // ── Refresh rate (docs/SMOOTHNESS.md, step 7) ───────────────────────────

    /// Main thread. Switch the virtual display to `hz` (60 or 120); returns the
    /// refresh rate in effect afterwards.
    @discardableResult
    func setRefreshRate(_ hz: Double) -> Double {
        wantedRefreshHz = hz
        guard isActive, virtualDisplayID != 0 else { return refreshHz }
        refreshHz = Self.switchMode(of: virtualDisplayID, to: nil, retina: wantedRetina, hz: hz)
        return refreshHz
    }

    /// Main thread. Another of its resolutions, as Retina when `retina` and
    /// offered (R12): its windows stay on it. False when it does not offer
    /// that size (or macOS refused).
    @discardableResult
    func setSize(_ size: ScreenSize, retina: Bool = false) -> Bool {
        wantedSize = size
        wantedRetina = retina
        guard isActive, virtualDisplayID != 0 else { return false }
        refreshHz = Self.switchMode(of: virtualDisplayID, to: size, retina: retina, hz: wantedRefreshHz)
        guard let now = Self.size(of: virtualDisplayID), now == size else { return false }
        width = size.width
        height = size.height
        return true
    }

    /// A display's size in points now (the resolution chosen), nil when macOS does not list it
    static func size(of id: CGDirectDisplayID) -> ScreenSize? {
        guard let mode = CGDisplayCopyDisplayMode(id) else { return nil }
        return ScreenSize(width: mode.width, height: mode.height)
    }

    /// A display's picture in pixels now: twice its points each way for a
    /// Retina mode (R12), nil when macOS does not list it
    static func pixelSize(of id: CGDirectDisplayID) -> ScreenSize? {
        guard let mode = CGDisplayCopyDisplayMode(id) else { return nil }
        return ScreenSize(width: mode.pixelWidth, height: mode.pixelHeight)
    }

    /// The refresh rate a display runs at (0: unknown)
    static func refreshRate(of id: CGDirectDisplayID) -> Double {
        CGDisplayCopyDisplayMode(id)?.refreshRate ?? 0
    }

    /// Switch `id` to `size` (nil: the size it has) at `hz`, as Retina when
    /// `retina` and offered (DisplayModeChoice). The rate in effect after.
    private static func switchMode(of id: CGDirectDisplayID, to size: ScreenSize?, retina: Bool, hz: Double) -> Double {
        guard let current = CGDisplayCopyDisplayMode(id) else { return 0 }
        let wanted = size ?? ScreenSize(width: current.width, height: current.height)
        // Retina modes are listed only with the low-resolution duplicates
        let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        let modes = (CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode]) ?? []
        let facts = modes.map(DisplayModeChoice.Facts.init)
        guard let index = DisplayModeChoice.pick(facts, size: wanted, retina: retina, hz: hz) else {
            Log.warning(.display, "No \(wanted.width)×\(wanted.height) mode (this display offers "
                        + Set(facts.map(\.text)).sorted().joined(separator: ", ")
                        + "): staying at \(DisplayModeChoice.Facts(current).text)")
            return current.refreshRate
        }
        let mode = modes[index]
        if DisplayModeChoice.Facts(current) == facts[index] { return current.refreshRate }
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else { return current.refreshRate }
        CGConfigureDisplayWithDisplayMode(config, id, mode, nil)
        guard CGCompleteDisplayConfiguration(config, .forSession) == .success else {
            Log.warning(.display, "Could not switch to \(facts[index].text): staying at \(DisplayModeChoice.Facts(current).text)")
            return current.refreshRate
        }
        let now = refreshRate(of: id)
        Log.info(.display, "\(DisplayModeChoice.Facts(current).text) → \(facts[index].text)")
        return now
    }

    // ── Helpers ─────────────────────────────────────────────────────────────

    /// Where the display is (for mapping input and the pointer)
    func getDisplayBounds() -> CGRect {
        guard isActive, virtualDisplayID != 0 else { return .zero }
        return CGDisplayBounds(virtualDisplayID)
    }

    static func activeDisplayIDs() -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(32, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    /// alloc + init (or initWithDescriptor:) through the runtime. alloc's
    /// reference is consumed by init; init's is ours (takeRetainedValue).
    private static func make(_ cls: AnyClass, initWith argument: AnyObject? = nil) -> AnyObject? {
        guard let allocated = (cls as AnyObject).perform(NSSelectorFromString("alloc"))?.takeUnretainedValue()
        else { return nil }
        let result = argument.map { allocated.perform(NSSelectorFromString("initWithDescriptor:"), with: $0) }
            ?? allocated.perform(NSSelectorFromString("init"))
        return result?.takeRetainedValue()
    }

    /// initWithWidth:height:refreshRate: has number arguments: called
    /// through its implementation, its result taken as ours
    private static func mode(_ cls: AnyClass, _ w: Int, _ h: Int, _ hz: Double) -> AnyObject? {
        let selector = NSSelectorFromString("initWithWidth:height:refreshRate:")
        guard cls.instancesRespond(to: selector),
              let allocated = (cls as AnyObject).perform(NSSelectorFromString("alloc"))?.takeUnretainedValue()
        else { return nil }
        typealias Init = @convention(c) (AnyObject, Selector, UInt32, UInt32, Double) -> UnsafeMutableRawPointer?
        let initialize = unsafeBitCast(allocated.method(for: selector), to: Init.self)
        guard let raw = initialize(allocated, selector, UInt32(w), UInt32(h), hz) else { return nil }
        return Unmanaged<AnyObject>.fromOpaque(raw).takeRetainedValue()
    }

    private func setError(_ message: String) {
        Log.error(.display, message)
        errorMessage = message
    }
}

/// Which of a display's modes to switch to (R12), as pure rules (tested)
enum DisplayModeChoice {
    /// What matters of a CGDisplayMode
    struct Facts: Equatable {
        var width: Int, height: Int          // points
        var pixelWidth: Int, pixelHeight: Int
        var hz: Double

        init(width: Int, height: Int, pixelWidth: Int, pixelHeight: Int, hz: Double) {
            self.width = width
            self.height = height
            self.pixelWidth = pixelWidth
            self.pixelHeight = pixelHeight
            self.hz = hz
        }

        init(_ mode: CGDisplayMode) {
            self.init(width: mode.width, height: mode.height, pixelWidth: mode.pixelWidth,
                      pixelHeight: mode.pixelHeight, hz: mode.refreshRate)
        }

        var isRetina: Bool { pixelWidth >= 2 * width && pixelHeight >= 2 * height }

        /// "1536×864 Retina @ 60 Hz"
        var text: String { "\(width)×\(height)" + (isRetina ? " Retina" : "") + " @ \(Int(hz.rounded())) Hz" }

        static func == (a: Facts, b: Facts) -> Bool {
            a.width == b.width && a.height == b.height && a.pixelWidth == b.pixelWidth
                && a.pixelHeight == b.pixelHeight && abs(a.hz - b.hz) < 1
        }
    }

    /// The mode for `size` (points): Retina when `retina` and offered, else
    /// one pixel a point (else whatever it has of that size); at `hz` when
    /// offered, else another rate. nil: no mode of that size.
    static func pick(_ modes: [Facts], size: ScreenSize, retina: Bool, hz: Double) -> Int? {
        let sized = modes.indices.filter { modes[$0].width == size.width && modes[$0].height == size.height }
        func kind(_ i: Int) -> Int {   // 0 best
            let m = modes[i]
            if retina { return m.isRetina ? 0 : m.pixelWidth == m.width ? 1 : 2 }
            return m.pixelWidth == m.width ? 0 : m.isRetina ? 2 : 1
        }
        return sized.min { a, b in
            let ka = kind(a), kb = kind(b)
            if ka != kb { return ka < kb }
            let ra = abs(modes[a].hz - hz) < 1 ? 0 : 1, rb = abs(modes[b].hz - hz) < 1 ? 0 : 1
            if ra != rb { return ra < rb }
            return a < b
        }
    }
}
