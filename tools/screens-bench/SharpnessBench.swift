// =============================================================================
// SharpnessBench.swift — How sharp text reaches a PC (screens-bench sharpness)
// =============================================================================
// ROADMAP R12. The case: a 1920×1080 PC at 125 % (its logical size 1536×864).
//   sharpness codec    offline, nothing on screen, no permission. A page of
//                      text (sidebar, body text, small grey text, coloured
//                      text, code, a table) drawn as macOS draws it, taken to
//                      the PC each way — 1× stretched by the PC (up to 1.1.1),
//                      1× stretched bicubic, Retina scaled to the PC's pixels
//                      and shown 1:1 — through the app's own encoder and back
//                      through a decoder, against the best picture at the PC's
//                      pixels (the 2× page, Lanczos). Pictures of a part of
//                      the page, enlarged 3×, in --shots.
//   sharpness speed    offline: encode time of both sizes, the app's session
//                      settings against the same with one reference frame
//   sharpness screen   Screen Recording, temporary displays (about a minute):
//                      the modes macOS offers a virtual display with hiDPI,
//                      the page drawn live on a Retina screen and captured at
//                      the PC's pixels, at the full Retina pixels and at 1×
//   sharpness latency  the same: the largest Retina screens macOS switches to
//                      (VirtualDisplayManager), and the time from a change on a
//                      PC's screen to its captured frame, Retina or 1×, at 60
//                      or 120 Hz
// Results: docs/PERFORMANCE.md (Sharp text).
// =============================================================================

import AppKit
import CoreImage
import CoreMedia
import CoreVideo
import ScreenCaptureKit
import VideoToolbox

// ── A page of text, drawn as macOS draws it ─────────────────────────────────

/// BGRA (premultiplied, sRGB), `width` × `height` points at `scale` pixels a point
struct Bitmap {
    let width: Int, height: Int
    var pixels: [UInt8]   // B G R A

