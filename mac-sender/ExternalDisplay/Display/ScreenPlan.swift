// =============================================================================
// ScreenPlan.swift — A screen for each PC: its size, identity, and frame rate
// =============================================================================
// SCREENS.md S2. Pure rules, unit-tested (ScreenPlanTests).
//
// Size: a PC says its screen in pixels and its scale (RECEIVER_CAPS). Its
// screen on the Mac gets the PC's logical size, pixels ÷ scale: text is as
// large as on the PC's own desktop, and a high-DPI laptop does not cost the
// encoder four times the pixels. A PC that says nothing gets the Mac's chosen
// size.
//
// Identity: macOS refuses a second display with the same vendor, product and
// serial number, and keeps a display's place by them (SCREENS.md S1). Each
// PC's screen gets a serial number made from the PC's device ID, so macOS puts
// it back where it was; the product number follows the width, as before
// (macOS keeps a display mode per vendor and product, whatever the serial).
//
// Sharing the encoder: all screens share one hardware encoder. On an M2 it
// carries about 400 million pixels a second, and up to about 250 million each
// screen is as fast as alone (S1). The screens together may use
// `pixelBudget`; every screen gets the same frame rate, the highest that fits:
// 120 (one screen only), 60, 45, 30. A new screen is turned away only when
// `maxScreens` show already, or when even 30 FPS each would not fit.
//
// Sharp text (ROADMAP R12): up to 1.1.1 a screen streamed at one pixel a
// point, its PC's logical size: a 1920×1080 PC at 125 % got 1536×864 pixels
// and stretched them, which blurs text. Now macOS draws a PC's screen as
// Retina (twice the pixels, as its own scaled resolutions on a Mac's built-in
// display: `retina`) at every resolution it offers — the PC's own, its pixels
// one to one, more space than that —, the capture scales that to the PC's
// pixels, and the PC shows it 1:1 (`streamSize`). The encoder then has the PC's pixels to do
// (on an M2 ~8 ms a frame at 1920×1080 instead of ~5 at 1536×864, about 4 ms
// for each million pixels), so a sharp stream has at most `sharpMaxPixels`
// (never fewer than light), and a screen streams sharp only where that costs
// no frames (`streamsSharp`): at 60 FPS or less, not on Battery Saver, and
// when all screens sharp still get the frame rate they would get light.
// =============================================================================

import Foundation
import CryptoKit

/// The key of a PC's screen (SCREENS.md S6): its device ID for its first
/// monitor (as before S6), the device ID and "#2" for its second. Rights,
/// control and the Paired PCs list stay by device; screens, their video,
/// their place while their PC reconnects (D8) and watching go by this key.
enum ScreenKey {
    static let secondSuffix = "#2"

    static func of(device: String, monitor: Int) -> String {
        monitor == 0 ? device : device + secondSuffix
    }

    /// The PC's device ID (this Mac's own screen's key stays as it is)
    static func device(of key: String) -> String {
        key.hasSuffix(secondSuffix) ? String(key.dropLast(secondSuffix.count)) : key
    }

    /// 0: the PC's first monitor, 1: its second
    static func monitor(of key: String) -> Int {
        key.hasSuffix(secondSuffix) ? 1 : 0
    }

    /// "PC A", or "PC A · 2" for its second monitor's screen
    static func label(_ pcName: String, key: String) -> String {
        monitor(of: key) == 0 ? pcName : pcName + " · 2"
    }

    /// The same PC's other screen: "device#2" for "device", and back
    static func sibling(of key: String) -> String {
        monitor(of: key) == 0 ? of(device: key, monitor: 1) : device(of: key)
    }
}

/// A screen's size in points (the virtual displays have one pixel per point)
struct ScreenSize: Hashable, Codable {
    var width: Int
    var height: Int

    /// "1920 × 1080"
    var text: String { "\(width) × \(height)" }
}

enum ScreenPlan {

    // ── Size ────────────────────────────────────────────────────────────────

    static let minWidth = 640, minHeight = 480
    static let maxWidth = 3840, maxHeight = 2160

