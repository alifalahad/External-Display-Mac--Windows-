// =============================================================================
// ClarityBench.swift — A Retina screen made as small as its PC's pixels, and
// its colour on the PC (screens-bench clarity)
// =============================================================================
// Clarity (1.1.3). The case: a 1920×1080 PC, its screen at the sizes of its
// Resolution menu, each drawn as Retina (R12).
//   clarity codec    offline, nothing on screen, no permission. The page of
//                    text (SharpnessBench) drawn at 2× for 1536×864 (the PC's
//                    own at 125 %), 1920×1080 and 2560×1440 points, made as
//                    small as the PC's pixels by the app's FrameScaler (GPU,
//                    Lanczos) and by a plain bilinear scaler, against Core
//                    Image's Lanczos; the GPU's time; then through the app's
//                    encoder, and back to RGB as the PC does it (colour
//                    bilinear) and with colour from brightness (the PC since
//                    1.1.3: a 4×4 window; 2×2 for comparison). Pictures of
//                    parts, enlarged, in --shots.
//   clarity screen   Screen Recording, a temporary display (about a minute):
//                    the page drawn live on a Retina screen, captured as up to
//                    1.1.2 (ScreenCaptureKit scales) and as now (captured
//                    whole, FrameScaler), both against the whole picture
//                    scaled with Lanczos; the time from a change to the frame
//                    the encoder gets, both ways.
// Results: docs/PERFORMANCE.md (Clarity).
// =============================================================================

import AppKit
import CoreImage
import CoreMedia
import CoreVideo
import Metal
import ScreenCaptureKit
import VideoToolbox

// ── YCbCr 4:2:0 as ScreenCaptureKit makes it, and back as the PC does ───────

/// Full range, BT.709, the colour samples "left" (beside every second brightness
/// sample, between two rows), as ScreenCaptureKit tags its frames
func nv12Left(_ b: Bitmap) -> CVPixelBuffer {
    var out: CVPixelBuffer?
    let attributes: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any],
                                       kCVPixelBufferMetalCompatibilityKey: true]
    CVPixelBufferCreate(nil, b.width, b.height, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, attributes as CFDictionary, &out)
    let buffer = out!
    CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
    CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
    CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
    CVBufferSetAttachment(buffer, kCVImageBufferChromaLocationTopFieldKey, kCVImageBufferChromaLocation_Left, .shouldPropagate)
    let w = b.width, h = b.height
    var cb = [Double](repeating: 0, count: w * h), cr = cb
    CVPixelBufferLockBaseAddress(buffer, [])
    let yPlane = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!.assumingMemoryBound(to: UInt8.self)
    let yRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
    let cPlane = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)!.assumingMemoryBound(to: UInt8.self)
    let cRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
    b.pixels.withUnsafeBufferPointer { px in
        for y in 0..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                let r = Double(px[i + 2]), g = Double(px[i + 1]), bl = Double(px[i])
                let luma = 0.2126 * r + 0.7152 * g + 0.0722 * bl
                yPlane[y * yRow + x] = UInt8(clamping: Int(luma.rounded()))
                cb[y * w + x] = (bl - luma) / 1.8556
                cr[y * w + x] = (r - luma) / 1.5748
            }
        }
    }
    for j in 0..<(h / 2) {
        for i in 0..<(w / 2) {
            var sb = 0.0, sr = 0.0
            for (dx, wx) in [(-1, 0.25), (0, 0.5), (1, 0.25)] {
                let x = min(max(2 * i + dx, 0), w - 1)
                for y in [2 * j, 2 * j + 1] {
                    sb += cb[y * w + x] * wx / 2
                    sr += cr[y * w + x] * wx / 2
                }
            }
            cPlane[j * cRow + 2 * i] = UInt8(clamping: Int((128 + sb).rounded()))
            cPlane[j * cRow + 2 * i + 1] = UInt8(clamping: Int((128 + sr).rounded()))
        }
    }
    CVPixelBufferUnlockBaseAddress(buffer, [])
    return buffer
}

/// How the PC makes RGB of a frame's colour
enum ColourOnThePC: String {
    case bilinear = "colour bilinear (the PC up to 1.1.2)"
    case fromBrightness = "colour from brightness, 2×2 (a smaller window, for comparison)"
    case fromBrightness4 = "colour from brightness, 4×4 (the PC since 1.1.3)"
}

