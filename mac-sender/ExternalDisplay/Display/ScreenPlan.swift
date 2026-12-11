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

    /// May one more screen of this size show besides `screens`?
    static func fits(_ newcomer: (width: Int, height: Int), besides screens: [(width: Int, height: Int)]) -> Bool {
        screens.count < maxScreens && framesPerSecond(screens: screens + [newcomer], maxFps: lowestFps) != nil
    }
}