    /// The screen made for a PC: its logical size (pixels ÷ scale), within
    /// the virtual display's limits, aspect kept, even numbers (4:2:0 video).
    /// No size from the PC (0): `fallback`, the Mac's chosen size.
    static func size(pixelsWide: Int, pixelsHigh: Int, scalePercent: Int,
                     fallback: (width: Int, height: Int)) -> (width: Int, height: Int) {
        guard pixelsWide > 0, pixelsHigh > 0 else { return fallback }
        let scale = scalePercent >= 100 ? Double(scalePercent) / 100 : 1   // 0: not said
        var w = Double(pixelsWide) / scale
        var h = Double(pixelsHigh) / scale
        let shrink = min(1, Double(maxWidth) / w, Double(maxHeight) / h)
        w *= shrink
        h *= shrink
        let grow = max(1, Double(minWidth) / w, Double(minHeight) / h)
        w *= grow
        h *= grow
        return (Int(w.rounded()) & ~1, Int(h.rounded()) & ~1)
    }

    /// The resolutions a PC's screen offers, smallest first: its own size
    /// (`automatic`, what `size` says), the PC's pixels one to one, and the
    /// usual sizes of the same shape, up to one step above those pixels. They
    /// are the modes of its virtual display: the app's Resolution menu and
    /// System Settings → Displays list the same ones.
    static func resolutions(automatic: ScreenSize, pixelsWide: Int = 0, pixelsHigh: Int = 0) -> [ScreenSize] {
        let pixels = pixelsWide > 0 && pixelsHigh > 0
            ? size(pixelsWide: pixelsWide, pixelsHigh: pixelsHigh, scalePercent: 100, fallback: (automatic.width, automatic.height))
            : (width: automatic.width, height: automatic.height)
        var sizes: Set<ScreenSize> = [automatic, ScreenSize(width: pixels.width, height: pixels.height)]
        let portrait = pixels.height > pixels.width
        let long = Double(max(pixels.width, pixels.height)), short = Double(min(pixels.width, pixels.height))
        for edge in [720, 768, 800, 864, 900, 960, 1080, 1200, 1440, 1600, 1800, 2160] {
            let other = Double(edge) * long / short
            // A whole number of 8-pixel blocks: 1280×720, 1920×1080… and no 1422×800
            guard abs(other - other.rounded()) < 0.01, Int(other.rounded()) % 8 == 0 else { continue }
            guard Double(edge) <= short * 1.35, Int(other.rounded()) <= (portrait ? maxHeight : maxWidth),
                  edge <= (portrait ? maxWidth : maxHeight) else { continue }
            let length = Int(other.rounded())
            sizes.insert(portrait ? ScreenSize(width: edge, height: length) : ScreenSize(width: length, height: edge))
        }
        return sizes.sorted { ($0.width * $0.height, $0.width) < ($1.width * $1.height, $1.width) }
    }

    // ── Identity ────────────────────────────────────────────────────────────

    static let vendor: UInt32 = 0xED5F

    /// From the width, as VirtualDisplayManager did before S2
    static func product(width: Int) -> UInt32 {
        0xED00 | UInt32(width & 0xFF)
    }

    /// The first four bytes of SHA-256 of the device ID. Never 0: that is the
    /// single display of the app before S2.
    static func serial(deviceId: String) -> UInt32 {
        let digest = Array(SHA256.hash(data: Data(deviceId.utf8)))
        let value = UInt32(digest[0]) << 24 | UInt32(digest[1]) << 16 | UInt32(digest[2]) << 8 | UInt32(digest[3])
        return value == 0 ? 1 : value
    }

    /// A serial number no screen in `taken` has (two device IDs whose
    /// numbers collide: the second one's is moved on)
    static func serial(deviceId: String, besides taken: Set<UInt32>) -> UInt32 {
        var value = serial(deviceId: deviceId)
        while taken.contains(value) { value = value == UInt32.max ? 1 : value + 1 }
        return value
    }

    // ── Sharing the encoder ─────────────────────────────────────────────────

    /// Pixels a second for all screens together (SCREENS.md S1, measured on an M2)
    static let pixelBudget = 375_000_000
    /// Up to this much, each screen is as fast as alone (S1)
    static let comfortableBudget = 250_000_000
    /// S1: four virtual displays at once work; more would only get lower frame rates
    static let maxScreens = 4
    static let lowestFps = 30