    init(width: Int, height: Int, pixels: [UInt8]) {
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    init(_ image: CGImage) {
        width = image.width
        height = image.height
        pixels = [UInt8](repeating: 0, count: width * height * 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        pixels.withUnsafeMutableBytes { raw in
            let ctx = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: width * 4, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
            ctx.interpolationQuality = .none
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    var image: CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    func channel(_ x: Int, _ y: Int, _ c: Int) -> Double {
        Double(pixels[(min(max(y, 0), height - 1) * width + min(max(x, 0), width - 1)) * 4 + c])
    }
}

/// The page: a window's content as on a Mac — sidebar, text in several sizes
/// and colours, code, a table. `shift` moves the content (another page).
func drawPage(width: Int, height: Int, scale: CGFloat, shift: CGFloat = 0) -> CGImage {
    let pw = Int((CGFloat(width) * scale).rounded()), ph = Int((CGFloat(height) * scale).rounded())
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: pw * 4, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    ctx.scaleBy(x: scale, y: scale)
    ctx.translateBy(x: 0, y: CGFloat(height))
    ctx.scaleBy(x: 1, y: -1)
    let previous = NSGraphicsContext.current
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
    defer { NSGraphicsContext.current = previous }
    drawPageContent(width: width, height: height, shift: shift)
    return ctx.makeImage()!
}

/// The page's content, in points, into the current (flipped) graphics context
func drawPageContent(width: Int, height: Int, shift: CGFloat = 0) {
    func rgb(_ hex: Int) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
    func fill(_ color: NSColor, _ rect: NSRect) { color.setFill(); rect.fill() }
    func text(_ s: String, _ x: CGFloat, _ y: CGFloat, _ font: NSFont, _ color: NSColor, width w: CGFloat = 2000) {
        NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color])
            .draw(with: NSRect(x: x, y: y, width: w, height: 400), options: [.usesLineFragmentOrigin])
    }

    fill(.white, NSRect(x: 0, y: 0, width: width, height: height))
    // Sidebar
    let side: CGFloat = 220
    fill(rgb(0xF2F2F7), NSRect(x: 0, y: 0, width: side, height: CGFloat(height)))
    fill(rgb(0xD1D1D6), NSRect(x: side, y: 0, width: 1, height: CGFloat(height)))
    let items = ["Documents", "Downloads", "Desktop", "Applications", "Pictures", "Music", "Projects",
                 "Shared with me", "Recent", "Tags", "Archive", "Notes"]
    for (i, item) in items.enumerated() {
        let y = 52 + CGFloat(i) * 28 + shift
        if i == 2 {
            let selection = NSBezierPath(roundedRect: NSRect(x: 10, y: y - 4, width: side - 20, height: 24), xRadius: 6, yRadius: 6)
            rgb(0x0A84FF).setFill()
            selection.fill()
        }
        text(item, 34, y, .systemFont(ofSize: 13), i == 2 ? .white : rgb(0x1D1D1F))
        let dot = NSBezierPath(ovalIn: NSRect(x: 16, y: y + 3, width: 10, height: 10))
        (i == 2 ? NSColor.white : rgb(0x8E8E93)).setFill()
        dot.fill()
    }
    // Body
    let left = side + 32, right = CGFloat(width) - 32, wide = right - left
    var y = 28 + shift
    text("Quarterly results and the plan for next year", left, y, .systemFont(ofSize: 22, weight: .semibold), rgb(0x1D1D1F))
    y += 36
    text("Updated 12 December · 4 min read · Shared with 6 people", left, y, .systemFont(ofSize: 11), rgb(0x86868B))
    y += 26
    let paragraph = "The second half of the year brought steady growth in every region. Orders rose by 14 percent, "
        + "returns fell to their lowest level in three years, and the new warehouse cut delivery times from four days "
        + "to two. Most of the gain came from repeat customers, who now account for more than half of all sales. "
        + "Small text like this must stay crisp on the PC: thin strokes, round letters such as e, o and a, and "
        + "punctuation; it is where a soft picture shows first."
    text(paragraph, left, y, .systemFont(ofSize: 13), rgb(0x1D1D1F), width: wide)
    y += 92
    text("Red: 3 invoices are overdue.  Blue: open the full report.  Green: all checks passed.  Purple: draft.",
         left, y, .systemFont(ofSize: 13), rgb(0xD70015), width: wide)
    let colored = [("Red", 0xD70015), ("Blue", 0x0040DD), ("Green", 0x248A3D), ("Purple", 0x8944AB), ("Orange", 0xC93400)]
    y += 26
    var x = left
    for (word, hex) in colored {
        text(word + " text on white", x, y, .systemFont(ofSize: 12), rgb(hex))
        x += 150
    }
    y += 30
    // Code, light and dark
    fill(rgb(0xF5F5F7), NSRect(x: left, y: y, width: wide / 2 - 8, height: 118))
    let code = "func encode(_ frame: Frame) -> Data {\n    let size = frame.width * frame.height\n    guard size > 0 else { return Data() }\n    return compressor.run(frame, quality: 0.92)\n}"
    text(code, left + 10, y + 10, .monospacedSystemFont(ofSize: 12, weight: .regular), rgb(0x1D1D1F))
    fill(rgb(0x1E1E1E), NSRect(x: left + wide / 2 + 8, y: y, width: wide / 2 - 8, height: 118))
    let dark = NSMutableAttributedString()
    for (part, hex) in [("let ", 0xFC5FA3), ("frames", 0xFFFFFF), (" = ", 0xFFFFFF), ("120", 0xD0BF69), ("\n", 0xFFFFFF),
                        ("// a comment in grey\n", 0x6C7986), ("print", 0x67B7A4), ("(", 0xFFFFFF), ("\"crisp text\"", 0xFC6A5D),
                        (")\n", 0xFFFFFF), ("if ", 0xFC5FA3), ("ok ", 0xFFFFFF), ("{ ", 0xFFFFFF), ("send", 0x67B7A4),
                        ("() }", 0xFFFFFF)] {
        dark.append(NSAttributedString(string: part, attributes: [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
                                                                  .foregroundColor: rgb(hex)]))
    }
    dark.draw(with: NSRect(x: left + wide / 2 + 18, y: y + 10, width: wide / 2 - 30, height: 110), options: [.usesLineFragmentOrigin])
    y += 136
    // A table with hairlines
    let columns = ["Region", "Orders", "Returns", "Delivery", "Change"]
    let rows = [["North", "12,480", "1.2 %", "2.1 days", "+14 %"], ["South", "9,315", "0.9 %", "1.8 days", "+11 %"],
                ["East", "7,702", "1.6 %", "2.4 days", "+6 %"], ["West", "10,066", "1.1 %", "2.0 days", "+17 %"]]
    let cell = wide / CGFloat(columns.count)
    for (c, title) in columns.enumerated() {
        text(title, left + CGFloat(c) * cell + 6, y, .systemFont(ofSize: 12, weight: .semibold), rgb(0x1D1D1F))
    }
    y += 22
    for row in rows {
        fill(rgb(0xD1D1D6), NSRect(x: left, y: y - 3, width: wide, height: 1))
        for (c, value) in row.enumerated() {
            text(value, left + CGFloat(c) * cell + 6, y + 2, .systemFont(ofSize: 12), c == 4 ? rgb(0x248A3D) : rgb(0x3A3A3C))
        }
        y += 24
    }
    y += 12
    let more = "Next year the team will open two more warehouses, move the billing system to the new platform, and "
        + "hire twelve people for customer support. The details of each project follow on the next pages, with the "
        + "budget, the schedule and the people responsible. Comments are welcome until the end of the month."
    text(more, left, y, .systemFont(ofSize: 13), rgb(0x1D1D1F), width: wide)
    y += 70
    text("Fine print at 10 pt: figures are rounded; totals may differ by one. Internal use only. Version 3.2 (build 1187).",
         left, y, .systemFont(ofSize: 10), rgb(0x6E6E73), width: wide)
}

// ── Scaling: as the PC's renderer did, as it could, and the best possible ───

/// Bilinear, pixel centres aligned (Direct3D's linear sampler, no mipmaps)
func scaleBilinear(_ src: Bitmap, to w: Int, _ h: Int) -> Bitmap {
    var out = [UInt8](repeating: 255, count: w * h * 4)
    let sx = Double(src.width) / Double(w), sy = Double(src.height) / Double(h)
    for y in 0..<h {
        let fy = (Double(y) + 0.5) * sy - 0.5
        let y0 = Int(fy.rounded(.down)), ty = fy - Double(y0)
        for x in 0..<w {
            let fx = (Double(x) + 0.5) * sx - 0.5
            let x0 = Int(fx.rounded(.down)), tx = fx - Double(x0)
            for c in 0..<3 {
                let a = src.channel(x0, y0, c) * (1 - tx) + src.channel(x0 + 1, y0, c) * tx
                let b = src.channel(x0, y0 + 1, c) * (1 - tx) + src.channel(x0 + 1, y0 + 1, c) * tx
                out[(y * w + x) * 4 + c] = UInt8(clamping: Int((a * (1 - ty) + b * ty).rounded()))
            }
        }
    }
    return Bitmap(width: w, height: h, pixels: out)
}

/// Catmull-Rom bicubic, pixel centres aligned (the PC's sharper filter)
func scaleBicubic(_ src: Bitmap, to w: Int, _ h: Int) -> Bitmap {
    func weight(_ t: Double) -> Double {
        let a = abs(t)
        if a < 1 { return 1.5 * a * a * a - 2.5 * a * a + 1 }
        if a < 2 { return -0.5 * a * a * a + 2.5 * a * a - 4 * a + 2 }
        return 0
    }
    var out = [UInt8](repeating: 255, count: w * h * 4)
    let sx = Double(src.width) / Double(w), sy = Double(src.height) / Double(h)
    for y in 0..<h {
        let fy = (Double(y) + 0.5) * sy - 0.5
        let y0 = Int(fy.rounded(.down))
        let wy = (-1...2).map { weight(fy - Double(y0 + $0)) }
        for x in 0..<w {
            let fx = (Double(x) + 0.5) * sx - 0.5
            let x0 = Int(fx.rounded(.down))
            let wx = (-1...2).map { weight(fx - Double(x0 + $0)) }
            for c in 0..<3 {
                var sum = 0.0
                for j in 0..<4 {
                    var row = 0.0
                    for i in 0..<4 { row += src.channel(x0 + i - 1, y0 + j - 1, c) * wx[i] }
                    sum += row * wy[j]
                }
                out[(y * w + x) * 4 + c] = UInt8(clamping: Int(sum.rounded()))
            }
        }
    }
    return Bitmap(width: w, height: h, pixels: out)
}

/// Lanczos (Core Image): the best picture at the PC's pixels
func scaleLanczos(_ image: CGImage, to w: Int, _ h: Int) -> Bitmap {
    let input = CIImage(cgImage: image)
    let filter = CIFilter(name: "CILanczosScaleTransform")!
    filter.setValue(input, forKey: kCIInputImageKey)
    filter.setValue(Double(h) / Double(image.height), forKey: kCIInputScaleKey)
    filter.setValue(Double(w) / Double(image.width) / (Double(h) / Double(image.height)), forKey: kCIInputAspectRatioKey)
    let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      .outputColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
    let output = filter.outputImage!.cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
    return Bitmap(context.createCGImage(output, from: CGRect(x: 0, y: 0, width: w, height: h))!)
}

// ── YCbCr 4:2:0, full range, BT.709: what ScreenCaptureKit hands the encoder ─

func nv12(_ b: Bitmap) -> CVPixelBuffer {
    var out: CVPixelBuffer?
    let attributes: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]]
    CVPixelBufferCreate(nil, b.width, b.height, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, attributes as CFDictionary, &out)
    let buffer = out!
    CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
    CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
    CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
    CVPixelBufferLockBaseAddress(buffer, [])
    let yPlane = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!.assumingMemoryBound(to: UInt8.self)
    let yRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
    let cPlane = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)!.assumingMemoryBound(to: UInt8.self)
    let cRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
    for y in 0..<b.height {
        for x in 0..<b.width {
            let i = (y * b.width + x) * 4
            let luma = 0.2126 * Double(b.pixels[i + 2]) + 0.7152 * Double(b.pixels[i + 1]) + 0.0722 * Double(b.pixels[i])
            yPlane[y * yRow + x] = UInt8(clamping: Int(luma.rounded()))
        }
    }
    for y in stride(from: 0, to: b.height - 1, by: 2) {
        for x in stride(from: 0, to: b.width - 1, by: 2) {
            var cb = 0.0, cr = 0.0
            for (dx, dy) in [(0, 0), (1, 0), (0, 1), (1, 1)] {
                let i = ((y + dy) * b.width + x + dx) * 4
                let r = Double(b.pixels[i + 2]), g = Double(b.pixels[i + 1]), bl = Double(b.pixels[i])
                let luma = 0.2126 * r + 0.7152 * g + 0.0722 * bl
                cb += (bl - luma) / 1.8556
                cr += (r - luma) / 1.5748
            }
            cPlane[(y / 2) * cRow + x] = UInt8(clamping: Int((128 + cb / 4).rounded()))
            cPlane[(y / 2) * cRow + x + 1] = UInt8(clamping: Int((128 + cr / 4).rounded()))
        }
    }
    CVPixelBufferUnlockBaseAddress(buffer, [])
    return buffer
}

