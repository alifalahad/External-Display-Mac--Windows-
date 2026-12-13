// =============================================================================
// AppIcon.swift — The logo, drawn: a Mac's desktop carried on to a PC's screen
// =============================================================================
// One drawing for both apps. A laptop in front of a larger monitor, one
// wallpaper across both screens: the Mac's desktop continued on the PC's.
//   mac      the macOS icon: a squircle on Apple's 1024 grid (824 wide), with
//            its shadow (packaging/mac/AppIcon.icns)
//   windows  the Windows icon: a rounded tile filling the square
//            (windows-receiver/res/ExternalDisplay.ico)
// packaging/icon/make-icons.sh renders both files from this drawing. Run from
// Xcode (no icon in its bundle), the app shows it as its Dock icon itself.
// Plain shapes only: no company's logo.
// =============================================================================

import AppKit

enum AppIcon {

    enum Style {
        case mac
        case windows
    }

    /// The logo, `pixels` wide and high (sRGB, transparent around it)
    static func image(pixels: Int, style: Style) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.setShouldAntialias(true)
        draw(in: ctx, size: CGFloat(pixels), style: style)
        return ctx.makeImage()
    }

    /// The Dock's icon while the app runs without one in its bundle (from Xcode)
    static func applicationImage() -> NSImage? {
        image(pixels: 1024, style: .mac).map { NSImage(cgImage: $0, size: NSSize(width: 512, height: 512)) }
    }

    // ── The drawing ─────────────────────────────────────────────────────────

    private static func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }

    private static func gradient(_ colors: [CGColor], _ locations: [CGFloat]? = nil) -> CGGradient {
        CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: locations)!
    }

    /// Apple's icon shape: a superellipse (n = 5) in the rectangle
    private static func squircle(_ r: CGRect) -> CGPath {
        let path = CGMutablePath()
        let n = 5.0, steps = 360
        for i in 0...steps {
            let a = Double(i) / Double(steps) * 2 * .pi
            let c = cos(a), s = sin(a)
            let x = pow(abs(c), 2 / n) * (c < 0 ? -1 : 1), y = pow(abs(s), 2 / n) * (s < 0 ? -1 : 1)
            let p = CGPoint(x: r.midX + CGFloat(x) * r.width / 2, y: r.midY + CGFloat(y) * r.height / 2)
            if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
        }
        path.closeSubpath()
        return path
    }

    private static func rounded(_ r: CGRect, _ radius: CGFloat) -> CGPath {
        CGPath(roundedRect: r, cornerWidth: min(radius, r.width / 2), cornerHeight: min(radius, r.height / 2), transform: nil)
    }

    /// Fill a path with a gradient from `from` to `to` (points)
    private static func fill(_ ctx: CGContext, _ path: CGPath, _ g: CGGradient, from: CGPoint, to: CGPoint) {
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        ctx.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.restoreGState()
    }

    static func draw(in ctx: CGContext, size: CGFloat, style: Style) {
        ctx.saveGState()
        ctx.translateBy(x: 0, y: size)
        ctx.scaleBy(x: 1, y: -1)   // y down: the numbers below read top to bottom

        let tile: CGRect, shape: CGPath
        switch style {
        case .mac:
            let side = size * 824 / 1024
            tile = CGRect(x: (size - side) / 2, y: (size - side) / 2, width: side, height: side)
            shape = squircle(tile)
            // The shadow macOS icons carry, below the shape
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -size * 12 / 1024), blur: size * 28 / 1024,
                          color: color(0x000000, 0.32))
            ctx.addPath(shape)
            ctx.setFillColor(color(0x3E63F0))
            ctx.fillPath()
            ctx.restoreGState()
        case .windows:
            tile = CGRect(x: 0, y: 0, width: size, height: size).insetBy(dx: size * 0.035, dy: size * 0.035)
            shape = rounded(tile, tile.width * 0.2)
        }
        let small = size <= 40

        // The tile: blue to violet, lighter at the top
        ctx.saveGState()
        ctx.addPath(shape)
        ctx.clip()
        ctx.drawLinearGradient(gradient([color(0x4D8DFF), color(0x4A5BF2), color(0x6A3FE0)], [0, 0.55, 1]),
                               start: CGPoint(x: tile.minX, y: tile.minY), end: CGPoint(x: tile.maxX, y: tile.maxY),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.drawLinearGradient(gradient([color(0xFFFFFF, 0.22), color(0xFFFFFF, 0)]),
                               start: CGPoint(x: tile.midX, y: tile.minY), end: CGPoint(x: tile.midX, y: tile.midY),
                               options: [])
        // Small sizes: the devices a little larger, so they stay legible
        if size <= 24 {
            ctx.translateBy(x: tile.midX, y: tile.midY)
            ctx.scaleBy(x: 1.12, y: 1.12)
            ctx.translateBy(x: -tile.midX, y: -tile.midY)
        }
        devices(ctx, tile: tile, small: small)
        ctx.restoreGState()

        // A fine light edge (macOS icons have one)
        if style == .mac && !small {
            ctx.addPath(shape)
            ctx.setStrokeColor(color(0xFFFFFF, 0.18))
            ctx.setLineWidth(max(1, size * 2 / 1024))
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    /// The monitor behind (the PC's screen) and the laptop in front (the Mac), one wallpaper across
    private static func devices(_ ctx: CGContext, tile t: CGRect, small: Bool) {
        let S = t.width
        func p(_ u: CGFloat, _ v: CGFloat) -> CGPoint { CGPoint(x: t.minX + u * S, y: t.minY + v * S) }
        func r(_ u0: CGFloat, _ v0: CGFloat, _ u1: CGFloat, _ v1: CGFloat) -> CGRect {
            CGRect(x: t.minX + u0 * S, y: t.minY + v0 * S, width: (u1 - u0) * S, height: (v1 - v0) * S)
        }
        let line = max(1, S * 0.004)
        let body = gradient([color(0xF7F9FC), color(0xD5DBE6)])
        let darkBody = gradient([color(0xE3E8F0), color(0xAEB7C6)])
        let shadow = color(0x10144A, 0.35)

        // ── The monitor ──
        let monitor = r(0.33, 0.20, 0.90, 0.635)
        let neck = r(0.585, 0.60, 0.635, 0.735)
        let foot = rounded(r(0.49, 0.715, 0.73, 0.75), S * 0.015)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -S * 0.012), blur: S * 0.035, color: shadow)
        fill(ctx, foot, darkBody, from: p(0, 0.715), to: p(0, 0.75))
        fill(ctx, rounded(neck, S * 0.006), darkBody, from: p(0.585, 0), to: p(0.635, 0))
        fill(ctx, rounded(monitor, S * 0.045), body, from: p(0, 0.20), to: p(0, 0.635))
        ctx.restoreGState()
        if !small {
            ctx.addPath(rounded(monitor, S * 0.045))
            ctx.setStrokeColor(color(0x000000, 0.10))
            ctx.setLineWidth(line)
            ctx.strokePath()
        }
        let monitorScreen = monitor.insetBy(dx: S * 0.026, dy: S * 0.026)
        wallpaper(ctx, in: rounded(monitorScreen, S * 0.022), tile: t, small: small)

        // ── The laptop ──
        let lid = r(0.12, 0.405, 0.585, 0.705)
        let deck = CGMutablePath()
        deck.move(to: p(0.085, 0.705))
        deck.addLine(to: p(0.62, 0.705))
        deck.addLine(to: p(0.655, 0.74))
        deck.addQuadCurve(to: p(0.635, 0.755), control: p(0.66, 0.755))
        deck.addLine(to: p(0.07, 0.755))
        deck.addQuadCurve(to: p(0.05, 0.74), control: p(0.045, 0.755))
        deck.closeSubpath()
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -S * 0.014), blur: S * 0.04, color: shadow)
        fill(ctx, rounded(lid, S * 0.035), body, from: p(0, 0.405), to: p(0, 0.705))
        fill(ctx, deck, darkBody, from: p(0, 0.705), to: p(0, 0.755))
        ctx.restoreGState()
        if !small {
            ctx.addPath(rounded(lid, S * 0.035))
            ctx.setStrokeColor(color(0x000000, 0.10))
            ctx.setLineWidth(line)
            ctx.strokePath()
            // The thumb notch at the deck's front edge
            ctx.addPath(rounded(r(0.31, 0.705, 0.40, 0.716), S * 0.006))
            ctx.setFillColor(color(0x000000, 0.12))
            ctx.fillPath()
        }
        let lidScreen = CGRect(x: lid.minX + S * 0.022, y: lid.minY + S * 0.022,
                               width: lid.width - S * 0.044, height: lid.height - S * 0.044)
        wallpaper(ctx, in: rounded(lidScreen, S * 0.016), tile: t, small: small)
    }

    /// One wallpaper for both screens, in the tile's coordinates: what one screen shows, the other continues
    private static func wallpaper(_ ctx: CGContext, in screen: CGPath, tile t: CGRect, small: Bool) {
        let S = t.width
        func p(_ u: CGFloat, _ v: CGFloat) -> CGPoint { CGPoint(x: t.minX + u * S, y: t.minY + v * S) }
        ctx.saveGState()
        ctx.addPath(screen)
        ctx.clip()
        // Night sky
        ctx.drawLinearGradient(gradient([color(0x0B1546), color(0x1D2C78)]), start: p(0, 0.2), end: p(0, 0.7),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        // A wave of light across both screens
        func wave(_ base: CGFloat, _ height: CGFloat, _ cycles: CGFloat, _ phase: CGFloat) -> CGPath {
            let path = CGMutablePath()
            path.move(to: p(0, 1))
            for i in 0...120 {
                let u = CGFloat(i) / 120
                path.addLine(to: p(u, base + height * sin(2 * .pi * (cycles * u + phase))))
            }
            path.addLine(to: p(1, 1))
            path.closeSubpath()
            return path
        }
        fill(ctx, wave(0.52, 0.06, 0.95, 0.12), gradient([color(0x3FE6FF), color(0x6F8CFF), color(0xB06BFF)]),
             from: p(0.1, 0), to: p(0.9, 0))
        if !small {
            // A soft glow high on the right: the monitor's sky
            ctx.drawRadialGradient(gradient([color(0x7C8CFF, 0.45), color(0x7C8CFF, 0)]), startCenter: p(0.74, 0.30),
                                   startRadius: 0, endCenter: p(0.74, 0.30), endRadius: S * 0.30, options: [])
            fill(ctx, wave(0.585, 0.045, 1.3, 0.62), gradient([color(0xFFFFFF, 0.30), color(0xFFFFFF, 0.12)]),
                 from: p(0, 0.5), to: p(0, 0.7))
            // Light from the top left of each screen
            ctx.drawLinearGradient(gradient([color(0xFFFFFF, 0.10), color(0xFFFFFF, 0)]), start: p(0.1, 0.2),
                                   end: p(0.5, 0.5), options: [])
        }
        ctx.restoreGState()
    }
}