    /// The frame rate every screen gets: the highest of `maxFps` (above 60
    /// only for a single screen), 60, 45 and 30 that fits the budget. nil:
    /// not even 30 FPS each fits.
    static func framesPerSecond(screens: [(width: Int, height: Int)], maxFps: Int) -> Int? {
        let pixels = screens.reduce(0) { $0 + $1.width * $1.height }
        guard pixels > 0 else { return maxFps }
        var candidates = [60, 45, lowestFps].filter { $0 <= maxFps }
        if maxFps > 60 && screens.count == 1 { candidates.insert(maxFps, at: 0) }
        if candidates.isEmpty { candidates = [maxFps] }   // a preset below 30 (none today)
        return candidates.first { pixels * $0 <= pixelBudget }
    }

    /// SCREENS.md S5: how much of the encoder these screens use at most (0–1
    /// and more): every pixel of each at its frame rate, against the budget
    static func load(screens: [(width: Int, height: Int, fps: Int)]) -> Double {
        Double(screens.reduce(0) { $0 + $1.width * $1.height * $1.fps }) / Double(pixelBudget)
    }

    /// SCREENS.md S6: where a PC's second screen goes on this Mac, beside its
    /// first as the PC's second monitor is beside its first (RECEIVER_CAPS:
    /// side 1 right, 2 left, 3 above, 4 below; offset along that edge in the
    /// first's points), so that the pointer and a dragged window cross from one
    /// to the other as between any two displays. The offset is kept within the
    /// shared edge. nil: no side said.
    static func secondOrigin(first: CGRect, second: CGSize, side: UInt8, offset: Int32) -> CGPoint? {
        let along = CGFloat(offset)
        switch side {
        case 1, 2:   // right, left: they share a vertical edge
            let y = first.minY + min(max(along, -second.height + 1), first.height - 1)
            return CGPoint(x: side == 1 ? first.maxX : first.minX - second.width, y: y)
        case 3, 4:   // above, below: they share a horizontal edge
            let x = first.minX + min(max(along, -second.width + 1), first.width - 1)
            return CGPoint(x: x, y: side == 3 ? first.minY - second.height : first.maxY)
        default:
            return nil
        }
    }

    /// S6: where a PC's two screens go, given this Mac's other displays: the
    /// second where secondOrigin says; when another display is in that spot
    /// (the PC's second monitor is left of its first, and its first is right
    /// of this Mac's own screen), the two move as one past all the others —
    /// to the right for right and left, below for above and below — so that
    /// the pointer still crosses between them as on the PC. nil: no side said.
    static func pairOrigins(first: CGRect, second: CGSize, side: UInt8, offset: Int32,
                            others: [CGRect]) -> (first: CGPoint, second: CGPoint)? {
        guard let ideal = secondOrigin(first: first, second: second, side: side, offset: offset) else { return nil }
        let idealRect = CGRect(origin: ideal, size: second)
        func overlaps(_ a: CGRect, _ b: CGRect) -> Bool {   // touching is not overlapping
            a.minX < b.maxX && b.minX < a.maxX && a.minY < b.maxY && b.minY < a.maxY
        }
        guard others.contains(where: { overlaps($0, idealRect) }) else { return (first.origin, ideal) }
        // The pair as one block, the second where it is relative to the first
        let dx = ideal.x - first.minX, dy = ideal.y - first.minY
        let block = first.union(idealRect)
        var origin = first.origin
        if side == 1 || side == 2 {
            origin.x = (others.map(\.maxX).max() ?? block.minX) + (first.minX - block.minX)
        } else {
            origin.y = (others.map(\.maxY).max() ?? block.minY) + (first.minY - block.minY)
        }
        return (origin, CGPoint(x: origin.x + dx, y: origin.y + dy))
    }

    // ── Sharp text (ROADMAP R12) ────────────────────────────────────────────

    /// A picture of `shape` on the PC's screen of `pc` pixels: as large as
    /// fits, its shape kept (pixels, not rounded)
    static func fitted(_ shape: ScreenSize, into pc: ScreenSize) -> (width: Double, height: Double) {
        guard shape.width > 0, shape.height > 0 else { return (Double(pc.width), Double(pc.height)) }
        let k = min(Double(pc.width) / Double(shape.width), Double(pc.height) / Double(shape.height))
        return (Double(shape.width) * k, Double(shape.height) * k)
    }