/// Back to RGB as the PC's shader does it (chroma: bilinear, centred)
func rgb(fromNV12 buffer: CVPixelBuffer) -> Bitmap {
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
    let yPlane = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!.assumingMemoryBound(to: UInt8.self)
    let yRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
    let cPlane = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)!.assumingMemoryBound(to: UInt8.self)
    let cRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
    let cw = w / 2, ch = h / 2
    func chroma(_ cx: Int, _ cy: Int, _ k: Int) -> Double {
        Double(cPlane[min(max(cy, 0), ch - 1) * cRow + min(max(cx, 0), cw - 1) * 2 + k]) - 128
    }
    var out = [UInt8](repeating: 255, count: w * h * 4)
    for y in 0..<h {
        let fy = (Double(y) + 0.5) / 2 - 0.5
        let y0 = Int(fy.rounded(.down)), ty = fy - Double(y0)
        for x in 0..<w {
            let fx = (Double(x) + 0.5) / 2 - 0.5
            let x0 = Int(fx.rounded(.down)), tx = fx - Double(x0)
            var c = [0.0, 0.0]
            for k in 0..<2 {
                let a = chroma(x0, y0, k) * (1 - tx) + chroma(x0 + 1, y0, k) * tx
                let b = chroma(x0, y0 + 1, k) * (1 - tx) + chroma(x0 + 1, y0 + 1, k) * tx
                c[k] = a * (1 - ty) + b * ty
            }
            let luma = Double(yPlane[y * yRow + x])
            let i = (y * w + x) * 4
            out[i + 2] = UInt8(clamping: Int((luma + 1.5748 * c[1]).rounded()))
            out[i + 1] = UInt8(clamping: Int((luma - 0.1873 * c[0] - 0.4681 * c[1]).rounded()))
            out[i] = UInt8(clamping: Int((luma + 1.8556 * c[0]).rounded()))
        }
    }
    return Bitmap(width: w, height: h, pixels: out)
}

/// PSNR (dB) of the brightness, against the reference
func psnr(_ a: Bitmap, _ b: Bitmap) -> Double {
    guard a.width == b.width, a.height == b.height else { return 0 }
    var sum = 0.0
    for i in stride(from: 0, to: a.pixels.count, by: 4) {
        let la = 0.2126 * Double(a.pixels[i + 2]) + 0.7152 * Double(a.pixels[i + 1]) + 0.0722 * Double(a.pixels[i])
        let lb = 0.2126 * Double(b.pixels[i + 2]) + 0.7152 * Double(b.pixels[i + 1]) + 0.0722 * Double(b.pixels[i])
        sum += (la - lb) * (la - lb)
    }
    let mse = sum / Double(a.width * a.height)
    return mse <= 0 ? 99 : 10 * log10(255 * 255 / mse)
}

// ── Through the encoder and back ────────────────────────────────────────────

final class FrameDecoder {
    private var session: VTDecompressionSession?

    func decode(_ sample: CMSampleBuffer) -> CVPixelBuffer? {
        if session == nil {
            guard let format = CMSampleBufferGetFormatDescription(sample) else { return nil }
            let attributes: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
            var made: VTDecompressionSession?
            VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: nil,
                                         imageBufferAttributes: attributes as CFDictionary, outputCallback: nil,
                                         decompressionSessionOut: &made)
            session = made
        }
        guard let session else { return nil }
        var result: CVPixelBuffer?
        VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { _, _, image, _, _ in
            result = image
        }
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        return result
    }

    deinit { if let session { VTDecompressionSessionInvalidate(session) } }
}

/// One encoder, fed one frame at a time at the stream's pace; each output decoded
final class CodecRun {
    let fps: Int
    private let encoder: VideoEncoder
    private let decoder = FrameDecoder()
    private var frame: Int64 = 0
    private let done = DispatchSemaphore(value: 0)
    private var last: (sample: CMSampleBuffer, timing: FrameTiming)?

    init(width: Int, height: Int, fps: Int, bitrate: Int) throws {
        self.fps = fps
        (encoder, _) = try makeEncoder(width: width, height: height, fps: fps, bitrate: bitrate)
        encoder.onEncodedFrame = { [weak self] sample, _, timing in
            self?.last = (sample, timing)
            self?.done.signal()
        }
    }

    /// Encode, wait for it, decode: (bytes, encode ms, the picture the PC gets)
    func run(_ buffer: CVPixelBuffer, decode: Bool = true) -> (bytes: Int, ms: Double, picture: CVPixelBuffer?) {
        let started = CACurrentMediaTime()
        encoder.encode(pixelBuffer: buffer, presentationTime: CMTime(value: frame, timescale: CMTimeScale(fps)),
                       duration: CMTime(value: 1, timescale: CMTimeScale(fps)), captureUs: HostClock.nowUs(), captureIsReal: true)
        frame += 1
        guard done.wait(timeout: .now() + 2) == .success, let (sample, timing) = last else { return (0, 0, nil) }
        let bytes = CMSampleBufferGetDataBuffer(sample).map { CMBlockBufferGetDataLength($0) } ?? 0
        // Every frame goes through the decoder (it needs them all); the picture only when asked
        let picture = decoder.decode(sample)
        // The next frame no sooner than a frame time later, as a capture would bring it
        let rest = 1.0 / Double(fps) - (CACurrentMediaTime() - started)
        if rest > 0 { Thread.sleep(forTimeInterval: rest) }
        return (bytes, timing.encodeLatencyMs, decode ? picture : nil)
    }

    func stop() { encoder.stop() }
}

// ── The run ─────────────────────────────────────────────────────────────────

/// A part of the picture, enlarged 3× (each pixel a 3×3 block)
func crop(_ b: Bitmap, x: Int, y: Int, w: Int, h: Int, zoom: Int = 3) -> Bitmap {
    var out = [UInt8](repeating: 255, count: w * zoom * h * zoom * 4)
    for yy in 0..<(h * zoom) {
        for xx in 0..<(w * zoom) {
            let sx = min(b.width - 1, x + xx / zoom), sy = min(b.height - 1, y + yy / zoom)
            for c in 0..<4 { out[(yy * w * zoom + xx) * 4 + c] = b.pixels[(sy * b.width + sx) * 4 + c] }
        }
    }
    return Bitmap(width: w * zoom, height: h * zoom, pixels: out)
}

