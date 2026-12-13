// =============================================================================
// FrameScaler.swift — A Retina screen made as small as its PC's pixels, crisply
// =============================================================================
// Clarity (1.1.3). A PC's screen is drawn as Retina (R12), and its picture has
// to shrink to the PC's pixels: 3072×1728 to 1920×1080 for a 1920×1080 PC at
// 125 %, 5120×2880 to 1920×1080 for a 2560×1440 screen on it.
// ScreenCaptureKit's own scaling left strokes uneven (29.7 dB from Lanczos,
// `screens-bench sharpness screen`), the more so the more it shrinks. So such
// a screen is captured whole and made smaller here, on the GPU, with Lanczos,
// widened by the ratio so that every pixel of the screen counts and no thin
// stroke falls between samples. Brightness and colour each in its own plane,
// the colour samples where H.264 puts them and the PC reads them ("left":
// beside every second brightness sample, between two rows). What comes out is
// what the encoder took before: full-range NV12, BT.709, at the PC's pixels.
// The GPU's time counts (it idles between frames, at a low clock): two passes,
// each thread four outputs with the weights kept, the taps fixed when the
// pipeline is made. `screens-bench clarity` measures it (docs/PERFORMANCE.md).
// Made on any thread; scale() on one queue at a time (the capture queue).
// =============================================================================

import CoreVideo
import Metal
import QuartzCore

/// Sendable by hand: made on one thread, then used on one queue at a time
final class FrameScaler: @unchecked Sendable {

    /// One direction of the filter: for each sample it makes, the first sample
    /// it reads and `taps` weights (summing to 1). Samples beyond the picture
    /// repeat its edge.
    struct Filter: Equatable {
        let taps: Int
        let first: [Int32]
        let weights: [Float]

        /// The weights tap by tap (every output's first weight, then their second, …):
        /// neighbouring threads read neighbouring weights
        var byTap: [Float] {
            let outputs = first.count
            var out = [Float](repeating: 0, count: weights.count)
            for o in 0..<outputs { for k in 0..<taps { out[k * outputs + o] = weights[o * taps + k] } }
            return out
        }

        /// The same filter with every tap within `count` samples: a tap beyond the picture
        /// adds its weight to the edge sample (what repeating the edge does), the window moved
        /// inside. The shaders then never look past the picture.
        func folded(into count: Int) -> Filter {
            guard count >= taps else { return self }
            var newFirst = [Int32](), newWeights = [Float]()
            newFirst.reserveCapacity(first.count)
            newWeights.reserveCapacity(weights.count)
            for o in 0..<first.count {
                let start = Int(first[o])
                let moved = min(max(start, 0), count - taps)
                var row = [Float](repeating: 0, count: taps)
                for k in 0..<taps { row[min(max(start + k, 0), count - 1) - moved] += weights[o * taps + k] }
                newFirst.append(Int32(moved))
                newWeights.append(contentsOf: row)
            }
            return Filter(taps: taps, first: newFirst, weights: newWeights)
        }

        /// For a thread that makes `n` outputs side by side from one window: each group's window
        /// starts on a texel's edge (`perTexel` samples a texel) and is `count` texels long, the
        /// same for every group and inside the picture of `samples` samples; each output's weights
        /// at its place in the window (zero where its taps do not reach). Weights by window
        /// position, the group's outputs side by side: group by group (`byGroup`, one group a row
        /// of threads) or position by position (neighbouring threads, neighbouring weights).
        func grouped(by n: Int, perTexel: Int, samples: Int, byGroup: Bool)
            -> (count: Int, start: [Int32], weights: [Float]) {
            let f = folded(into: samples)
            let outputs = f.first.count
            let groups = (outputs + n - 1) / n
            let totalTexels = (samples + perTexel - 1) / perTexel
            var count = 1
            var firstTexels = [Int](repeating: 0, count: groups)
            for g in 0..<groups {
                let t0 = Int(f.first[g * n]) / perTexel
                let end = Int(f.first[min(g * n + n, outputs) - 1]) + f.taps   // past the group's last sample
                firstTexels[g] = t0
                count = max(count, (end - t0 * perTexel + perTexel - 1) / perTexel)
            }
            let window = count * perTexel
            var weights = [Float](repeating: 0, count: groups * window * n)
            var start = [Int32](repeating: 0, count: groups)
            for g in 0..<groups {
                let t0 = max(0, min(firstTexels[g], totalTexels - count))   // the window inside the picture
                start[g] = Int32(t0)
                for j in 0..<n where g * n + j < outputs {
                    let o = g * n + j
                    for k in 0..<f.taps {
                        let m = Int(f.first[o]) + k - t0 * perTexel
                        let place = byGroup ? (g * window + m) : (m * groups + g)
                        weights[place * n + j] += f.weights[o * f.taps + k]
                    }
                }
            }
            return (count, start, weights)
        }
    }

