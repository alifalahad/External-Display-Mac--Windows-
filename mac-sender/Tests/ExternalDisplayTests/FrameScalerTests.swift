// =============================================================================
// FrameScalerTests.swift — Clarity (1.1.3): a Retina picture made as small as
// its PC's pixels on the GPU, with Lanczos
// =============================================================================

import CoreVideo
import XCTest
@testable import ExternalDisplay

final class FrameScalerTests: XCTestCase {

    // ── The filter ──────────────────────────────────────────────────────────

    /// Where each output sample's weights put it (their centre of mass), in source samples
    private func centres(_ f: FrameScaler.Filter) -> [Double] {
        (0..<f.first.count).map { o in
            (0..<f.taps).reduce(0.0) { $0 + Double(f.weights[o * f.taps + $1]) * Double(Int(f.first[o]) + $1) }
        }
    }

    func testAtTheSameSizeEverySampleIsItself() {
        for f in [FrameScaler.lumaFilter(from: 64, to: 64), FrameScaler.chromaFilterAcross(from: 64, to: 64),
                  FrameScaler.chromaFilterDown(from: 64, to: 64)] {
            for o in 0..<f.first.count {
                for k in 0..<f.taps {
                    let i = Int(f.first[o]) + k
                    XCTAssertEqual(Double(f.weights[o * f.taps + k]), i == o ? 1 : 0, accuracy: 1e-6)
                }
            }
        }
    }

    func testShrinkingWidensTheFilterSoEveryPixelCounts() {
        // 1920×1080 at 125 % (1.6 : 1), a 2560×1440 screen on it (2.67 : 1), 2 : 1
        for (from, to) in [(3072, 1920), (5120, 1920), (3840, 1920), (2880, 1080)] {
            let f = FrameScaler.lumaFilter(from: from, to: to)
            let ratio = Double(from) / Double(to)
            XCTAssertEqual(f.taps, Int((6 * ratio).rounded(.up)) + 1)
            XCTAssertEqual(f.first.count, to)
            for o in 0..<to {
                let row = f.weights[(o * f.taps)..<((o + 1) * f.taps)]
                XCTAssertEqual(Double(row.reduce(0, +)), 1, accuracy: 1e-5)
            }
            // Every source pixel is read by some output pixel, with weight
            var read = [Float](repeating: 0, count: from)
            for o in 0..<to {
                for k in 0..<f.taps {
                    let i = Int(f.first[o]) + k
                    if i >= 0 && i < from { read[i] += abs(f.weights[o * f.taps + k]) }
                }
            }
            XCTAssertTrue(read.allSatisfy { $0 > 0.05 }, "\(from) → \(to): a source pixel would not count")
        }
    }

    func testBrightnessSamplesKeepTheirPlace() {
        // Output pixel o covers source pixels (o·r … (o+1)·r): its centre (o + ½)·r − ½
        let f = FrameScaler.lumaFilter(from: 3840, to: 1920)
        let c = centres(f)
        for o in 10..<1910 { XCTAssertEqual(c[o], 2 * Double(o) + 0.5, accuracy: 1e-4) }
        // 2 : 1 is symmetric: the weights either side of the centre are the same
        let o = 100, start = Int(f.first[o])
        for k in 0..<f.taps {
            let d = Double(start + k) - (2 * Double(o) + 0.5)
            let mirror = Int((2 * Double(o) + 0.5 - d).rounded()) - start
            if mirror >= 0 && mirror < f.taps {
                XCTAssertEqual(f.weights[o * f.taps + k], f.weights[o * f.taps + mirror], accuracy: 1e-6)
            }
        }
    }

    func testColourSamplesStayWhereTheEncoderAndThePCExpectThem() {
        // Across: beside every second brightness sample ("left"). Output colour sample u sits on output
        // pixel 2u, whose centre is at source pixel (2u + ½)·r − ½; source colour sample i sits on source
        // pixel 2i. At 2 : 1 that is source colour sample 2u + ¼.
        let across = centres(FrameScaler.chromaFilterAcross(from: 3840, to: 1920))
        for u in 10..<950 { XCTAssertEqual(across[u], 2 * Double(u) + 0.25, accuracy: 0.005) }
        // Down: between two rows. Output colour row v lies between output rows 2v and 2v+1, at source row
        // (2v + 1)·r − ½; source colour row j between source rows 2j and 2j+1. At 2 : 1: 2v + ½.
        let down = centres(FrameScaler.chromaFilterDown(from: 2160, to: 1080))
        for v in 10..<530 { XCTAssertEqual(down[v], 2 * Double(v) + 0.5, accuracy: 1e-4) }
        // 1.6 : 1 (1920×1080 at 125 %): a kernel sampled off its centre leans by about a thousandth
        let r = 3072.0 / 1920.0
        let across16 = centres(FrameScaler.chromaFilterAcross(from: 3072, to: 1920))
        for u in 10..<950 { XCTAssertEqual(across16[u], ((2 * Double(u) + 0.5) * r - 0.5) / 2, accuracy: 0.005) }
    }