/// Back to RGB as the PC's shader does: colour read where it was put ("left"), bilinear; or, since
/// 1.1.3, predicted from the brightness where the neighbourhood's colour follows it (ChromaFromLuma)
func rgbOnThePC(_ buffer: CVPixelBuffer, _ way: ColourOnThePC) -> Bitmap {
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
    let yPlane = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!.assumingMemoryBound(to: UInt8.self)
    let yRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
    let cPlane = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)!.assumingMemoryBound(to: UInt8.self)
    let cRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
    let cw = w / 2, ch = h / 2
    var luma = [Float](repeating: 0, count: w * h)
    for y in 0..<h { for x in 0..<w { luma[y * w + x] = Float(yPlane[y * yRow + x]) / 255 } }
    var cb = [Float](repeating: 0, count: cw * ch), cr = cb
    for j in 0..<ch {
        for i in 0..<cw {
            cb[j * cw + i] = Float(cPlane[j * cRow + 2 * i]) / 255
            cr[j * cw + i] = Float(cPlane[j * cRow + 2 * i + 1]) / 255
        }
    }
    let chroma = ChromaFromLuma.upsample(luma: luma, width: w, height: h, cb: cb, cr: cr,
                                         predict: way != .bilinear, window: way == .fromBrightness4 ? 4 : 2)
    var out = [UInt8](repeating: 255, count: w * h * 4)
    for p in 0..<(w * h) {
        let yy = Double(luma[p]) * 255, b = (Double(chroma.cb[p]) - 0.5) * 255, r = (Double(chroma.cr[p]) - 0.5) * 255
        out[p * 4 + 2] = UInt8(clamping: Int((yy + 1.5748 * r).rounded()))
        out[p * 4 + 1] = UInt8(clamping: Int((yy - 0.1873 * b - 0.4681 * r).rounded()))
        out[p * 4] = UInt8(clamping: Int((yy + 1.8556 * b).rounded()))
    }
    return Bitmap(width: w, height: h, pixels: out)
}

/// PSNR (dB) of R, G and B together, within a part of the picture (nil: all of it)
func psnrRGB(_ a: Bitmap, _ b: Bitmap, _ part: CGRect? = nil) -> Double {
    guard a.width == b.width, a.height == b.height else { return 0 }
    let r = part ?? CGRect(x: 0, y: 0, width: a.width, height: a.height)
    var sum = 0.0, n = 0
    for y in max(0, Int(r.minY))..<min(a.height, Int(r.maxY)) {
        for x in max(0, Int(r.minX))..<min(a.width, Int(r.maxX)) {
            let i = (y * a.width + x) * 4
            for c in 0..<3 {
                let d = Double(a.pixels[i + c]) - Double(b.pixels[i + c])
                sum += d * d
            }
            n += 3
        }
    }
    let mse = sum / Double(max(n, 1))
    return mse <= 0 ? 99 : 10 * log10(255 * 255 / mse)
}

/// Where the page's coloured parts are on the PC's pixels (drawPageContent's layout, in points)
func pageParts(points: Int, pcWidth: Int) -> (darkCode: CGRect, colouredText: CGRect, smallText: CGRect) {
    let s = Double(pcWidth) / Double(points)
    let left = 252.0, right = Double(points) - 32, wide = right - left
    let dark = CGRect(x: (left + wide / 2 + 8) * s, y: 238 * s, width: (wide / 2 - 8) * s, height: 118 * s)
    let coloured = CGRect(x: left * s, y: 182 * s, width: wide * s, height: 56 * s)
    let small = CGRect(x: left * s, y: 90 * s, width: min(wide, 520) * s, height: 70 * s)
    return (dark, coloured, small)
}

// ── clarity codec ───────────────────────────────────────────────────────────