/// Pictures one above the other, each with its name
func column(_ parts: [(String, Bitmap)]) -> Bitmap {
    let label = 22
    let w = parts.map(\.1.width).max() ?? 1
    let h = parts.reduce(0) { $0 + $1.1.height + label }
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    ctx.setFillColor(CGColor(gray: 0.85, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    var top = 0
    for (name, bitmap) in parts {
        let graphics = NSGraphicsContext(cgContext: ctx, flipped: false)
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = graphics
        NSAttributedString(string: name, attributes: [.font: NSFont.boldSystemFont(ofSize: 14), .foregroundColor: NSColor.black])
            .draw(at: NSPoint(x: 6, y: h - top - label + 3))
        NSGraphicsContext.current = previous
        top += label
        ctx.draw(bitmap.image, in: CGRect(x: 0, y: h - top - bitmap.height, width: bitmap.width, height: bitmap.height))
        top += bitmap.height
    }
    return Bitmap(ctx.makeImage()!)
}

func runSharpnessCodec(shots: String) {
    startAppKit()
    report.line("screens-bench sharpness codec — \(stamp()) — \(machineLine())")
    report.line("A 1920×1080 PC at 125 % (its logical size 1536×864): a page of text, the ways the app can bring it.")
    report.line("PSNR against the best picture at the PC's pixels (the 2× page, Lanczos); higher is closer.")
    let pcW = 1920, pcH = 1080, logicalW = 1536, logicalH = 864
    try? FileManager.default.createDirectory(atPath: shots, withIntermediateDirectories: true)

    // The page, drawn by macOS at 1× and at 2×, and the page before it (scrolled)
    let page1x = drawPage(width: logicalW, height: logicalH, scale: 1)
    let page2x = drawPage(width: logicalW, height: logicalH, scale: 2)
    let before1x = drawPage(width: logicalW, height: logicalH, scale: 1, shift: -180)
    let before2x = drawPage(width: logicalW, height: logicalH, scale: 2, shift: -180)
    let best = scaleLanczos(page2x, to: pcW, pcH)
    let small = Bitmap(page1x)

    // What the PC shows without the encoder
    let stretched = scaleBilinear(small, to: pcW, pcH)
    let bicubic = scaleBicubic(small, to: pcW, pcH)
    let macBilinear = scaleBilinear(Bitmap(page2x), to: pcW, pcH)   // a plain GPU scaler on the Mac
    report.line("")
    report.line("Without the encoder (the scaling alone):")
    report.line("  1× stretched (up to 1.1.1)     \(f(psnr(stretched, best), 2)) dB")
    report.line("  1× bicubic on the PC           \(f(psnr(bicubic, best), 2)) dB")
    report.line("  2× scaled bilinear on the Mac  \(f(psnr(macBilinear, best), 2)) dB")
    report.line("  2× scaled Lanczos on the Mac   99 (the reference)")

    // Through the encoder: the whole page changes once, then stays
    struct Way { let name: String; let width: Int; let height: Int; let before: CVPixelBuffer; let after: CVPixelBuffer; let show: (Bitmap) -> Bitmap }
    let ways = [
        Way(name: "1× stretched", width: logicalW, height: logicalH, before: nv12(Bitmap(before1x)), after: nv12(small),
            show: { scaleBilinear($0, to: pcW, pcH) }),
        Way(name: "1× bicubic", width: logicalW, height: logicalH, before: nv12(Bitmap(before1x)), after: nv12(small),
            show: { scaleBicubic($0, to: pcW, pcH) }),
        Way(name: "2× scaled", width: pcW, height: pcH, before: nv12(scaleLanczos(before2x, to: pcW, pcH)), after: nv12(best),
            show: { $0 }),
    ]
    var pictures: [String: [(String, Bitmap)]] = [:]
    let region = (x: 250, y: 80, w: 420, h: 300)   // sidebar edge, heading, small grey text, body, coloured text
    pictures["reference"] = [("best possible (2×, Lanczos, no encoder)", crop(best, x: region.x, y: region.y, w: region.w, h: region.h))]
    for (fps, bitrate) in [(60, 25_000_000), (120, 25_000_000), (60, 20_000_000), (60, 8_000_000)] {
        report.line("")
        report.line("Encoded at \(fps) FPS, \(bitrate / 1_000_000) Mbps (\(bitrate / fps / 8 / 1000) KB a frame on average):")
        report.line("  " + "way".padding(toLength: 14, withPad: " ", startingAt: 0)
                    + "first frame          then encoded again: 1, 2, 3, 4, 6, 8, 12 times (dB; KB)")
        for way in ways {
            guard let codec = try? CodecRun(width: way.width, height: way.height, fps: fps, bitrate: bitrate) else {
                report.line("  \(way.name): no encoder"); continue
            }
            for _ in 0..<30 { _ = codec.run(way.before, decode: false) }   // settled on the page before
            var line = "  " + way.name.padding(toLength: 14, withPad: " ", startingAt: 0)
            var again: [String] = []
            for k in 0...12 {
                let measured = k == 0 || [1, 2, 3, 4, 6, 8, 12].contains(k)
                let (bytes, _, picture) = codec.run(way.after, decode: measured)
                guard measured else { continue }
                guard let picture else { line += " (no picture)"; break }
                let shown = way.show(rgb(fromNV12: picture))
                let quality = psnr(shown, best)
                if k == 0 {
                    line += "\(f(quality, 2)) dB, \(bytes / 1000) KB".padding(toLength: 21, withPad: " ", startingAt: 0)
                } else if [1, 2, 3, 4, 6, 8, 12].contains(k) {
                    again.append("\(f(quality, 1)); \(bytes / 1000)")
                }
                if fps == 60 && bitrate == 25_000_000 && [0, 3, 12].contains(k) {
                    pictures[way.name, default: []].append(
                        ("\(way.name), " + (k == 0 ? "first frame" : "encoded again \(k)×"),
                         crop(shown, x: region.x, y: region.y, w: region.w, h: region.h)))
                }
            }
            report.line(line + again.joined(separator: " | "))
            codec.stop()
        }
    }

    // Encode time of both sizes: a page scrolling, at the stream's pace
    report.line("")
    report.line("Encode time, a page scrolling 4 px a frame for 2 s (low-latency rate control, 25 Mbps):")
    let tall2x = drawPage(width: logicalW, height: logicalH + 240, scale: 2)
    let tall1x = drawPage(width: logicalW, height: logicalH + 240, scale: 1)
    for fps in [60, 120] {
        for (name, w, h, source) in [("1536×864 (1×)", logicalW, logicalH, Bitmap(tall1x)),
                                     ("1920×1080 (2× scaled)", pcW, pcH, scaleLanczos(tall2x, to: pcW, pcH + 300))] {
            guard let codec = try? CodecRun(width: w, height: h, fps: fps, bitrate: 25_000_000) else { continue }
            var frames: [CVPixelBuffer] = []
            for k in 0..<30 {
                var part = [UInt8](repeating: 0, count: w * h * 4)
                let offset = (k * 4) % max(1, source.height - h)
                for y in 0..<h {
                    let from = ((offset + y) * source.width) * 4
                    part.replaceSubrange((y * w * 4)..<((y + 1) * w * 4), with: source.pixels[from..<(from + w * 4)])
                }
                frames.append(nv12(Bitmap(width: w, height: h, pixels: part)))
            }
            var times: [Double] = []
            for k in 0..<(fps * 2) {
                let (_, ms, _) = codec.run(frames[k % frames.count], decode: false)
                if k >= 10 { times.append(ms) }
            }
            codec.stop()
            report.line("  \(fps) FPS  \(name.padding(toLength: 22, withPad: " ", startingAt: 0)) average \(f(average(times), 2)) ms, "
                        + "p95 \(f(percentile(times, 0.95), 2)) ms")
        }
    }

    // Pictures
    let order = ["reference", "1× stretched", "1× bicubic", "2× scaled"]
    let all = order.flatMap { pictures[$0] ?? [] }
    savePNG(column(Array(all.prefix(4))).image, "\(shots)/sharpness-1.png")
    savePNG(column(Array(all.dropFirst(4).prefix(3)) + Array(all.dropFirst(7))).image, "\(shots)/sharpness-2.png")
    savePNG(best.image, "\(shots)/page-best.png")
    savePNG(stretched.image, "\(shots)/page-1x-stretched.png")
    report.line("")
    report.line("Pictures (a part of the page, enlarged 3×): \(shots)")
    for line in BenchLog.take() { report.line("  " + line) }
    report.line("DONE")
}

// ── sharpness speed: encode time of both sizes, and what VideoToolbox offers ─

/// Frames of a page scrolling `step` px a frame (the page `source`, taller than the frame)
func scrollFrames(_ source: Bitmap, width w: Int, height h: Int, count: Int, step: Int) -> [CVPixelBuffer] {
    (0..<count).map { k in
        var part = [UInt8](repeating: 0, count: w * h * 4)
        let offset = min(k * step, source.height - h)
        for y in 0..<h {
            let from = ((offset + y) * source.width) * 4
            part.replaceSubrange((y * w * 4)..<((y + 1) * w * 4), with: source.pixels[from..<(from + w * 4)])
        }
        return nv12(Bitmap(width: w, height: h, pixels: part))
    }
}

/// A session as VideoEncoder makes it, with extra properties to try
final class RawSession {
    private var session: VTCompressionSession?
    let refused: [String]
    private let done = DispatchSemaphore(value: 0)
    private var lastBytes = 0
    private let fps: Int
    private var frame: Int64 = 0

    init?(width: Int, height: Int, fps: Int, bitrate: Int, extra: [(CFString, Any)]) {
        self.fps = fps
        let spec: [CFString: Any] = [kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true,
                                     kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true]
        var made: VTCompressionSession?
        guard VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height), codecType: kCMVideoCodecType_H264,
                                         encoderSpecification: spec as CFDictionary, imageBufferAttributes: nil,
                                         compressedDataAllocator: nil, outputCallback: nil, refcon: nil,
                                         compressionSessionOut: &made) == noErr, let made else { return nil }
        session = made
        var no: [String] = []
        let base: [(CFString, Any)] = [
            (kVTCompressionPropertyKey_RealTime, kCFBooleanTrue as Any),
            (kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_ConstrainedHigh_AutoLevel),
            (kVTCompressionPropertyKey_AverageBitRate, bitrate as CFNumber),
            (kVTCompressionPropertyKey_DataRateLimits, [bitrate / 4 as CFNumber, 1 as CFNumber] as CFArray),
            (kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, 60 as CFNumber),
            (kVTCompressionPropertyKey_MaxKeyFrameInterval, fps * 60 as CFNumber),
            (kVTCompressionPropertyKey_ExpectedFrameRate, fps as CFNumber),
            (kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse as Any),
            (kVTCompressionPropertyKey_AllowTemporalCompression, kCFBooleanTrue as Any),
            (kVTCompressionPropertyKey_ColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_709_2),
            (kVTCompressionPropertyKey_TransferFunction, kCVImageBufferTransferFunction_ITU_R_709_2),
            (kVTCompressionPropertyKey_YCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2),
        ]
        for (key, value) in base + extra where VTSessionSetProperty(made, key: key, value: value as CFTypeRef) != noErr {
            no.append(key as String)
        }
        refused = no
        VTCompressionSessionPrepareToEncodeFrames(made)
    }

    /// Encode one frame and wait: (ms, bytes)
    func run(_ buffer: CVPixelBuffer) -> (Double, Int) {
        guard let session else { return (0, 0) }
        let start = CACurrentMediaTime()
        VTCompressionSessionEncodeFrame(session, imageBuffer: buffer, presentationTimeStamp: CMTime(value: frame, timescale: CMTimeScale(fps)),
                                        duration: CMTime(value: 1, timescale: CMTimeScale(fps)), frameProperties: nil,
                                        infoFlagsOut: nil) { [weak self] _, _, sample in
            self?.lastBytes = sample.flatMap { CMSampleBufferGetDataBuffer($0) }.map { CMBlockBufferGetDataLength($0) } ?? 0
            self?.done.signal()
        }
        frame += 1
        _ = done.wait(timeout: .now() + 2)
        let ms = (CACurrentMediaTime() - start) * 1000
        let rest = 1.0 / Double(fps) - (CACurrentMediaTime() - start)
        if rest > 0 { Thread.sleep(forTimeInterval: rest) }
        return (ms, lastBytes)
    }

    deinit { if let session { VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid); VTCompressionSessionInvalidate(session) } }
}

