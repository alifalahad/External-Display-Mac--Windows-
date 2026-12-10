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

    /// May one more screen of this size show besides `screens`?
    static func fits(_ newcomer: (width: Int, height: Int), besides screens: [(width: Int, height: Int)]) -> Bool {
        screens.count < maxScreens && framesPerSecond(screens: screens + [newcomer], maxFps: lowestFps) != nil
    }
}