func runClarityCodec(shots: String) {
    startAppKit()
    report.line("screens-bench clarity codec — \(stamp()) — \(machineLine())")
    report.line("A 1920×1080 PC; its screen drawn as Retina at the sizes of its Resolution menu and made as small as its")
    report.line("pixels. PSNR against Core Image's Lanczos of the Retina page (the best picture at the PC's pixels); higher")
    report.line("is closer. Brightness alone, and R, G and B (colour too).")
    try? FileManager.default.createDirectory(atPath: shots, withIntermediateDirectories: true)
    let pcW = 1920, pcH = 1080
    var shotParts: [(String, Bitmap)] = []
    var colourParts: [(String, Bitmap)] = []

    for (pw, ph, name) in [(1536, 864, "1536×864 (the PC's own at 125 %)"), (1920, 1080, "1920×1080"),
                           (2560, 1440, "2560×1440")] {
        report.line("")
        report.line("Screen of \(name) points: \(pw * 2)×\(ph * 2) pixels made \(pcW)×\(pcH) (\(f(Double(pw * 2) / Double(pcW), 2)) : 1)")
        let page2x = drawPage(width: pw, height: ph, scale: 2)
        let before2x = drawPage(width: pw, height: ph, scale: 2, shift: -180)
        let best = scaleLanczos(page2x, to: pcW, pcH)
        let source = nv12Left(Bitmap(page2x))
        let sourceBefore = nv12Left(Bitmap(before2x))
        guard let scaler = FrameScaler(source: ScreenSize(width: pw * 2, height: ph * 2), size: ScreenSize(width: pcW, height: pcH)),
              let scaled = scaler.scale(source), let scaledBefore = scaler.scale(sourceBefore) else {
            report.line("  FrameScaler could not be made (no Metal?)")
            continue
        }
        let parts = pageParts(points: pw, pcWidth: pcW)

        // The scaling alone (colour shown as the PC shows it now: bilinear), Lanczos with 3 and 2 lobes
        let gpu = rgbOnThePC(scaled, .bilinear)
        let plain = scaleBilinear(Bitmap(page2x), to: pcW, pcH)
        report.line("  The scaling alone              brightness   R, G, B   small text   time a frame at 60 FPS (the GPU's own)")
        report.line("    plain bilinear (no filter)   \(f(psnr(plain, best), 2)) dB     \(f(psnrRGB(plain, best), 2)) dB  \(f(psnrRGB(plain, best, parts.smallText), 2)) dB")
        for lobes in [3.0, 2.0] {
            guard let s = lobes == 3 ? scaler : FrameScaler(source: scaler.source, size: scaler.size, lobes: lobes),
                  let out = s.scale(source) else { continue }
            let shown = rgbOnThePC(out, .bilinear)
            // The GPU's time: a frame in, a frame out, waited for (as the capture queue does), a frame at a time
            var times: [Double] = [], gpuTimes: [Double] = [], splits: [(Double, Double, Double, Double)] = []
            for i in 0..<120 {
                let t0 = CACurrentMediaTime()
                _ = s.scale(i % 2 == 0 ? source : sourceBefore)
                if i >= 20 {
                    times.append((CACurrentMediaTime() - t0) * 1000)
                    gpuTimes.append(s.lastGPUMs)
                    splits.append(s.lastParts)
                }
                Thread.sleep(forTimeInterval: 1.0 / 60)
            }
            report.line("      in parts: ready \(f(average(splits.map { $0.0 }), 2)), GPU starting \(f(average(splits.map { $0.1 }), 2)), GPU \(f(average(splits.map { $0.2 }), 2)), until here \(f(average(splits.map { $0.3 }), 2)) ms")
            report.line("    FrameScaler, Lanczos-\(Int(lobes))       \(f(psnr(shown, best), 2)) dB     \(f(psnrRGB(shown, best), 2)) dB  \(f(psnrRGB(shown, best, parts.smallText), 2)) dB     \(f(average(times), 2)) ms, p95 \(f(percentile(times, 0.95), 2)) (\(f(average(gpuTimes), 2)))")
        }

        // Through the app's encoder (High: 40 Mbps at 60 FPS), the first frame after the whole page changed
        do {
            let run = try CodecRun(width: pcW, height: pcH, fps: 60, bitrate: 40_000_000)
            _ = run.run(scaledBefore)
            _ = run.run(scaledBefore)
            let (bytes, _, picture) = run.run(scaled)
            run.stop()
            if let picture {
                let shown = rgbOnThePC(picture, .bilinear)
                let predicted = rgbOnThePC(picture, .fromBrightness)
                let predicted4 = rgbOnThePC(picture, .fromBrightness4)
                report.line("  Through the encoder (\(bytes / 1024) KB)   brightness   R, G, B   dark code   coloured text")
                for (label, b) in [("colour bilinear (PC ≤ 1.1.2)", shown), ("from brightness, 2×2       ", predicted),
                                   ("from brightness, 4×4 (now) ", predicted4)] {
                    report.line("    \(label)   \(f(psnr(b, best), 2)) dB     \(f(psnrRGB(b, best), 2)) dB  \(f(psnrRGB(b, best, parts.darkCode), 2)) dB    \(f(psnrRGB(b, best, parts.colouredText), 2)) dB")
                }
                if pw == 1536 {
                    let d = parts.darkCode
                    let cx = Int(d.minX) + 8, cy = Int(d.minY) + 6, cw = 300, chh = 64
                    colourParts = [("reference (Lanczos), dark code, 4×", crop(best, x: cx, y: cy, w: cw, h: chh, zoom: 4)),
                                   ("on the PC, colour bilinear (up to 1.1.2)", crop(shown, x: cx, y: cy, w: cw, h: chh, zoom: 4)),
                                   ("on the PC, colour from brightness, 2×2", crop(predicted, x: cx, y: cy, w: cw, h: chh, zoom: 4)),
                                   ("on the PC, colour from brightness, 4×4 (1.1.3)", crop(predicted4, x: cx, y: cy, w: cw, h: chh, zoom: 4))]
                }
            }
        } catch {
            report.line("  encoder: \(error)")
        }
        let sm = parts.smallText
        shotParts.append(("\(name): reference (Lanczos), 3×", crop(best, x: Int(sm.minX), y: Int(sm.minY), w: 320, h: 48)))
        shotParts.append(("\(name): FrameScaler (GPU)", crop(gpu, x: Int(sm.minX), y: Int(sm.minY), w: 320, h: 48)))
        shotParts.append(("\(name): plain bilinear", crop(plain, x: Int(sm.minX), y: Int(sm.minY), w: 320, h: 48)))
    }
    savePNG(column(shotParts).image, "\(shots)/clarity-scaling.png")
    if !colourParts.isEmpty { savePNG(column(colourParts).image, "\(shots)/clarity-colour.png") }
    report.line("")
    report.line("Pictures (parts, enlarged): \(shots)")
    report.line("DONE")
}