func runSharpnessSpeed() {
    startAppKit()
    report.line("screens-bench sharpness speed — \(stamp()) — \(machineLine())")
    report.line("Encode time (submit → output) of a page scrolling 4 px a frame, at the stream's pace, 25 Mbps:")
    report.line("the app's session settings (A) against the same with one reference frame (B), taken in turns.")
    let logicalW = 1536, logicalH = 864, pcW = 1920, pcH = 1080
    let tall1x = Bitmap(drawPage(width: logicalW, height: logicalH + 300, scale: 1))
    let tall2x = scaleLanczos(drawPage(width: logicalW, height: logicalH + 300, scale: 2), to: pcW, pcH + 375)
    let variants: [(String, [(CFString, Any)])] = [
        ("A as the app       ", []),
        ("B 1 reference frame", [(kVTCompressionPropertyKey_ReferenceBufferCount, 1 as CFNumber)]),
    ]
    for fps in [60, 120] {
        report.line("")
        report.line("\(fps) FPS:")
        for (name, w, h, source) in [("1536×864 ", logicalW, logicalH, tall1x), ("1920×1080", pcW, pcH, tall2x)] {
            let frames = scrollFrames(source, width: w, height: h, count: fps, step: 4)
            var times: [[Double]] = [[], []]
            var bytes: [Int] = [0, 0]
            var refused: [[String]] = [[], []]
            for _ in 0..<6 {
                for (v, variant) in variants.enumerated() {
                    guard let raw = RawSession(width: w, height: h, fps: fps, bitrate: 25_000_000, extra: variant.1) else { continue }
                    refused[v] = raw.refused
                    for (k, frame) in frames.enumerated() {
                        let (ms, b) = raw.run(frame)
                        if k >= 5 { times[v].append(ms); bytes[v] += b }
                    }
                }
            }
            for (v, variant) in variants.enumerated() {
                report.line("  \(name) \(variant.0)  \(f(average(times[v]), 2)) ms average, median \(f(percentile(times[v], 0.5), 2)), "
                            + "p95 \(f(percentile(times[v], 0.95), 2)); \(f(Double(bytes[v]) / Double(max(1, times[v].count)) / 1000, 1)) KB a frame"
                            + (refused[v].isEmpty ? "" : " (refused: \(refused[v].joined(separator: ", ")))"))
            }
        }
    }
    report.line("DONE")
}

// ── sharpness screen: a Retina PC's screen, drawn and captured by macOS ─────
// Needs Screen Recording for "Screens Bench"; temporary displays come and go
// (about a minute), nothing moves on this Mac's own screen.

/// The page, drawn live by AppKit (at the display's scale)
final class PageView: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        drawPageContent(width: Int(bounds.width), height: Int(bounds.height))
    }
}

/// Every mode a display lists, the low-resolution duplicates too
func listedModes(_ id: CGDirectDisplayID) -> [CGDisplayMode] {
    let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
    return (CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode]) ?? []
}

func modeText(_ m: CGDisplayMode) -> String {
    "\(m.width)×\(m.height)" + (m.pixelWidth != m.width ? " (\(m.pixelWidth)×\(m.pixelHeight) px)" : " (1×)")
        + " @\(Int(m.refreshRate.rounded()))"
}

func setMode(_ id: CGDirectDisplayID, _ mode: CGDisplayMode) -> Bool {
    var config: CGDisplayConfigRef?
    guard CGBeginDisplayConfiguration(&config) == .success, let config else { return false }
    CGConfigureDisplayWithDisplayMode(config, id, mode, nil)
    return CGCompleteDisplayConfiguration(config, .forSession) == .success
}

/// A virtual display with exactly these modes (in pixels, as handed to macOS)
final class RawDisplay {
    private var display: AnyObject?
    private(set) var id: CGDirectDisplayID = 0

    init?(name: String, serial: UInt32, maxPixels: (Int, Int), modes pixelModes: [(Int, Int)], hiDPI: Bool) {
        guard let descriptorClass = NSClassFromString("CGVirtualDisplayDescriptor"),
              let modeClass = NSClassFromString("CGVirtualDisplayMode"),
              let settingsClass = NSClassFromString("CGVirtualDisplaySettings"),
              let displayClass = NSClassFromString("CGVirtualDisplay") else { return nil }
        var madeID: CGDirectDisplayID = 0
        let made: AnyObject? = autoreleasepool {
            guard let descriptor = Self.make(descriptorClass) else { return nil }
            descriptor.setValue(maxPixels.0 as NSNumber, forKey: "maxPixelsWide")
            descriptor.setValue(maxPixels.1 as NSNumber, forKey: "maxPixelsHigh")
            descriptor.setValue(name as NSString, forKey: "name")
            descriptor.setValue(0xEDC9 as NSNumber, forKey: "productID")
            descriptor.setValue(ScreenPlan.vendor as NSNumber, forKey: "vendorID")
            descriptor.setValue(serial as NSNumber, forKey: "serialNum")
            descriptor.setValue(NSValue(size: NSSize(width: 527, height: 296)), forKey: "sizeInMillimeters")
            descriptor.setValue(DispatchQueue(label: "bench.sharpness.display"), forKey: "queue")
            guard let display = Self.make(displayClass, initWith: descriptor) else { return nil }
            if let settings = Self.make(settingsClass) {
                settings.setValue(pixelModes.compactMap { Self.mode(modeClass, $0.0, $0.1, 60) }, forKey: "modes")
                settings.setValue((hiDPI ? 1 : 0) as NSNumber, forKey: "hiDPI")
                _ = display.perform(NSSelectorFromString("applySettings:"), with: settings)
            }
            let idSelector = NSSelectorFromString("displayID")
            typealias Getter = @convention(c) (AnyObject, Selector) -> UInt32
            madeID = unsafeBitCast(display.method(for: idSelector), to: Getter.self)(display, idSelector)
            return display
        }
        guard let made, madeID != 0 else { return nil }
        display = made
        id = madeID
        guard waitFor(5, { activeDisplays().contains(madeID) }) else { return nil }
        pump(0.5)
    }

    func destroy() {
        let gone = id
        display = nil
        _ = waitFor(3) { !activeDisplays().contains(gone) }
        pump(0.5)
    }