    func testWeightsReachTheShadersAsHalfFloatsOnEveryMac() {
        // Exact values, rounding, ties to even, the edges of the range (Float16 itself is missing on Intel)
        XCTAssertEqual(FrameScaler.halfBits(0), 0x0000)
        XCTAssertEqual(FrameScaler.halfBits(-0.0), 0x8000)
        XCTAssertEqual(FrameScaler.halfBits(1), 0x3C00)
        XCTAssertEqual(FrameScaler.halfBits(-2), 0xC000)
        XCTAssertEqual(FrameScaler.halfBits(0.5), 0x3800)
        XCTAssertEqual(FrameScaler.halfBits(65504), 0x7BFF)
        XCTAssertEqual(FrameScaler.halfBits(70000), 0x7C00)
        XCTAssertEqual(FrameScaler.halfBits(1 + 1.0 / 2048), 0x3C00)          // halfway: to even
        XCTAssertEqual(FrameScaler.halfBits(1 + 3.0 / 2048), 0x3C02)          // halfway: to even, up
        XCTAssertEqual(FrameScaler.halfBits(Float.leastNormalMagnitude), 0)
        XCTAssertEqual(FrameScaler.halfBits(Float(pow(2.0, -24.0))), 0x0001)   // the smallest half
        #if arch(arm64)
        // Every weight a scaler makes, and a sweep, the same as the hardware's conversion
        var values = FrameScaler.lumaFilter(from: 5120, to: 1920).weights + FrameScaler.chromaFilterDown(from: 1728, to: 1080).weights
        for i in 0..<20_000 { values.append(Float(i - 10_000) / 4_096) }
        for v in values { XCTAssertEqual(FrameScaler.halfBits(v), Float16(v).bitPattern, "\(v)") }
        #endif
    }

    // ── On the GPU ──────────────────────────────────────────────────────────