// ── clarity screen ──────────────────────────────────────────────────────────

/// A capture's frames as the app takes them: made as small as the stream by FrameScaler when there is
/// one. Keeps the first frame (after scaling), the scaling times, and how long a change took to be
/// ready for the encoder (the square in the middle bright or dark, as ChangeWatcher)
final class AppFrames: NSObject, SCStreamOutput {
    let scaler: FrameScaler?
    private let lock = NSLock()
    private var first: CVPixelBuffer?
    private var scaling: [Double] = []
    private var wantBright = false, since: UInt64 = 0, waiting = false
    private var ready: [Double] = []

    init(scaler: FrameScaler?) { self.scaler = scaler }

    func expect(bright: Bool, changedAt: UInt64) {
        lock.lock(); wantBright = bright; since = changedAt; waiting = true; lock.unlock()
    }
    var isWaiting: Bool { lock.lock(); defer { lock.unlock() }; return waiting }
    var frame: CVPixelBuffer? { lock.lock(); defer { lock.unlock() }; return first }
    var scalingMs: [Double] { lock.lock(); defer { lock.unlock() }; return scaling }
    var readyMs: [Double] { lock.lock(); defer { lock.unlock() }; return ready }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let list = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[String: Any]],
              let info = list.first, let raw = info[SCStreamFrameInfo.status.rawValue] as? Int,
              SCFrameStatus(rawValue: raw) == .complete, var buffer = CMSampleBufferGetImageBuffer(sample) else { return }
        if let scaler, scaler.takes(buffer) {
            let t0 = CACurrentMediaTime()
            guard let scaled = scaler.scale(buffer) else { return }
            let ms = (CACurrentMediaTime() - t0) * 1000
            buffer = scaled
            lock.lock(); scaling.append(ms); lock.unlock()
        }
        let now = HostClock.nowUs()
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        let row = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let y = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!.assumingMemoryBound(to: UInt8.self)[(h / 2) * row + w / 2]
        CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
        lock.lock()
        if first == nil { first = buffer }
        if waiting, (y > 128) == wantBright, now >= since {
            ready.append(Double(now - since) / 1000)
            waiting = false
        }
        lock.unlock()
    }
}