    private static func make(_ cls: AnyClass, initWith argument: AnyObject? = nil) -> AnyObject? {
        guard let allocated = (cls as AnyObject).perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() else { return nil }
        let result = argument.map { allocated.perform(NSSelectorFromString("initWithDescriptor:"), with: $0) }
            ?? allocated.perform(NSSelectorFromString("init"))
        return result?.takeRetainedValue()
    }

    private static func mode(_ cls: AnyClass, _ w: Int, _ h: Int, _ hz: Double) -> AnyObject? {
        let selector = NSSelectorFromString("initWithWidth:height:refreshRate:")
        guard cls.instancesRespond(to: selector),
              let allocated = (cls as AnyObject).perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() else { return nil }
        typealias Init = @convention(c) (AnyObject, Selector, UInt32, UInt32, Double) -> UnsafeMutableRawPointer?
        let initialize = unsafeBitCast(allocated.method(for: selector), to: Init.self)
        guard let raw = initialize(allocated, selector, UInt32(w), UInt32(h), hz) else { return nil }
        return Unmanaged<AnyObject>.fromOpaque(raw).takeRetainedValue()
    }
}

/// Collects a capture's frames: the first complete one, and the capture latency of each
final class FrameCatcher: NSObject, SCStreamOutput {
    private let lock = NSLock()
    private var first: CVPixelBuffer?
    private var latencies: [Double] = []
    private(set) var attachments: [String: Any] = [:]

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let list = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[String: Any]],
              let info = list.first, let raw = info[SCStreamFrameInfo.status.rawValue] as? Int,
              SCFrameStatus(rawValue: raw) == .complete, let buffer = CMSampleBufferGetImageBuffer(sample) else { return }
        let now = HostClock.nowUs()
        var latency = 0.0
        if let ticks = (info[SCStreamFrameInfo.displayTime.rawValue] as? NSNumber)?.uint64Value, ticks > 0 {
            latency = Double(now - min(HostClock.microseconds(fromMachTicks: ticks), now)) / 1000
        }
        lock.lock()
        if first == nil {
            first = buffer
            if let all = CVBufferCopyAttachments(buffer, .shouldPropagate) as? [String: Any] { attachments = all }
        }
        latencies.append(latency)
        lock.unlock()
    }

    var frame: CVPixelBuffer? { lock.lock(); defer { lock.unlock() }; return first }
    var measured: [Double] { lock.lock(); defer { lock.unlock() }; return latencies }
}

/// A capture of a display as the app makes it (main.swift's streamConfiguration), for `seconds`
func capture(_ id: CGDirectDisplayID, width: Int, height: Int, best: Bool = false, seconds: Double = 0.6)
    -> (frame: CVPixelBuffer?, catcher: FrameCatcher) {
    let catcher = FrameCatcher()
    var content: SCShareableContent?
    var listed = false
    SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { c, _ in
        DispatchQueue.main.async { content = c; listed = true }
    }
    _ = waitFor(4) { listed }
    guard let display = content?.displays.first(where: { $0.displayID == id }) else { return (nil, catcher) }
    let config = streamConfiguration(width: width, height: height, fps: 60)
    if best, #available(macOS 14.0, *) { config.captureResolution = .best }
    let stream = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: config, delegate: nil)
    guard (try? stream.addStreamOutput(catcher, type: .screen, sampleHandlerQueue: DispatchQueue(label: "bench.sharpness.frames"))) != nil
    else { return (nil, catcher) }
    var started = false
    stream.startCapture { _ in DispatchQueue.main.async { started = true } }
    _ = waitFor(4) { started }
    _ = waitFor(2) { catcher.frame != nil }
    pump(seconds)
    var stopped = false
    stream.stopCapture { _ in DispatchQueue.main.async { stopped = true } }
    _ = waitFor(3) { stopped }
    return (catcher.frame, catcher)
}

func runSharpnessScreen(shots: String) {
    startAppKit()
    report.line("screens-bench sharpness screen — \(stamp()) — \(machineLine())")
    guard CGPreflightScreenCaptureAccess() else {
        _ = CGRequestScreenCaptureAccess()
        report.line("NEEDS Screen Recording for \"Screens Bench\" (System Settings → Privacy & Security), then run it again")
        exit(2)
    }
    try? FileManager.default.createDirectory(atPath: shots, withIntermediateDirectories: true)
    let serial = ScreenPlan.serial(deviceId: "sharpness-bench")

    // 1. What macOS makes of the modes handed to a virtual display with hiDPI on
    report.line("")
    report.line("1. Modes: what macOS lists for the sizes handed to a virtual display")
    for (label, maxPixels, modes, hiDPI) in [
        ("hiDPI on, 3072×1728 and 3840×2160", (3840, 2160), [(3072, 1728), (3840, 2160)], true),
        ("hiDPI on, 1536×864 and 1920×1080", (3840, 2160), [(1536, 864), (1920, 1080)], true),
        ("hiDPI off, 1536×864 and 1920×1080", (1920, 1080), [(1536, 864), (1920, 1080)], false),
        ("hiDPI on, 5120×2880 and 7680×4320", (7680, 4320), [(5120, 2880), (7680, 4320)], true),
    ] as [(String, (Int, Int), [(Int, Int)], Bool)] {
        guard let d = RawDisplay(name: "Sharpness Bench", serial: serial, maxPixels: maxPixels, modes: modes, hiDPI: hiDPI) else {
            report.line("  \(label): NOT MADE"); continue
        }
        let all = listedModes(d.id)
        let plain = (CGDisplayCopyAllDisplayModes(d.id, nil) as? [CGDisplayMode]) ?? []
        report.line("  \(label): now \(CGDisplayCopyDisplayMode(d.id).map(modeText) ?? "?"), scale "
                    + "\(screen(for: d.id).map { f(Double($0.backingScaleFactor), 0) } ?? "?")")
        report.line("    all: " + all.map(modeText).joined(separator: ", "))
        report.line("    without duplicates: " + plain.map(modeText).joined(separator: ", "))
        // The largest HiDPI mode: can macOS switch to it?
        if let largest = all.filter({ $0.pixelWidth == 2 * $0.width }).max(by: { $0.pixelWidth < $1.pixelWidth }) {
            let ok = setMode(d.id, largest)
            pump(0.5)
            report.line("    → \(modeText(largest)): \(ok ? "yes" : "NO"), now \(CGDisplayCopyDisplayMode(d.id).map(modeText) ?? "?")")
        }
        d.destroy()
    }

    // 2. The picture: a PC's screen that looks like 1536×864 (a 1920×1080 PC at 125 %)
    report.line("")
    report.line("2. The page on a PC's screen of 1536×864 points, captured as the PC gets it")
    guard let d = RawDisplay(name: "Sharpness Bench", serial: serial, maxPixels: (3840, 2160),
                             modes: [(3072, 1728), (3840, 2160), (1536, 864), (1920, 1080)], hiDPI: true) else {
        report.line("  NOT MADE"); exit(1)
    }
    let all = listedModes(d.id)
    guard let retina = all.first(where: { $0.width == 1536 && $0.pixelWidth == 3072 }),
          let plain = all.first(where: { $0.width == 1536 && $0.pixelWidth == 1536 }) else {
        report.line("  no 1536×864 modes at 2× and 1×: " + all.map(modeText).joined(separator: ", "))
        d.destroy(); exit(1)
    }
    _ = setMode(d.id, retina)
    pump(0.8)
    guard let pcScreen = screen(for: d.id) else { report.line("  AppKit does not list it"); d.destroy(); exit(1) }
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: pcScreen.frame.size), styleMask: [.borderless],
                          backing: .buffered, defer: false, screen: pcScreen)
    window.isReleasedWhenClosed = false
    window.contentView = PageView(frame: NSRect(origin: .zero, size: pcScreen.frame.size))
    window.setFrame(pcScreen.frame, display: true)
    window.orderFrontRegardless()
    pump(1.0)
    report.line("  \(describe(d.id)), scale \(f(Double(pcScreen.backingScaleFactor), 0))")

    func picture(_ buffer: CVPixelBuffer?) -> Bitmap? { buffer.map { rgb(fromNV12: $0) } }
    let full = picture(capture(d.id, width: 3072, height: 1728).frame)
    let sharp = picture(capture(d.id, width: 1920, height: 1080).frame)
    let sharpBest = picture(capture(d.id, width: 1920, height: 1080, best: true).frame)
    let light = picture(capture(d.id, width: 1536, height: 864).frame)
    let (lightBuffer, lightCatcher) = capture(d.id, width: 1536, height: 864)
    _ = lightBuffer
    report.line("  ScreenCaptureKit's frame attachments: "
                + lightCatcher.attachments.keys.sorted().map { "\($0)=\(lightCatcher.attachments[$0] ?? "")" }.joined(separator: ", "))
    _ = setMode(d.id, plain)
    pump(0.8)
    if let s = screen(for: d.id) { window.setFrame(s.frame, display: true) }
    window.contentView?.needsDisplay = true
    pump(1.0)
    let today = picture(capture(d.id, width: 1536, height: 864).frame)
    guard let full, let sharp, let today else { report.line("  NO PICTURE (full \(full != nil), sharp \(sharp != nil), today \(today != nil))"); d.destroy(); exit(1) }
    let reference = scaleLanczos(full.image, to: 1920, 1080)
    report.line("  Against the 2× picture captured whole (3072×1728) and scaled with Lanczos (PSNR, dB):")
    report.line("    1× display, 1536×864, stretched by the PC (up to 1.1.1)  \(f(psnr(scaleBilinear(today, to: 1920, 1080), reference), 2))")
    report.line("    1× display, stretched bicubic                             \(f(psnr(scaleBicubic(today, to: 1920, 1080), reference), 2))")
    if let light { report.line("    2× display captured at 1536×864, stretched by the PC     \(f(psnr(scaleBilinear(light, to: 1920, 1080), reference), 2))") }
    report.line("    2× display captured at 1920×1080 (shown 1:1)              \(f(psnr(sharp, reference), 2))")
    if let sharpBest { report.line("    the same, captureResolution best                         \(f(psnr(sharpBest, reference), 2))") }
    let region = (x: 250, y: 80, w: 420, h: 300)
    var parts: [(String, Bitmap)] = [("2× captured whole, Lanczos (reference)", crop(reference, x: region.x, y: region.y, w: region.w, h: region.h)),
                                     ("2× captured at 1920×1080", crop(sharp, x: region.x, y: region.y, w: region.w, h: region.h)),
                                     ("1× captured, stretched (up to 1.1.1)", crop(scaleBilinear(today, to: 1920, 1080), x: region.x, y: region.y, w: region.w, h: region.h))]
    if let sharpBest { parts.append(("2× captured at 1920×1080, best", crop(sharpBest, x: region.x, y: region.y, w: region.w, h: region.h))) }
    savePNG(column(parts).image, "\(shots)/screen-sharpness.png")
    savePNG(sharp.image, "\(shots)/screen-2x-1920.png")
    savePNG(scaleBilinear(today, to: 1920, 1080).image, "\(shots)/screen-1x-stretched.png")

    // 3. Capture latency (display time → frame here) with something moving
    report.line("")
    report.line("3. Capture latency, a page scrolling (Core Animation), 3 s each:")
    window.orderOut(nil)
    for (label, mode, w, h) in [("2× display at 1920×1080", retina, 1920, 1080), ("2× display at 1536×864 ", retina, 1536, 864),
                                ("1× display at 1536×864 ", plain, 1536, 864)] {
        _ = setMode(d.id, mode)
        pump(0.8)
        guard let s = screen(for: d.id) else { continue }
        let scroller = scrollingWindow(on: s, image: drawPage(width: 1536, height: 864 * 3, scale: s.backingScaleFactor))
        pump(0.5)
        let (_, catcher) = capture(d.id, width: w, height: h, seconds: 3)
        let ms = catcher.measured.dropFirst(5).map { $0 }
        report.line("  \(label): \(ms.count / 3) frames a second, latency \(f(average(ms), 2)) ms average, p95 \(f(percentile(ms, 0.95), 2))")
        scroller.orderOut(nil)
        pump(0.3)
    }
    d.destroy()
    report.line("")
    report.line("Pictures: \(shots)")
    for line in BenchLog.take() { report.line("  " + line) }
    report.line("DONE")
    exit(0)
}