    /// Lobes of the sinc each way: 3 the sharpest without visible ringing, 2 a little softer for
    /// two thirds of the work
    static let defaultLobes = 3.0

    /// The longest window a thread across keeps weights for (the shaders' arrays), in samples
    static let maxTaps = 32
    /// The longest window down, in rows
    static let maxRows = 64

    /// A weight as the shaders' `half` (IEEE 754 binary16), rounded to the nearest, ties to even.
    /// By hand: Swift's Float16 does not exist on Intel Macs.
    static func halfBits(_ value: Float) -> UInt16 {
        let bits = value.bitPattern
        let sign = UInt16((bits >> 16) & 0x8000)
        let exponent = Int((bits >> 23) & 0xFF)
        let mantissa = bits & 0x7F_FFFF
        if exponent == 0xFF { return sign | 0x7C00 | (mantissa != 0 ? 0x200 : 0) }   // infinity, NaN
        let e = exponent - 127 + 15
        if e >= 31 { return sign | 0x7C00 }                     // too large: infinity
        if e <= 0 {                                            // a subnormal half, or zero
            guard e >= -10 else { return sign }
            let m = mantissa | 0x80_0000
            let shift = UInt32(14 - e)
            var half = UInt16(m >> shift)
            let rest = m & ((1 << shift) - 1), halfway = UInt32(1) << (shift - 1)
            if rest > halfway || (rest == halfway && half & 1 == 1) { half += 1 }
            return sign | half
        }
        var half = UInt16(e << 10) | UInt16(mantissa >> 13)
        let rest = mantissa & 0x1FFF
        if rest > 0x1000 || (rest == 0x1000 && half & 1 == 1) { half += 1 }   // may carry into the exponent: right
        return sign | half
    }

    static func lanczos(_ x: Double, lobes: Double = defaultLobes) -> Double {
        let ax = abs(x)
        if ax < 1e-9 { return 1 }
        guard ax < lobes else { return 0 }
        let px = Double.pi * x
        return lobes * sin(px) * sin(px / lobes) / (px * px)
    }

    /// `outputs` samples, `ratio` source samples to each; `center(o)`: where
    /// sample o lies among the source samples (source sample i at i). Shrinking
    /// widens the filter by the ratio, so that every source sample counts.
    static func filter(outputs: Int, ratio: Double, lobes: Double = defaultLobes, center: (Int) -> Double) -> Filter {
        let stretch = max(ratio, 1)
        let reach = lobes * stretch
        let taps = Int((2 * reach).rounded(.up)) + 1
        var first = [Int32](), weights = [Float]()
        first.reserveCapacity(outputs)
        weights.reserveCapacity(outputs * taps)
        for o in 0..<outputs {
            let c = center(o)
            let start = Int((c - reach).rounded(.up))
            var row = [Double](repeating: 0, count: taps)
            var sum = 0.0
            for k in 0..<taps {
                row[k] = lanczos((Double(start + k) - c) / stretch, lobes: lobes)
                sum += row[k]
            }
            first.append(Int32(start))
            weights.append(contentsOf: row.map { Float($0 / sum) })
        }
        return Filter(taps: taps, first: first, weights: weights)
    }

    /// Brightness: pixel k's centre at k
    static func lumaFilter(from source: Int, to size: Int, lobes: Double = defaultLobes) -> Filter {
        let r = Double(source) / Double(size)
        return filter(outputs: size, ratio: r, lobes: lobes) { (Double($0) + 0.5) * r - 0.5 }
    }