    /// The most pixels a sharp stream has: on an M2 about 9 ms a frame to
    /// encode, which leaves room at 60 FPS (a 2880×1800 PC at 200 % would take
    /// some 20 ms: it gets 1920×1200 worth, stretched the rest by the PC)
    static let sharpMaxPixels = 1920 * 1200

    /// The largest Retina picture asked for: macOS switched to Retina screens
    /// of 1706×960, 2048×1152 and 2560×1440 points (up to 5120×2880 pixels)
    /// and refused a Retina 3840×2160 (`screens-bench.sh sharpness`)
    static let retinaLimit = ScreenSize(width: 5120, height: 2880)

    /// Whether a screen of `size` points is drawn as Retina for a PC whose
    /// screen has `pc` pixels: at every size whose Retina picture macOS takes
    /// (`retinaLimit`), whatever the PC's scale. Text is then drawn at twice
    /// the pixels and scaled to the PC's, as on a Mac's built-in display: at
    /// the PC's own size, with its pixels one to one (2 : 1), and with more
    /// space than its pixels. No size from the PC (an older receiver, which
    /// gets the points): no.
    static func retina(size: ScreenSize, pc: ScreenSize?) -> Bool {
        guard let pc, pc.width > 0, pc.height > 0, size.width > 0, size.height > 0 else { return false }
        return size.width * 2 <= retinaLimit.width && size.height * 2 <= retinaLimit.height
    }

    /// The size a display is captured and streamed at: `points` its size,
    /// `pixels` its picture (twice the points for a Retina mode), `pc` the PC's
    /// screen. Sharp: as many pixels as the PC shows of it, at most the
    /// display's own and `sharpMaxPixels` (but never fewer than light); light:
    /// at most one pixel a point (as up to 1.1.1). Never more than the PC
    /// shows, even numbers (4:2:0 video). No size from the PC (an older
    /// receiver): the points.
    static func streamSize(points: ScreenSize, pixels: ScreenSize, pc: ScreenSize?, sharp: Bool) -> ScreenSize {
        func even(_ w: Double, _ h: Double) -> ScreenSize {
            ScreenSize(width: max(2, Int(w.rounded()) & ~1), height: max(2, Int(h.rounded()) & ~1))
        }
        guard points.width > 0, points.height > 0 else { return points }
        guard let pc, pc.width > 0, pc.height > 0 else { return even(Double(points.width), Double(points.height)) }
        let (w, h) = fitted(points, into: pc)
        let light = min(1, Double(points.width) / w, Double(points.height) / h)
        var k = light
        if sharp {
            let cap = ScreenSize(width: max(pixels.width, points.width), height: max(pixels.height, points.height))
            k = min(1, Double(cap.width) / w, Double(cap.height) / h)
            let area = w * h * k * k
            if area > Double(sharpMaxPixels) { k = max(light, k * (Double(sharpMaxPixels) / area).squareRoot()) }
        }
        return even(w * k, h * k)
    }

    /// The pixels a screen of `points` gets when it is drawn as Retina for this PC, else its points
    static func plannedPixels(points: ScreenSize, pc: ScreenSize?, sharp: Bool) -> ScreenSize {
        sharp && retina(size: points, pc: pc) ? ScreenSize(width: points.width * 2, height: points.height * 2) : points
    }

    /// Whether the screens stream sharp: `fps`, the most any of them streams
    /// at, is 60 or less (above, the encoder needs its time: SMOOTHNESS.md
    /// step 7), not Battery Saver, and the screens at their sharp sizes still
    /// get that frame rate from the shared encoder, as at their light sizes.
    static func streamsSharp(preset: QualityPreset, fps: Int,
                             sharp: [(width: Int, height: Int)], light: [(width: Int, height: Int)]) -> Bool {
        guard preset != .batterySaver, fps <= 60 else { return false }
        return framesPerSecond(screens: sharp, maxFps: fps) == framesPerSecond(screens: light, maxFps: fps)
    }

    /// May one more screen of this size show besides `screens`?
    static func fits(_ newcomer: (width: Int, height: Int), besides screens: [(width: Int, height: Int)]) -> Bool {
        screens.count < maxScreens && framesPerSecond(screens: screens + [newcomer], maxFps: lowestFps) != nil
    }
}