    /// Full-range NV12, as ScreenCaptureKit captures, with brightness and colour from functions
    private func picture(_ w: Int, _ h: Int, y: (Int, Int) -> UInt8, cb: (Int, Int) -> UInt8,
                         cr: (Int, Int) -> UInt8) -> CVPixelBuffer {
        var made: CVPixelBuffer?
        let attributes: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any],
                                           kCVPixelBufferMetalCompatibilityKey: true]
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, attributes as CFDictionary, &made)
        let buffer = made!
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferChromaLocationTopFieldKey, kCVImageBufferChromaLocation_Left, .shouldPropagate)
        CVPixelBufferLockBaseAddress(buffer, [])
        let yp = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!.assumingMemoryBound(to: UInt8.self)
        let yr = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let cp = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)!.assumingMemoryBound(to: UInt8.self)
        let cr2 = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        for j in 0..<h { for i in 0..<w { yp[j * yr + i] = y(i, j) } }
        for j in 0..<(h / 2) {
            for i in 0..<(w / 2) {
                cp[j * cr2 + 2 * i] = cb(i, j)
                cp[j * cr2 + 2 * i + 1] = cr(i, j)
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return buffer
    }

    private func plane(_ buffer: CVPixelBuffer, _ index: Int, channel: Int, channels: Int) -> [[Double]] {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let p = CVPixelBufferGetBaseAddressOfPlane(buffer, index)!.assumingMemoryBound(to: UInt8.self)
        let row = CVPixelBufferGetBytesPerRowOfPlane(buffer, index)
        let w = CVPixelBufferGetWidthOfPlane(buffer, index), h = CVPixelBufferGetHeightOfPlane(buffer, index)
        return (0..<h).map { j in (0..<w).map { i in Double(p[j * row + i * channels + channel]) } }
    }

    /// The same filter on the CPU, in doubles: what the GPU should come close to
    private func reference(_ src: [[Double]], across: FrameScaler.Filter, down: FrameScaler.Filter) -> [[Double]] {
        let h = src.count, w = src[0].count
        let wide = (0..<h).map { j in
            (0..<across.first.count).map { o in
                (0..<across.taps).reduce(0.0) {
                    $0 + Double(across.weights[o * across.taps + $1]) * src[j][min(max(Int(across.first[o]) + $1, 0), w - 1)]
                }
            }
        }
        return (0..<down.first.count).map { o in
            (0..<wide[0].count).map { i in
                let v = (0..<down.taps).reduce(0.0) {
                    $0 + Double(down.weights[o * down.taps + $1]) * wide[min(max(Int(down.first[o]) + $1, 0), h - 1)][i]
                }
                return min(max(v, 0), 255)
            }
        }
    }

    private func scaler(_ from: ScreenSize, _ to: ScreenSize) throws -> FrameScaler {
        guard let s = FrameScaler(source: from, size: to) else { throw XCTSkip("No Metal device here") }
        return s
    }

    func testAFlatPictureStaysFlat() throws {
        let s = try scaler(ScreenSize(width: 640, height: 360), ScreenSize(width: 400, height: 224))
        let input = picture(640, 360, y: { _, _ in 100 }, cb: { _, _ in 90 }, cr: { _, _ in 170 })
        let output = try XCTUnwrap(s.scale(input))
        XCTAssertEqual(CVPixelBufferGetWidth(output), 400)
        XCTAssertEqual(CVPixelBufferGetHeight(output), 224)
        XCTAssertEqual(CVPixelBufferGetPixelFormatType(output), kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
        XCTAssertTrue(plane(output, 0, channel: 0, channels: 1).joined().allSatisfy { abs($0 - 100) <= 1 })
        XCTAssertTrue(plane(output, 1, channel: 0, channels: 2).joined().allSatisfy { abs($0 - 90) <= 1 })
        XCTAssertTrue(plane(output, 1, channel: 1, channels: 2).joined().allSatisfy { abs($0 - 170) <= 1 })
    }

    func testTheGPUMakesWhatTheFilterSays() throws {
        // Text-like detail: thin strokes, a hard edge, a ramp, and colour that changes with them
        let (w, h, ow, oh) = (640, 360, 400, 224)
        let s = try scaler(ScreenSize(width: w, height: h), ScreenSize(width: ow, height: oh))
        let input = picture(w, h,
                            y: { i, j in i % 7 == 0 || j % 5 == 0 ? 20 : (i > 300 ? 235 : UInt8(i * 255 / 640)) },
                            cb: { i, j in (i / 3 + j) % 4 == 0 ? 40 : 128 },
                            cr: { i, _ in i > 150 ? 200 : 128 })
        let output = try XCTUnwrap(s.scale(input))
        let checks: [(Int, Int, FrameScaler.Filter, FrameScaler.Filter)] = [
            (0, 0, FrameScaler.lumaFilter(from: w, to: ow), FrameScaler.lumaFilter(from: h, to: oh)),
            (1, 0, FrameScaler.chromaFilterAcross(from: w, to: ow), FrameScaler.chromaFilterDown(from: h, to: oh)),
            (1, 1, FrameScaler.chromaFilterAcross(from: w, to: ow), FrameScaler.chromaFilterDown(from: h, to: oh)),
        ]
        for (index, channel, across, down) in checks {
            let channels = index == 0 ? 1 : 2
            let want = reference(plane(input, index, channel: channel, channels: channels), across: across, down: down)
            let got = plane(output, index, channel: channel, channels: channels)
            var worst = 0.0
            for j in 0..<want.count { for i in 0..<want[0].count { worst = max(worst, abs(want[j][i] - got[j][i])) } }
            XCTAssertLessThanOrEqual(worst, 1.0, "plane \(index) channel \(channel): off by \(worst)")
        }
    }

    func testTheColoursAreDescribedAsBefore() throws {
        let s = try scaler(ScreenSize(width: 64, height: 36), ScreenSize(width: 40, height: 22))
        let output = try XCTUnwrap(s.scale(picture(64, 36, y: { _, _ in 0 }, cb: { _, _ in 128 }, cr: { _, _ in 128 })))
        XCTAssertEqual(CVBufferCopyAttachment(output, kCVImageBufferYCbCrMatrixKey, nil) as? String,
                       kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String)
        XCTAssertEqual(CVBufferCopyAttachment(output, kCVImageBufferChromaLocationTopFieldKey, nil) as? String,
                       kCVImageBufferChromaLocation_Left as String)
        XCTAssertEqual(CVBufferCopyAttachment(output, kCVImageBufferColorPrimariesKey, nil) as? String,
                       kCVImageBufferColorPrimaries_ITU_R_709_2 as String)
    }

    func testOnlyShrinkingIsItsJob() throws {
        _ = try scaler(ScreenSize(width: 64, height: 36), ScreenSize(width: 40, height: 22))   // Metal is there
        XCTAssertNil(FrameScaler(source: ScreenSize(width: 40, height: 22), size: ScreenSize(width: 64, height: 36)))
        XCTAssertNil(FrameScaler(source: ScreenSize(width: 64, height: 36), size: ScreenSize(width: 64, height: 36)))
        // A frame of another size (from before a change) is not its to take
        let s = try scaler(ScreenSize(width: 64, height: 36), ScreenSize(width: 40, height: 22))
        let other = picture(40, 22, y: { _, _ in 0 }, cb: { _, _ in 128 }, cr: { _, _ in 128 })
        XCTAssertFalse(s.takes(other))
        XCTAssertNil(s.scale(other))
    }
}