// ── sharpness latency: from a change on a PC's screen to its frame here ─────
// How long a change waits for the display's refresh and the capture: a
// square changes colour at a known moment, the first captured frame with the
// new colour is timed. A Retina screen (2×) captured at the PC's pixels and
// a 1× screen captured at its points; the display at 60 Hz and at 120 Hz;
// the capture at 60 FPS (as for a 60 Hz PC). Temporary displays, about a
// minute; needs Screen Recording.

/// Watches the frames for the colour of the square (luma at the centre)
final class ChangeWatcher: NSObject, SCStreamOutput {
    private let lock = NSLock()
    private var wantBright = false
    private var since: UInt64 = 0
    private var seen: [(frameUs: Double, displayUs: Double)] = []
    private var waiting = false

    func expect(bright: Bool, changedAt: UInt64) {
        lock.lock(); wantBright = bright; since = changedAt; waiting = true; lock.unlock()
    }

    var results: [(frameUs: Double, displayUs: Double)] { lock.lock(); defer { lock.unlock() }; return seen }
    var isWaiting: Bool { lock.lock(); defer { lock.unlock() }; return waiting }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let list = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[String: Any]],
              let info = list.first, let raw = info[SCStreamFrameInfo.status.rawValue] as? Int,
              SCFrameStatus(rawValue: raw) == .complete, let buffer = CMSampleBufferGetImageBuffer(sample) else { return }
        let now = HostClock.nowUs()
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        let row = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let y = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!.assumingMemoryBound(to: UInt8.self)[(h / 2) * row + w / 2]
        CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
        var displayUs = now
        if let ticks = (info[SCStreamFrameInfo.displayTime.rawValue] as? NSNumber)?.uint64Value, ticks > 0 {
            displayUs = min(HostClock.microseconds(fromMachTicks: ticks), now)
        }
        lock.lock()
        if waiting, (y > 128) == wantBright, now >= since {
            seen.append((Double(now - since) / 1000, Double(Int64(displayUs) - Int64(since)) / 1000))
            waiting = false
        }
        lock.unlock()
    }
}