/// A running capture of a display at `width`×`height` (the app's settings), its frames to `frames`
func startAppCapture(_ id: CGDirectDisplayID, width: Int, height: Int, fps: Int, _ frames: AppFrames) -> SCStream? {
    var content: SCShareableContent?
    var listed = false
    SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { c, _ in
        DispatchQueue.main.async { content = c; listed = true }
    }
    _ = waitFor(4) { listed }
    guard let display = content?.displays.first(where: { $0.displayID == id }) else { return nil }
    let stream = SCStream(filter: SCContentFilter(display: display, excludingWindows: []),
                          configuration: streamConfiguration(width: width, height: height, fps: fps), delegate: nil)
    guard (try? stream.addStreamOutput(frames, type: .screen,
                                       sampleHandlerQueue: DispatchQueue(label: "bench.clarity", qos: .userInteractive))) != nil
    else { return nil }
    var started = false
    stream.startCapture { _ in DispatchQueue.main.async { started = true } }
    _ = waitFor(4) { started }
    return started ? stream : nil
}

func stopAppCapture(_ stream: SCStream?) {
    guard let stream else { return }
    var stopped = false
    stream.stopCapture { _ in DispatchQueue.main.async { stopped = true } }
    _ = waitFor(3) { stopped }
}

func runClarityScreen(shots: String) {
    startAppKit()
    report.line("screens-bench clarity screen — \(stamp()) — \(machineLine())")
    guard CGPreflightScreenCaptureAccess() else {
        _ = CGRequestScreenCaptureAccess()
        report.line("NEEDS Screen Recording for \"Screens Bench\" (System Settings → Privacy & Security), then run it again")
        exit(2)
    }
    try? FileManager.default.createDirectory(atPath: shots, withIntermediateDirectories: true)
    report.line("A 1920×1080 PC; its screen a temporary Retina display at 120 Hz (as the app makes it), the page drawn")
    report.line("live by AppKit. Up to 1.1.2: ScreenCaptureKit captures at 1920×1080 (its own scaling). Now: captured")
    report.line("whole and made 1920×1080 by FrameScaler. Both against the whole capture scaled with Lanczos.")
    let pc = ScreenSize(width: 1920, height: 1080)
    let sizes = [ScreenSize(width: 1536, height: 864), ScreenSize(width: 2560, height: 1440)]
    let display = VirtualDisplayManager()
    var ready: Bool?
    guard display.createDisplay(width: sizes[0].width, height: sizes[0].height, refreshHz: 120,
                                identity: VirtualDisplayManager.Identity(name: "Clarity Bench", product: 0xEDCE,
                                                                         serial: ScreenPlan.serial(deviceId: "clarity-bench")),
                                sizes: sizes, retina: true, retinaSizes: sizes) else {
        report.line("NOT MADE"); exit(1)
    }
    display.whenActive { ready = $0 }
    _ = waitFor(6) { ready != nil }
    let id = display.virtualDisplayID
    pump(1.0)
    var shotParts: [(String, Bitmap)] = []

    for size in sizes {
        _ = display.setSize(size, retina: true)
        pump(1.0)
        guard let s = screen(for: id), let pixels = VirtualDisplayManager.pixelSize(of: id) else { continue }
        report.line("")
        report.line("Screen of \(size.text) points, \(pixels.text) pixels (\(f(Double(pixels.width) / Double(pc.width), 2)) : 1):")
        guard pixels.width > pc.width, let scaler = FrameScaler(source: pixels, size: pc),
              let scaler2 = FrameScaler(source: pixels, size: pc, lobes: 2) else {
            report.line("  no Retina picture larger than the PC's (\(pixels.text))"); continue
        }

        // The page, still
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: s.frame.size), styleMask: [.borderless],
                              backing: .buffered, defer: false, screen: s)
        window.isReleasedWhenClosed = false
        window.contentView = PageView(frame: NSRect(origin: .zero, size: s.frame.size))
        window.setFrame(s.frame, display: true)
        window.orderFrontRegardless()
        pump(1.0)
        func still(_ w: Int, _ h: Int, _ scaler: FrameScaler?) -> CVPixelBuffer? {
            let frames = AppFrames(scaler: scaler)
            let stream = startAppCapture(id, width: w, height: h, fps: 60, frames)
            _ = waitFor(2) { frames.frame != nil }
            pump(0.3)
            stopAppCapture(stream)
            return frames.frame
        }
        guard let whole = still(pixels.width, pixels.height, nil), let before = still(pc.width, pc.height, nil),
              let now = still(pixels.width, pixels.height, scaler), let now2 = still(pixels.width, pixels.height, scaler2) else {
            report.line("  NO PICTURE"); window.orderOut(nil); continue
        }
        let reference = scaleLanczos(rgb(fromNV12: whole).image, to: pc.width, pc.height)
        let oldWay = rgbOnThePC(before, .bilinear), newWay = rgbOnThePC(now, .bilinear), newWay2 = rgbOnThePC(now2, .bilinear)
        let parts = pageParts(points: size.width, pcWidth: pc.width)
        report.line("  Against Lanczos             brightness   R, G, B   small text")
        for (label, b) in [("ScreenCaptureKit scales   ", oldWay), ("FrameScaler, Lanczos-3   ", newWay),
                           ("FrameScaler, Lanczos-2   ", newWay2)] {
            report.line("    \(label)  \(f(psnr(b, reference), 2)) dB     \(f(psnrRGB(b, reference), 2)) dB  \(f(psnrRGB(b, reference, parts.smallText), 2)) dB")
        }
        let sm = parts.smallText
        shotParts.append(("\(size.text): whole capture, Lanczos (reference), 3×", crop(reference, x: Int(sm.minX), y: Int(sm.minY), w: 320, h: 48)))
        shotParts.append(("\(size.text): ScreenCaptureKit scales (up to 1.1.2)", crop(oldWay, x: Int(sm.minX), y: Int(sm.minY), w: 320, h: 48)))
        shotParts.append(("\(size.text): FrameScaler, Lanczos-3", crop(newWay, x: Int(sm.minX), y: Int(sm.minY), w: 320, h: 48)))
        shotParts.append(("\(size.text): FrameScaler, Lanczos-2", crop(newWay2, x: Int(sm.minX), y: Int(sm.minY), w: 320, h: 48)))
        window.orderOut(nil)

        // A change until the frame is ready for the encoder: 40 changes each way, capture at 60 FPS
        let square = NSWindow(contentRect: NSRect(origin: .zero, size: s.frame.size), styleMask: [.borderless],
                              backing: .buffered, defer: false, screen: s)
        square.isReleasedWhenClosed = false
        let view = NSView(frame: NSRect(origin: .zero, size: s.frame.size))
        view.wantsLayer = true
        view.layer?.backgroundColor = CGColor(gray: 0.1, alpha: 1)
        square.contentView = view
        square.setFrame(s.frame, display: true)
        square.orderFrontRegardless()
        pump(0.8)
        for (label, w, h, using) in [("ScreenCaptureKit scales (up to 1.1.2)", pc.width, pc.height, nil),
                                     ("captured whole + Lanczos-3           ", pixels.width, pixels.height, scaler),
                                     ("captured whole + Lanczos-2           ", pixels.width, pixels.height, scaler2),
                                     ("ScreenCaptureKit scales, again       ", pc.width, pc.height, nil)] as [(String, Int, Int, FrameScaler?)] {
            let frames = AppFrames(scaler: using)
            let stream = startAppCapture(id, width: w, height: h, fps: 60, frames)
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
                frames.expect(bright: bright, changedAt: HostClock.nowUs())
                _ = waitFor(0.5) { !frames.isWaiting }
            }
            stopAppCapture(stream)
            let ms = frames.readyMs, scale = frames.scalingMs
            report.line("  \(label): \(ms.count) changes; ready for the encoder after \(f(average(ms), 1)) ms average, "
                        + "median \(f(percentile(ms, 0.5), 1)), p95 \(f(percentile(ms, 0.95), 1))"
                        + (scale.isEmpty ? "" : "; scaling \(f(average(scale), 2)) ms average, p95 \(f(percentile(scale, 0.95), 2))"))
            pump(0.3)
        }
        square.orderOut(nil)
    }
    display.destroyDisplay()
    _ = waitFor(3) { !activeDisplays().contains(id) }
    savePNG(column(shotParts).image, "\(shots)/clarity-screen.png")
    report.line("")
    report.line("Pictures: \(shots)")
    for line in BenchLog.take() { report.line("  " + line) }
    report.line("DONE")
    exit(0)
}