    /// Colour across a row: each sample beside every second brightness sample
    /// ("left", H.264's chroma location 0: as ScreenCaptureKit makes it and the
    /// PC reads it)
    static func chromaFilterAcross(from source: Int, to size: Int, lobes: Double = defaultLobes) -> Filter {
        let r = Double(source) / Double(size)
        return filter(outputs: size / 2, ratio: r, lobes: lobes) { ((2 * Double($0) + 0.5) * r - 0.5) / 2 }
    }

    /// Colour down a column: each sample between two rows of brightness
    static func chromaFilterDown(from source: Int, to size: Int, lobes: Double = defaultLobes) -> Filter {
        let r = Double(source) / Double(size)
        return filter(outputs: size / 2, ratio: r, lobes: lobes) { ((2 * Double($0) + 1) * r - 1) / 2 }
    }

    // ── The GPU's part ──────────────────────────────────────────────────────

    /// The picture it takes (the screen's pixels) and the one it makes (the PC's)
    let source: ScreenSize
    let size: ScreenSize
    let lobes: Double

    /// Across, each thread makes this many rows with one set of weights (the shaders' PER)
    private static let perThread = 4

    private struct Pass {
        let pipeline: MTLComputePipelineState
        let first: MTLBuffer     // down: an output row's first source row; across: its first texel
        let weights: MTLBuffer
        let across: Bool
    }

    private final class Kernels {
        let device: MTLDevice
        let library: MTLLibrary
        private var pipelines: [String: MTLComputePipelineState] = [:]
        private let lock = NSLock()

        init(device: MTLDevice, library: MTLLibrary) {
            self.device = device
            self.library = library
        }

        /// A pass's pipeline with its count fixed (taps down, texels across: its loops unrolled); made once
        func pipeline(_ name: String, count: Int) -> MTLComputePipelineState? {
            let key = "\(name)-\(count)"
            lock.lock()
            defer { lock.unlock() }
            if let made = pipelines[key] { return made }
            let constants = MTLFunctionConstantValues()
            var value = Int32(count)
            constants.setConstantValue(&value, type: .int, index: 0)
            guard let function = try? library.makeFunction(name: name, constantValues: constants),
                  let made = try? device.makeComputePipelineState(function: function) else { return nil }
            pipelines[key] = made
            return made
        }
    }

    /// Made once, for every screen: nil without Metal (ScreenCaptureKit scales then)
    private static let kernels: Kernels? = {
        guard let device = MTLCreateSystemDefaultDevice() else {
            Log.warning(.capture, "No Metal device: ScreenCaptureKit scales Retina screens")
            return nil
        }
        do {
            return Kernels(device: device, library: try device.makeLibrary(source: shaderSource, options: nil))
        } catch {
            Log.warning(.capture, "The Retina scaler did not compile (\(error)): ScreenCaptureKit scales Retina screens")
            return nil
        }
    }()

    private let kernels: Kernels
    /// Its own queue: several screens' frames do not wait for each other
    private let queue: MTLCommandQueue
    private let cache: CVMetalTextureCache
    private let pool: CVPixelBufferPool
    /// After the pass down: four brightness columns, or two colour samples, a texel
    private let lumaTall: MTLTexture     // ⌈source.width/4⌉ × size.height
    private let chromaTall: MTLTexture   // ⌈source.width/4⌉ × size.height/2
    private let passes: [Pass]           // brightness down, colour down, brightness across, colour across