func runSharpnessLatency() {
    startAppKit()
    report.line("screens-bench sharpness latency — \(stamp()) — \(machineLine())")
    guard CGPreflightScreenCaptureAccess() else {
        report.line("NEEDS Screen Recording for \"Screens Bench\""); exit(2)
    }
    report.line("A change on a PC's screen (1536×864 points) until its captured frame is here, capture at 60 FPS;")
    report.line("40 changes each, at random moments. 'shown' = until macOS composited it (displayTime).")
    let serial = ScreenPlan.serial(deviceId: "sharpness-latency")

    // 0. The largest Retina screens macOS switches to (ScreenPlan.retinaLimit)
    report.line("")
    report.line("0. Large Retina screens (the app's way, VirtualDisplayManager):")
    let large = [ScreenSize(width: 1706, height: 960), ScreenSize(width: 2048, height: 1152), ScreenSize(width: 2560, height: 1440)]
    let big = VirtualDisplayManager()
    var bigReady: Bool?
    if big.createDisplay(width: large[0].width, height: large[0].height, refreshHz: 60,
                         identity: VirtualDisplayManager.Identity(name: "Sharpness Large", product: 0xEDCB, serial: serial &+ 1),
                         sizes: large, retina: true, retinaSizes: large) {
        big.whenActive { bigReady = $0 }
        _ = waitFor(6) { bigReady != nil }
        pump(0.8)
        for size in large {
            let ok = big.setSize(size, retina: true)
            pump(0.6)
            let mode = CGDisplayCopyDisplayMode(big.virtualDisplayID).map { DisplayModeChoice.Facts($0).text } ?? "?"
            report.line("  \(size.text) Retina: \(ok ? "yes" : "NO"), now \(mode), "
                        + "\(VirtualDisplayManager.pixelSize(of: big.virtualDisplayID)?.text ?? "?") pixels")
        }
        let bigID = big.virtualDisplayID
        big.destroyDisplay()
        _ = waitFor(3) { !activeDisplays().contains(bigID) }
        pump(0.8)
    } else {
        report.line("  NOT MADE")
    }

    report.line("")
    report.line("1. Capture latency:")
    // The app's own way: every size at 60 and 120 Hz, at 1× and as Retina (2×)
    let pc = VirtualDisplayManager()
    let identity = VirtualDisplayManager.Identity(name: "Sharpness Latency", product: 0xEDCA, serial: serial)
    var ready: Bool?
    let only = [ScreenSize(width: 1536, height: 864)]
    guard pc.createDisplay(width: 1536, height: 864, refreshHz: 60, identity: identity, sizes: only,
                           retina: true, retinaSizes: only) else {
        report.line("NOT MADE"); exit(1)
    }
    pc.whenActive { ready = $0 }
    _ = waitFor(6) { ready != nil }
    let id = pc.virtualDisplayID
    pump(1.0)
    let modes = listedModes(id)
    report.line("  modes: " + modes.filter { $0.width == 1536 }.map(modeText).joined(separator: ", "))
    for (label, retina, hz, w, h) in [("2× at 60 Hz, captured at 1920×1080 ", true, 60.0, 1920, 1080),
                                      ("2× at 120 Hz, captured at 1920×1080", true, 120.0, 1920, 1080),
                                      ("1× at 60 Hz, captured at 1536×864  ", false, 60.0, 1536, 864),
                                      ("1× at 120 Hz, captured at 1536×864 ", false, 120.0, 1536, 864)] {
        guard let mode = modes.first(where: { $0.width == 1536 && ($0.pixelWidth == 3072) == retina && abs($0.refreshRate - hz) < 1 }) else {
            report.line("  \(label): no such mode"); continue
        }
        _ = setMode(id, mode)
        pump(0.8)
        guard let s = screen(for: id) else { continue }
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: s.frame.size), styleMask: [.borderless],
                              backing: .buffered, defer: false, screen: s)
        window.isReleasedWhenClosed = false
        let view = NSView(frame: NSRect(origin: .zero, size: s.frame.size))
        view.wantsLayer = true
        view.layer?.backgroundColor = CGColor(gray: 0.1, alpha: 1)
        window.contentView = view
        window.setFrame(s.frame, display: true)
        window.orderFrontRegardless()
        pump(0.8)

        var content: SCShareableContent?
        var listed = false
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { c, _ in DispatchQueue.main.async { content = c; listed = true } }
        _ = waitFor(4) { listed }
        guard let scDisplay = content?.displays.first(where: { $0.displayID == id }) else { continue }
        let watcher = ChangeWatcher()
        let stream = SCStream(filter: SCContentFilter(display: scDisplay, excludingWindows: []),
                              configuration: streamConfiguration(width: w, height: h, fps: 60), delegate: nil)
        try? stream.addStreamOutput(watcher, type: .screen, sampleHandlerQueue: DispatchQueue(label: "bench.latency", qos: .userInteractive))
        var started = false
        stream.startCapture { _ in DispatchQueue.main.async { started = true } }
        _ = waitFor(4) { started }
        pump(0.5)
        var bright = false
        for _ in 0..<40 {
            pump(Double.random(in: 0.06...0.16))
            bright.toggle()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            view.layer?.backgroundColor = CGColor(gray: bright ? 0.9 : 0.1, alpha: 1)
            CATransaction.commit()
            CATransaction.flush()
            watcher.expect(bright: bright, changedAt: HostClock.nowUs())
            _ = waitFor(0.5) { !watcher.isWaiting }
        }
        var stopped = false
        stream.stopCapture { _ in DispatchQueue.main.async { stopped = true } }
        _ = waitFor(3) { stopped }
        window.orderOut(nil)
        let frames = watcher.results.map(\.frameUs), shown = watcher.results.map(\.displayUs)
        report.line("  \(label): \(frames.count) changes seen; here after \(f(average(frames), 1)) ms average, "
                    + "median \(f(percentile(frames, 0.5), 1)), p95 \(f(percentile(frames, 0.95), 1)); "
                    + "shown after \(f(average(shown), 1)) ms average")
        pump(0.3)
    }
    pc.destroyDisplay()
    _ = waitFor(3) { !activeDisplays().contains(id) }
    pump(0.5)

    // 1.1.2: every resolution Retina — the largest the app asks for, 2560×1440 (5120×2880 pixels),
    // captured at a 1920×1080 PC's pixels, against the same screen at 1×
    report.line("")
    report.line("2. A PC's screen of 2560×1440 points on a 1920×1080 PC (120 Hz):")
    let wide = ScreenSize(width: 2560, height: 1440)
    let wideScreen = VirtualDisplayManager()
    var wideReady: Bool?
    guard wideScreen.createDisplay(width: wide.width, height: wide.height, refreshHz: 120,
                            identity: VirtualDisplayManager.Identity(name: "Sharpness Latency 2", product: 0xEDCD, serial: serial &+ 2),
                            sizes: [wide], retina: true, retinaSizes: [wide]) else { report.line("  NOT MADE"); exit(1) }
    wideScreen.whenActive { wideReady = $0 }
    _ = waitFor(6) { wideReady != nil }
    let wideID = wideScreen.virtualDisplayID
    pump(1.0)
    for (label, retina) in [("Retina (5120×2880), captured at 1920×1080", true), ("1× (2560×1440), captured at 1920×1080  ", false)] {
        _ = wideScreen.setSize(wide, retina: retina)
        pump(0.8)
        guard let s = screen(for: wideID) else { continue }
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: s.frame.size), styleMask: [.borderless],
                              backing: .buffered, defer: false, screen: s)
        window.isReleasedWhenClosed = false
        let view = NSView(frame: NSRect(origin: .zero, size: s.frame.size))
        view.wantsLayer = true
        view.layer?.backgroundColor = CGColor(gray: 0.1, alpha: 1)
        window.contentView = view
        window.setFrame(s.frame, display: true)
        window.orderFrontRegardless()
        pump(0.8)
        var content: SCShareableContent?
        var listed = false
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { c, _ in DispatchQueue.main.async { content = c; listed = true } }
        _ = waitFor(4) { listed }
        guard let scDisplay = content?.displays.first(where: { $0.displayID == wideID }) else { continue }
        let watcher = ChangeWatcher()
        let stream = SCStream(filter: SCContentFilter(display: scDisplay, excludingWindows: []),
                              configuration: streamConfiguration(width: 1920, height: 1080, fps: 60), delegate: nil)
        try? stream.addStreamOutput(watcher, type: .screen, sampleHandlerQueue: DispatchQueue(label: "bench.latency2", qos: .userInteractive))
        var started = false
        stream.startCapture { _ in DispatchQueue.main.async { started = true } }
        _ = waitFor(4) { started }
        pump(0.5)
        var bright = false
        for _ in 0..<40 {
            pump(Double.random(in: 0.06...0.16))
            bright.toggle()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            view.layer?.backgroundColor = CGColor(gray: bright ? 0.9 : 0.1, alpha: 1)
            CATransaction.commit()
            CATransaction.flush()
            watcher.expect(bright: bright, changedAt: HostClock.nowUs())
            _ = waitFor(0.5) { !watcher.isWaiting }
        }
        var stopped = false
        stream.stopCapture { _ in DispatchQueue.main.async { stopped = true } }
        _ = waitFor(3) { stopped }
        window.orderOut(nil)
        let frames = watcher.results.map(\.frameUs)
        report.line("  \(label): \(frames.count) changes seen; here after \(f(average(frames), 1)) ms average, "
                    + "median \(f(percentile(frames, 0.5), 1)), p95 \(f(percentile(frames, 0.95), 1))")
        pump(0.3)
    }
    wideScreen.destroyDisplay()
    _ = waitFor(3) { !activeDisplays().contains(wideID) }
    pump(0.5)
    for line in BenchLog.take() { report.line("  " + line) }
    report.line("DONE")
    exit(0)
}