    /// Nil when it cannot (no Metal, or the picture would grow: only shrinking is its job)
    init?(source: ScreenSize, size: ScreenSize, lobes: Double = FrameScaler.defaultLobes) {
        guard source.width >= size.width, source.height >= size.height, source != size,
              size.width >= 2, size.height >= 2, size.width % 2 == 0, size.height % 2 == 0,
              source.width % 2 == 0, source.height % 2 == 0, lobes >= 1,
              let kernels = Self.kernels else { return nil }
        self.source = source
        self.size = size
        self.lobes = lobes
        self.kernels = kernels
        let device = kernels.device
        guard let queue = device.makeCommandQueue() else { return nil }
        self.queue = queue

        var made: CVMetalTextureCache?
        let usage = MTLTextureUsage([.shaderRead, .shaderWrite]).rawValue
        guard CVMetalTextureCacheCreate(nil, nil, device, [kCVMetalTextureUsage: NSNumber(value: usage)] as CFDictionary,
                                        &made) == kCVReturnSuccess, let cache = made else { return nil }
        self.cache = cache

        var madePool: CVPixelBufferPool?
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelBufferWidthKey: size.width,
            kCVPixelBufferHeightKey: size.height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any],
            kCVPixelBufferMetalCompatibilityKey: true,
        ]
        guard CVPixelBufferPoolCreate(nil, [kCVPixelBufferPoolMinimumBufferCountKey: 4] as CFDictionary,
                                      attributes as CFDictionary, &madePool) == kCVReturnSuccess,
              let pool = madePool else { return nil }
        self.pool = pool

        func tall(_ w: Int, _ h: Int) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]
            d.storageMode = .private
            return device.makeTexture(descriptor: d)
        }
        let texelsAcross = (source.width + 3) / 4   // the planes read four bytes a texel
        guard let lumaTall = tall(texelsAcross, size.height), let chromaTall = tall(texelsAcross, size.height / 2)
        else { return nil }
        self.lumaTall = lumaTall
        self.chromaTall = chromaTall

        func buffer<T>(_ values: [T]) -> MTLBuffer? {
            values.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: max($0.count, 4), options: .storageModeShared) }
        }
        // Down: four output rows a thread, one texel column (four brightness pixels, two colour samples)
        func down(_ f: Filter, rows: Int) -> Pass? {
            let g = f.grouped(by: 4, perTexel: 1, samples: rows, byGroup: true)
            guard g.count <= Self.maxRows, let pipeline = kernels.pipeline("down", count: g.count),
                  let first = buffer(g.start), let weights = buffer(g.weights.map(Self.halfBits)) else { return nil }
            return Pass(pipeline: pipeline, first: first, weights: weights, across: false)
        }
        // Across: a texel of the PC's plane a thread (four brightness pixels, two colour samples), four rows
        func across(_ f: Filter, samples: Int, n: Int, perTexel: Int, kernel: String) -> Pass? {
            let g = f.grouped(by: n, perTexel: perTexel, samples: samples, byGroup: false)
            guard g.count * perTexel <= Self.maxTaps, let pipeline = kernels.pipeline(kernel, count: g.count),
                  let first = buffer(g.start), let weights = buffer(g.weights.map(Self.halfBits)) else { return nil }
            return Pass(pipeline: pipeline, first: first, weights: weights, across: true)
        }
        guard let ld = down(Self.lumaFilter(from: source.height, to: size.height, lobes: lobes), rows: source.height),
              let cd = down(Self.chromaFilterDown(from: source.height, to: size.height, lobes: lobes), rows: source.height / 2),
              let la = across(Self.lumaFilter(from: source.width, to: size.width, lobes: lobes),
                              samples: source.width, n: 4, perTexel: 4, kernel: "acrossLuma"),
              let ca = across(Self.chromaFilterAcross(from: source.width, to: size.width, lobes: lobes),
                              samples: source.width / 2, n: 2, perTexel: 2, kernel: "acrossChroma")
        else { return nil }
        passes = [ld, cd, la, ca]
    }

    /// True when it takes this picture (another size: a frame from before a change)
    func takes(_ pixelBuffer: CVPixelBuffer) -> Bool {
        CVPixelBufferGetWidth(pixelBuffer) == source.width && CVPixelBufferGetHeight(pixelBuffer) == source.height
            && CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
    }

    /// The GPU's own time for the last frame (ms): what the benches report beside the wait
    private(set) var lastGPUMs = 0.0
    /// The last frame's time in parts (ms): getting the commands ready, the GPU starting them,
    /// the GPU's own, and from its end until here (the benches)
    private(set) var lastParts = (ready: 0.0, start: 0.0, gpu: 0.0, after: 0.0)

    /// The picture at the PC's pixels; nil when the GPU could not (the frame is left out)
    func scale(_ pixelBuffer: CVPixelBuffer) -> CVPixelBuffer? {
        guard takes(pixelBuffer) else { return nil }
        let began = CACurrentMediaTime()
        var made: CVPixelBuffer?
        // Every plane four bytes a texel: four brightness pixels, or two colour samples
        let texelsAcross = (source.width + 3) / 4, outputTexels = (size.width + 3) / 4
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) == kCVReturnSuccess, let output = made,
              let fromY = texture(pixelBuffer, plane: 0, .rgba8Unorm, width: texelsAcross),
              let fromC = texture(pixelBuffer, plane: 1, .rgba8Unorm, width: texelsAcross),
              let toY = texture(output, plane: 0, .rgba8Unorm, width: outputTexels),
              let toC = texture(output, plane: 1, .rgba8Unorm, width: outputTexels),
              let commands = queue.makeCommandBuffer(),
              let encoder = commands.makeComputeCommandEncoder() else { return nil }
        let io: [(MTLTexture, MTLTexture)] = [(fromY.texture, lumaTall), (fromC.texture, chromaTall),
                                              (lumaTall, toY.texture), (chromaTall, toC.texture)]
        for (pass, (from, to)) in zip(passes, io) { run(encoder, pass, from: from, to: to) }
        encoder.endEncoding()
        commands.commit()
        let committed = CACurrentMediaTime()
        commands.waitUntilCompleted()
        let ended = CACurrentMediaTime()
        // The textures (and with them the surfaces) are kept until the GPU is done
        withExtendedLifetime((fromY, fromC, toY, toC)) {}
        guard commands.status == .completed else {
            Log.every(10, key: "frame-scaler-failed", .warning, .capture,
                      "The Retina scaler failed (\(commands.error.map { "\($0)" } ?? "?")): a frame left out")
            return nil
        }
        lastGPUMs = (commands.gpuEndTime - commands.gpuStartTime) * 1000
        lastParts = ((committed - began) * 1000, (commands.gpuStartTime - committed) * 1000, lastGPUMs,
                     (ended - commands.gpuEndTime) * 1000)
        Self.describe(output, like: pixelBuffer)
        return output
    }

    /// The colours as ScreenCaptureKit's frames carry them: what the encoder writes into the stream
    static func describe(_ output: CVPixelBuffer, like source: CVPixelBuffer) {
        CVBufferPropagateAttachments(source, output)
        let set: [(CFString, CFString)] = [
            (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2),
            (kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2),
            (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2),
            (kCVImageBufferChromaLocationTopFieldKey, kCVImageBufferChromaLocation_Left),
            (kCVImageBufferChromaLocationBottomFieldKey, kCVImageBufferChromaLocation_Left),
        ]
        for (key, value) in set where CVBufferCopyAttachment(output, key, nil) == nil {
            CVBufferSetAttachment(output, key, value, .shouldPropagate)
        }
    }

    private struct Plane {
        let metal: CVMetalTexture
        var texture: MTLTexture { CVMetalTextureGetTexture(metal)! }
    }

    /// A plane as a texture: its own format, or (`width`) four bytes a texel
    private func texture(_ buffer: CVPixelBuffer, plane: Int, _ format: MTLPixelFormat, width: Int? = nil) -> Plane? {
        var made: CVMetalTexture?
        guard CVMetalTextureCacheCreateTextureFromImage(nil, cache, buffer, nil, format,
                                                        width ?? CVPixelBufferGetWidthOfPlane(buffer, plane),
                                                        CVPixelBufferGetHeightOfPlane(buffer, plane),
                                                        plane, &made) == kCVReturnSuccess,
              let metal = made, CVMetalTextureGetTexture(metal) != nil else { return nil }
        return Plane(metal: metal)
    }

    private func run(_ encoder: MTLComputeCommandEncoder, _ pass: Pass, from: MTLTexture, to: MTLTexture) {
        encoder.setComputePipelineState(pass.pipeline)
        encoder.setTexture(from, index: 0)
        encoder.setTexture(to, index: 1)
        encoder.setBuffer(pass.first, offset: 0, index: 0)
        encoder.setBuffer(pass.weights, offset: 0, index: 1)
        // Down: a thread a texel column and four rows; across: a texel of the PC's plane and four rows
        let per = Self.perThread
        let grid = (to.width, (to.height + per - 1) / per)
        let group = MTLSize(width: 32, height: 8, depth: 1)
        encoder.dispatchThreadgroups(MTLSize(width: (grid.0 + 31) / 32, height: (grid.1 + 7) / 8, depth: 1),
                                     threadsPerThreadgroup: group)
    }

    /// The passes, down first, every plane read and written four bytes a texel (four brightness
    /// pixels, or two colour samples). Down: a thread a texel column and four output rows, from
    /// one window of rows. Across: a thread a texel of the PC's plane and four rows, from one
    /// window of texels, its weights kept; the result kept within 0…1. The windows' lengths are
    /// fixed when a pipeline is made (the loops unroll), and the tables keep them inside the
    /// picture (Filter.folded, Filter.grouped).
    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    constant int COUNT [[function_constant(0)]];   // rows of the window down, texels across
    constant int PER = 4;

    kernel void down(texture2d<half, access::read> src [[texture(0)]],
                     texture2d<half, access::write> dst [[texture(1)]],
                     device const int *start [[buffer(0)]],
                     device const half4 *weights [[buffer(1)]],
                     uint2 gid [[thread_position_in_grid]])
    {
        int texels = int(dst.get_width()), outH = int(dst.get_height());
        int y0 = int(gid.y) * PER;
        if (int(gid.x) >= texels || y0 >= outH) return;
        int s = start[gid.y];
        device const half4 *w = weights + int(gid.y) * COUNT;
        half4 a = half4(0.0h), b = half4(0.0h), c = half4(0.0h), d = half4(0.0h);
        for (int m = 0; m < COUNT; m++) {
            half4 v = src.read(uint2(gid.x, s + m));
            half4 k = w[m];
            a += k.x * v; b += k.y * v; c += k.z * v; d += k.w * v;
        }
        dst.write(a, uint2(gid.x, y0));
        if (y0 + 1 < outH) dst.write(b, uint2(gid.x, y0 + 1));
        if (y0 + 2 < outH) dst.write(c, uint2(gid.x, y0 + 2));
        if (y0 + 3 < outH) dst.write(d, uint2(gid.x, y0 + 3));
    }

    kernel void acrossLuma(texture2d<half, access::read> src [[texture(0)]],
                           texture2d<half, access::write> dst [[texture(1)]],
                           device const int *start [[buffer(0)]],
                           device const half4 *weights [[buffer(1)]],
                           uint2 gid [[thread_position_in_grid]])
    {
        int groups = int(dst.get_width()), outH = int(dst.get_height());
        if (int(gid.x) >= groups) return;
        half4 w[32];
        for (int m = 0; m < 4 * COUNT; m++) w[m] = weights[m * groups + int(gid.x)];
        int t0 = start[gid.x];
        for (int r = 0; r < PER; r++) {
            int y = int(gid.y) * PER + r;
            if (y >= outH) return;
            half4 sum = half4(0.0h);
            for (int t = 0; t < COUNT; t++) {
                half4 v = src.read(uint2(t0 + t, y));
                sum += w[4 * t] * v.x + w[4 * t + 1] * v.y + w[4 * t + 2] * v.z + w[4 * t + 3] * v.w;
            }
            dst.write(saturate(sum), uint2(gid.x, y));
        }
    }

    kernel void acrossChroma(texture2d<half, access::read> src [[texture(0)]],
                             texture2d<half, access::write> dst [[texture(1)]],
                             device const int *start [[buffer(0)]],
                             device const half2 *weights [[buffer(1)]],
                             uint2 gid [[thread_position_in_grid]])
    {
        int groups = int(dst.get_width()), outH = int(dst.get_height());
        if (int(gid.x) >= groups) return;
        half2 w[32];
        for (int m = 0; m < 2 * COUNT; m++) w[m] = weights[m * groups + int(gid.x)];
        int t0 = start[gid.x];
        for (int r = 0; r < PER; r++) {
            int y = int(gid.y) * PER + r;
            if (y >= outH) return;
            half2 a = half2(0.0h), b = half2(0.0h);
            for (int t = 0; t < COUNT; t++) {
                half4 v = src.read(uint2(t0 + t, y));
                half2 k0 = w[2 * t], k1 = w[2 * t + 1];
                a += k0.x * v.xy + k1.x * v.zw;
                b += k0.y * v.xy + k1.y * v.zw;
            }
            dst.write(saturate(half4(a, b)), uint2(gid.x, y));
        }
    }
    """
}
