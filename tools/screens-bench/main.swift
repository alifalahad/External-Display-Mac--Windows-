// =============================================================================
// main.swift — screens-bench: how many screens this Mac carries (SCREENS.md S1)
// =============================================================================
// Measures what one Mac can drive at once, with the app's own encoder
// (VideoEncoder.swift, EncoderConfig.swift, compiled in) and the app's way of
// making virtual displays (CGVirtualDisplay, as VirtualDisplayManager.swift):
//
//   displays             virtual displays: how many at once, two with the same
//                        identity, whether macOS keeps a display's place, where
//                        a window goes when its display goes (screens flicker)
//   encode [seconds]     1–4 hardware H.264 encoders at once: 1080p60, 1080p120,
//                        1440p60 (synthetic frames scrolling like a web page)
//   soak N WxH FPS MIN   N encoders for MIN minutes: does a warm Mac slow down?
//   capture N WxH SEC    N virtual displays, each with a scrolling page,
//                        captured (ScreenCaptureKit) and encoded as the app
//                        does. Needs Screen Recording: run it through
//                        tools/screens-bench.sh, which starts it as an app.
//                        Writes one CSV row a second (--csv): frames, encode
//                        times, CPU, memory, heat, power, lid, sleep and wake.
//   control              SCREENS.md S3: the pointer, the keyboard focus and
//                        typing follow control, with the app's own code, on
//                        two PCs' screens with a helper app's window on each
//                        (ControlBench.swift). Needs Accessibility: run it
//                        through tools/screens-bench.sh too.
//   peek                 SCREENS.md S5: whether Screen Recording and
//                        Accessibility are allowed, without asking (HubBench.swift)
//   windows              S5: the front window to a PC's screen (WindowMover).
//                        Needs Accessibility
//   sleep                S5: a PC's screen while this Mac's display sleeps.
//                        Needs Screen Recording; the Mac's screen goes dark 15 s
//
// Results go to stdout and, with --out=<file>, to that file. The bench never
// touches the app's settings, pairings or log (BenchLog.swift).
// =============================================================================

import Foundation
import AppKit
import CoreGraphics
import CoreMedia
import CoreVideo
import IOKit
import QuartzCore
import ScreenCaptureKit
import VideoToolbox

setvbuf(stdout, nil, _IOLBF, 0)

// ── Arguments and output ────────────────────────────────────────────────────

var positional: [String] = []
var outPath: String?
var csvPath: String?
for arg in CommandLine.arguments.dropFirst() {
    if arg.hasPrefix("--out=") { outPath = String(arg.dropFirst(6)) }
    else if arg.hasPrefix("--csv=") { csvPath = String(arg.dropFirst(6)) }
    else if arg.hasPrefix("-psn_") { continue }   // LaunchServices may add it
    else { positional.append(arg) }
}

/// Lines to a file (and to stdout when `echo`)
final class TextOut {
    private let handle: FileHandle?
    private let echo: Bool
    private let lock = NSLock()

    init(path: String?, echo: Bool) {
        self.echo = echo
        if let path {
            FileManager.default.createFile(atPath: path, contents: nil)
            handle = FileHandle(forWritingAtPath: path)
        } else {
            handle = nil
        }
    }

    func line(_ text: String = "") {
        lock.lock()
        defer { lock.unlock() }
        if echo { print(text) }
        handle?.write(Data((text + "\n").utf8))
    }
}

let report = TextOut(path: outPath, echo: true)
let csv = TextOut(path: csvPath, echo: false)

// ── Small helpers ───────────────────────────────────────────────────────────

func f(_ value: Double, _ digits: Int = 1) -> String { String(format: "%.\(digits)f", value) }
func hex(_ value: UInt32) -> String { String(format: "%X", value) }

func average(_ xs: [Double]) -> Double { xs.isEmpty ? 0 : xs.reduce(0, +) / Double(xs.count) }

func percentile(_ xs: [Double], _ p: Double) -> Double {
    guard !xs.isEmpty else { return 0 }
    let sorted = xs.sorted()
    let index = min(sorted.count - 1, max(0, Int((Double(sorted.count) * p).rounded(.up)) - 1))
    return sorted[index]
}

func shell(_ path: String, _ args: [String]) -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = args
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = Pipe()
    do { try process.run() } catch { return "" }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}

func sysctlString(_ name: String) -> String {
    var size = 0
    guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "?" }
    var buffer = [CChar](repeating: 0, count: size)
    guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return "?" }
    return String(cString: buffer)
}

func thermalName() -> String {
    switch ProcessInfo.processInfo.thermalState {
    case .nominal: return "nominal"
    case .fair: return "fair"
    case .serious: return "serious"
    case .critical: return "critical"
    @unknown default: return "unknown"
    }
}

func powerSource() -> String {
    shell("/usr/bin/pmset", ["-g", "batt"]).contains("'AC Power'") ? "mains" : "battery"
}

/// AppleClamshellState of IOPMrootDomain: the lid
func lidClosed() -> Bool? {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
    guard service != 0 else { return nil }
    defer { IOObjectRelease(service) }
    let value = IORegistryEntryCreateCFProperty(service, "AppleClamshellState" as CFString,
                                                kCFAllocatorDefault, 0)?.takeRetainedValue()
    return value as? Bool
}

func machineLine() -> String {
    let memory = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824
    let os = ProcessInfo.processInfo.operatingSystemVersion
    return "\(sysctlString("hw.model")), \(sysctlString("machdep.cpu.brand_string")), "
        + "\(f(memory, 0)) GB, macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion), "
        + "power: \(powerSource()), heat: \(thermalName())"
}

func stamp() -> String {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
    return formatter.string(from: Date())
}

/// System-wide power assertion counts (pmset -g assertions, first section)
func assertionCounts() -> [String: Int] {
    var counts: [String: Int] = [:]
    var inSummary = false
    for line in shell("/usr/bin/pmset", ["-g", "assertions"]).split(separator: "\n") {
        if line.hasPrefix("Assertion status system-wide") { inSummary = true; continue }
        if line.hasPrefix("Listed by owning process") { break }
        guard inSummary else { continue }
        let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
        if parts.count == 2, let n = Int(parts[1]) { counts[String(parts[0])] = n }
    }
    return counts
}

func assertionChanges(_ before: [String: Int], _ after: [String: Int]) -> String {
    let changed = after.keys.sorted().filter { before[$0] != after[$0] }
        .map { "\($0) \(before[$0] ?? 0) → \(after[$0] ?? 0)" }
    return changed.isEmpty ? "no change" : changed.joined(separator: ", ")
}

/// pmset lines that name this process
func ownAssertions() -> [String] {
    let me = "pid \(getpid())("
    return shell("/usr/bin/pmset", ["-g", "assertions"]).split(separator: "\n")
        .filter { $0.contains(me) }.map { $0.trimmingCharacters(in: .whitespaces) }
}

/// Runs AppKit's events, timers and the main queue for `seconds`
func pump(_ seconds: Double) {
    let until = Date().addingTimeInterval(seconds)
    repeat {
        if let event = NSApp.nextEvent(matching: .any, until: until, inMode: .default, dequeue: true) {
            NSApp.sendEvent(event)
        }
    } while Date() < until
}

/// Waits up to `timeout` s for `condition` while AppKit keeps running. macOS
/// changes displays in a transaction that waits for every app's main thread:
/// a main thread that sleeps while it waits stalls the change it waits for.
func waitFor(_ timeout: Double, _ condition: () -> Bool) -> Bool {
    let start = CACurrentMediaTime()
    while CACurrentMediaTime() - start < timeout {
        if condition() { return true }
        pump(0.005)
    }
    return condition()
}

func startAppKit() {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    NSApp.finishLaunching()
}

// ── Displays ────────────────────────────────────────────────────────────────

func activeDisplays() -> [CGDirectDisplayID] {
    var ids = [CGDirectDisplayID](repeating: 0, count: 32)
    var count: UInt32 = 0
    guard CGGetActiveDisplayList(32, &ids, &count) == .success else { return [] }
    return Array(ids.prefix(Int(count)))
}

func displayUUID(_ id: CGDirectDisplayID) -> String {
    guard let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return "?" }
    return CFUUIDCreateString(nil, uuid) as String
}

func describe(_ id: CGDirectDisplayID) -> String {
    let bounds = CGDisplayBounds(id)
    let mode = CGDisplayCopyDisplayMode(id)
    let pixels = mode.map { "\($0.pixelWidth)×\($0.pixelHeight) px @ \(f($0.refreshRate, 0)) Hz" } ?? "no mode"
    var text = "ID \(id) at (\(Int(bounds.origin.x)), \(Int(bounds.origin.y))), "
        + "\(Int(bounds.width))×\(Int(bounds.height)) pt, \(pixels), "
        + "vendor \(hex(CGDisplayVendorNumber(id))) product \(hex(CGDisplayModelNumber(id))) "
        + "serial \(hex(CGDisplaySerialNumber(id)))"
    if CGDisplayIsBuiltin(id) != 0 { text += ", built-in" }
    if CGDisplayIsMain(id) != 0 { text += ", main" }
    return text + ", UUID \(displayUUID(id))"
}

/// Which display a rectangle (global display coordinates) is mostly on
func displayName(holding rect: CGRect?) -> String {
    guard let rect else { return "nowhere (no such window)" }
    let center = CGPoint(x: rect.midX, y: rect.midY)
    guard let id = activeDisplays().first(where: { CGDisplayBounds($0).contains(center) }) else {
        return "no display"
    }
    return CGDisplayIsBuiltin(id) != 0 ? "the built-in display (ID \(id))" : "display ID \(id)"
}

func screen(for id: CGDirectDisplayID) -> NSScreen? {
    NSScreen.screens.first {
        ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
    }
}

/// The window's frame as the window server has it (global display coordinates)
func serverBounds(of window: NSWindow) -> CGRect? {
    guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(window.windowNumber))
            as? [[String: Any]],
          let dict = list.first?[kCGWindowBounds as String] as? NSDictionary,
          let rect = CGRect(dictionaryRepresentation: dict) else { return nil }
    return rect
}

/// A CGVirtualDisplay made through the Objective-C runtime (as the app's
/// VirtualDisplayManager does), with the identity and size given, balanced
/// references, in an autorelease pool. Section 5 tests the app's class itself.
final class VirtualScreen {
    let name: String
    let width: Int, height: Int
    let vendor: UInt32, product: UInt32, serial: UInt32
    private(set) var id: CGDirectDisplayID = 0
    private(set) var appearMs = 0.0
    private var object: AnyObject?
    private static let queue = DispatchQueue(label: "screens-bench.virtual-displays")

    init(name: String, width: Int, height: Int, vendor: UInt32 = 0xED5F, product: UInt32, serial: UInt32) {
        self.name = name
        self.width = width
        self.height = height
        self.vendor = vendor
        self.product = product
        self.serial = serial
    }

    /// True once the display is active (within 3 s)
    func create(hz: Double = 60) -> Bool {
        guard let descriptorClass = NSClassFromString("CGVirtualDisplayDescriptor"),
              let modeClass = NSClassFromString("CGVirtualDisplayMode"),
              let settingsClass = NSClassFromString("CGVirtualDisplaySettings"),
              let displayClass = NSClassFromString("CGVirtualDisplay") else { return false }
        let before = Set(activeDisplays())
        let start = CACurrentMediaTime()
        // The private classes hand out autoreleased references to the display.
        // Without a pool that drains, it is never freed, so never removed.
        let made: Bool = autoreleasepool {
            guard let descriptor = Self.make(descriptorClass) else { return false }
            descriptor.setValue(width as NSNumber, forKey: "maxPixelsWide")
            descriptor.setValue(height as NSNumber, forKey: "maxPixelsHigh")
            descriptor.setValue(name as NSString, forKey: "name")
            descriptor.setValue(product as NSNumber, forKey: "productID")
            descriptor.setValue(vendor as NSNumber, forKey: "vendorID")
            descriptor.setValue(serial as NSNumber, forKey: "serialNum")
            let aspect = Double(width) / Double(height)
            let heightMM = 24.0 * 25.4 / (1 + aspect * aspect).squareRoot()   // a 24-inch screen, as the app
            descriptor.setValue(NSValue(size: NSSize(width: heightMM * aspect, height: heightMM)),
                                forKey: "sizeInMillimeters")
            descriptor.setValue(Self.queue, forKey: "queue")

            guard let display = Self.make(displayClass, initWith: descriptor) else { return false }
            if let settings = Self.make(settingsClass) {
                let rates = hz > 60 ? [hz, 60.0] : [60.0, 120.0]   // as the app: the wanted rate first
                let modes = rates.compactMap { Self.mode(modeClass, width, height, $0) }
                settings.setValue(modes, forKey: "modes")
                _ = display.perform(NSSelectorFromString("applySettings:"), with: settings)
            }
            object = display

            let idSelector = NSSelectorFromString("displayID")
            if display.responds(to: idSelector) {
                typealias Getter = @convention(c) (AnyObject, Selector) -> UInt32
                id = unsafeBitCast(display.method(for: idSelector), to: Getter.self)(display, idSelector)
            }
            return true
        }
        guard made else { return false }
        let on = waitFor(3) {
            let now = activeDisplays()
            if id == 0, let new = Set(now).subtracting(before).first { id = new }
            return id != 0 && now.contains(id)
        }
        appearMs = (CACurrentMediaTime() - start) * 1000
        return on
    }

    /// Lets go of it; ms until macOS removed it, nil if it is still there after `timeout`
    func destroy(timeout: Double = 3) -> Double? {
        guard object != nil else { return nil }
        let start = CACurrentMediaTime()
        object = nil
        let gone = waitFor(timeout) { !activeDisplays().contains(id) }
        return gone ? (CACurrentMediaTime() - start) * 1000 : nil
    }

    private static func make(_ cls: AnyClass, initWith argument: AnyObject? = nil) -> AnyObject? {
        guard let allocated = (cls as AnyObject).perform(NSSelectorFromString("alloc"))?.takeUnretainedValue()
        else { return nil }
        let result = argument.map { allocated.perform(NSSelectorFromString("initWithDescriptor:"), with: $0) }
            ?? allocated.perform(NSSelectorFromString("init"))
        guard let result else { return nil }
        return result.takeRetainedValue()
    }

    private static func mode(_ cls: AnyClass, _ w: Int, _ h: Int, _ hz: Double) -> AnyObject? {
        let selector = NSSelectorFromString("initWithWidth:height:refreshRate:")
        guard cls.instancesRespond(to: selector),
              let allocated = (cls as AnyObject).perform(NSSelectorFromString("alloc"))?.takeUnretainedValue()
        else { return nil }
        typealias Init = @convention(c) (AnyObject, Selector, UInt32, UInt32, Double) -> UnsafeMutableRawPointer?
        let initialize = unsafeBitCast(allocated.method(for: selector), to: Init.self)
        guard let raw = initialize(allocated, selector, UInt32(w), UInt32(h), hz) else { return nil }
        let mode = Unmanaged<AnyObject>.fromOpaque(raw)
        return mode.takeRetainedValue()
    }
}

// ── Synthetic content: a page scrolling like a web page ────────────────────

func mix(_ a: Int, _ b: Int) -> UInt32 {
    var h = UInt32(truncatingIfNeeded: (a &* 73_856_093) ^ (b &* 19_349_663))
    h ^= h >> 13
    h = h &* 0x5BD1_E995
    h ^= h >> 15
    return h
}

/// Lines of "text" (dense dark strokes on white, like small type) and now and
/// then a coloured picture, in full-range NV12 planes
struct Page {
    let width: Int, height: Int
    var luma: [UInt8]      // width × height
    var chroma: [UInt8]    // width × height/2, Cb Cr pairs

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        luma = [UInt8](repeating: 250, count: width * height)
        chroma = [UInt8](repeating: 128, count: width * (height / 2))
        let margin = (width / 16) & ~1
        var y = 40, line = 0
        while y + 24 < height {
            if line % 14 == 13 {   // a picture
                let ph = min(240, height - y - 2) & ~1, pw = min(480, width - 2 * margin)
                for yy in 0..<ph {
                    for xx in 0..<pw {
                        let v = (xx * 255 / pw + yy) & 0xFF
                        luma[(y + yy) * width + margin + xx] = UInt8(clamping: 40 + v * 3 / 4 + Int(mix(xx, y + yy) & 31))
                    }
                }
                for yy in stride(from: 0, to: ph, by: 2) {
                    for xx in stride(from: 0, to: pw, by: 2) {
                        let c = ((y + yy) / 2) * width + margin + xx
                        chroma[c] = UInt8(clamping: 90 + xx * 80 / pw)
                        chroma[c + 1] = UInt8(clamping: 170 - yy * 60 / max(ph, 1))
                    }
                }
                y += ph + 16
                line += 1
                continue
            }
            var x = margin, word = 0
            while true {
                let ww = 24 + Int(mix(word, line) % 72)
                if x + ww > width - margin { break }
                for yy in 5..<19 {
                    let row = (y + yy) * width
                    for xx in 0..<ww where mix((x + xx) >> 1, y + yy) % 100 < 38 { luma[row + x + xx] = 35 }
                }
                x += ww + 11
                word += 1
            }
            y += 24
            line += 1
        }
    }
}

/// `count` IOSurface-backed NV12 frames of the page, each scrolled 8 pixels
/// further (480 pixels a second at 60 FPS), tagged BT.709 as captured frames
final class FramePool {
    let width: Int, height: Int
    private var buffers: [CVPixelBuffer] = []
    static let scroll = 8

    init(width: Int, height: Int, count: Int = 60) {
        self.width = width
        self.height = height
        let page = Page(width: width, height: height + count * Self.scroll + 2)
        let attributes: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]]
        for k in 0..<count {
            var out: CVPixelBuffer?
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                                attributes as CFDictionary, &out)
            guard let buffer = out else { continue }
            CVPixelBufferLockBaseAddress(buffer, [])
            let offset = k * Self.scroll
            let lumaPlane = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!
            let lumaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
            let chromaPlane = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)!
            let chromaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
            page.luma.withUnsafeBytes { source in
                for y in 0..<height {
                    memcpy(lumaPlane + y * lumaRow, source.baseAddress! + (offset + y) * width, width)
                }
            }
            page.chroma.withUnsafeBytes { source in
                for y in 0..<height / 2 {
                    memcpy(chromaPlane + y * chromaRow, source.baseAddress! + (offset / 2 + y) * width, width)
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
            buffers.append(buffer)
        }
    }

    func buffer(_ n: Int) -> CVPixelBuffer { buffers[n % buffers.count] }
}

// ── Encoders ────────────────────────────────────────────────────────────────

func makeEncoder(width: Int, height: Int, fps: Int, bitrate: Int) throws -> (VideoEncoder, String) {
    var config = EncoderConfig()   // the app's settings: Constrained High, low-latency rate control, …
    config.width = Int32(width)
    config.height = Int32(height)
    config.fps = Double(fps)
    config.bitrateBps = bitrate
    let encoder = try VideoEncoder(config: config)
    let kind = encoder.isLowLatencyRateControl ? "hardware, low-latency"
        : encoder.isHardwareAccelerated ? "hardware, NOT low-latency" : "SOFTWARE"
    return (encoder, kind)
}

/// What one encoder did while measured
struct Measured {
    var kind = ""
    var seconds = 0.0
    var submitted = 0, outputs = 0, bytes = 0
    var latencies: [Double] = []
    var calls: [Double] = []
    var fps: Double { seconds > 0 ? Double(outputs) / seconds : 0 }
    var mbps: Double { seconds > 0 ? Double(bytes) * 8 / seconds / 1_000_000 : 0 }
    func overShare(_ ms: Double) -> Double {
        latencies.isEmpty ? 0 : Double(latencies.filter { $0 > ms }.count) / Double(latencies.count)
    }
}

/// One encoder fed by its own timer, as one screen's capture would feed it
final class EncodeSession {
    let fps: Int
    let kind: String
    private let encoder: VideoEncoder
    private let pool: FramePool
    private let queue: DispatchQueue
    private var timer: DispatchSourceTimer?
    private var frame: Int
    private let lock = NSLock()
    private var measuring = false
    private var since: UInt64 = 0
    private var current = Measured()

    init(index: Int, pool: FramePool, fps: Int, bitrate: Int) throws {
        self.fps = fps
        self.pool = pool
        frame = index * 15   // the sessions do not encode the same picture at the same moment
        (encoder, kind) = try makeEncoder(width: pool.width, height: pool.height, fps: fps, bitrate: bitrate)
        queue = DispatchQueue(label: "screens-bench.encode.\(index)", qos: .userInteractive)
        encoder.onEncodedFrame = { [weak self] sample, _, timing in self?.output(sample, timing) }
    }

    func start() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .nanoseconds(1_000_000_000 / fps), leeway: .microseconds(500))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    private func tick() {
        let buffer = pool.buffer(frame)
        frame += 1
        let started = HostClock.nowUs()
        encoder.encode(pixelBuffer: buffer, presentationTime: CMClockGetTime(CMClockGetHostTimeClock()),
                       duration: CMTime(value: 1, timescale: CMTimeScale(fps)),
                       captureUs: started, captureIsReal: true)
        let callMs = Double(HostClock.nowUs() - started) / 1000
        lock.lock()
        if measuring {
            current.submitted += 1
            current.calls.append(callMs)
        }
        lock.unlock()
    }

    private func output(_ sample: CMSampleBuffer, _ timing: FrameTiming) {
        let size = CMSampleBufferGetDataBuffer(sample).map { CMBlockBufferGetDataLength($0) } ?? 0
        lock.lock()
        if measuring && timing.encodeStartUs >= since {
            current.outputs += 1
            current.bytes += size
            current.latencies.append(timing.encodeLatencyMs)
        }
        lock.unlock()
    }

    func begin() {
        lock.lock()
        current = Measured()
        current.kind = kind
        since = HostClock.nowUs()
        measuring = true
        lock.unlock()
    }

    func end(seconds: Double) -> Measured {
        lock.lock()
        defer { lock.unlock() }
        measuring = false
        current.seconds = seconds
        return current
    }

    func stop() {
        timer?.cancel()
        timer = nil
        queue.sync {}
        encoder.stop()
    }
}

struct Row {
    let screens: Int, width: Int, height: Int, fps: Int
    var name: String { "\(height)p\(fps)" }
    var bitrate: Int { fps > 60 ? 40_000_000 : 25_000_000 }   // the High and Balanced ceilings
}

/// Runs `row` for `seconds` after a warm-up; nil sessions were refused
func measure(_ row: Row, pool: FramePool, seconds: Double) -> (results: [Measured], refused: [String], usage: ProcessUsage) {
    var sessions: [EncodeSession] = []
    var refused: [String] = []
    for i in 0..<row.screens {
        do { sessions.append(try EncodeSession(index: i, pool: pool, fps: row.fps, bitrate: row.bitrate)) }
        catch { refused.append("encoder \(i + 1): \(error.localizedDescription)") }
    }
    sessions.forEach { $0.start() }
    Thread.sleep(forTimeInterval: 1.5)   // first frames and keyframes
    let metrics = ProcessMetrics()
    _ = metrics.sample()
    sessions.forEach { $0.begin() }
    Thread.sleep(forTimeInterval: seconds)
    let usage = metrics.sample()
    let results = sessions.map { $0.end(seconds: seconds) }
    sessions.forEach { $0.stop() }
    return (results, refused, usage)
}

func rowLine(_ row: Row, _ results: [Measured], _ usage: ProcessUsage) -> String {
    let frameMs = 1000 / Double(row.fps)
    let worstFps = results.map(\.fps).min() ?? 0
    let avg = results.map { average($0.latencies) }.max() ?? 0
    let p95 = results.map { percentile($0.latencies, 0.95) }.max() ?? 0
    let over = results.map { $0.overShare(frameMs) }.max() ?? 0
    let call = results.map { average($0.calls) }.max() ?? 0
    let kinds = Set(results.map(\.kind)).sorted().joined(separator: " + ")
    let keepsUp = worstFps >= 0.97 * Double(row.fps) && results.count == row.screens
    return "| \(row.screens) | \(row.width)×\(row.height) | \(row.fps) | \(f(worstFps)) | \(f(avg)) | \(f(p95)) | "
        + "\(f(over * 100, 0)) % | \(f(call, 2)) | \(f(usage.cpuPercent)) % | \(f(usage.memoryMB, 0)) | "
        + "\(keepsUp ? "yes" : "**no**") | \(kinds) |"
}

// ── Modes ───────────────────────────────────────────────────────────────────

func runDisplays() {
    startAppKit()
    report.line("screens-bench displays — \(stamp()) — \(machineLine())")
    report.line("Test displays use vendor ED5F (the app's) with test product numbers EDB0–EDB5, so")
    report.line("the app's own display (product ED00 + width, serial 0) keeps its settings.")
    report.line("")
    report.line("Displays before:")
    for id in activeDisplays() { report.line("  " + describe(id)) }
    let assertionsBefore = assertionCounts()

    // 1. How many at once
    report.line("")
    report.line("1. Four virtual displays at once (1920×1080 @ 60 Hz, a serial number each)")
    var screens: [VirtualScreen] = []
    for i in 1...4 {
        let screen = VirtualScreen(name: "Screens Bench \(i)", width: 1920, height: 1080,
                                   product: 0xEDB0, serial: 0x5C00_0000 + UInt32(i))
        if screen.create() {
            screens.append(screen)
            pump(0.3)
            report.line("  #\(i) on after \(f(screen.appearMs, 0)) ms: " + describe(screen.id))
        } else {
            report.line("  #\(i): NOT CREATED (after \(f(screen.appearMs, 0)) ms)")
        }
        pump(0.5)
    }
    report.line("  Active displays now: \(activeDisplays().count) (the built-in one and \(screens.count) virtual)")
    report.line("  AppKit screens (NSScreen): \(NSScreen.screens.count)")
    report.line("  Power assertions, before → with them: " + assertionChanges(assertionsBefore, assertionCounts()))
    let own = ownAssertions()
    report.line(own.isEmpty ? "  This process holds no power assertion." : "  This process holds: " + own.joined(separator: " ¦ "))
    for (i, screen) in screens.enumerated() {
        let ms = screen.destroy()
        report.line("  #\(i + 1) " + (ms.map { "removed after \(f($0, 0)) ms" } ?? "STILL THERE after 3 s"))
        pump(0.3)
    }

    // 2. Two with the same identity
    report.line("")
    report.line("2. Two displays with the same vendor, product and serial number (as two copies of today's")
    report.line("   app at the same width make)")
    let same1 = VirtualScreen(name: "Screens Bench same", width: 1920, height: 1080, product: 0xEDB2, serial: 0)
    let same2 = VirtualScreen(name: "Screens Bench same", width: 1920, height: 1080, product: 0xEDB2, serial: 0)
    let ok1 = same1.create()
    pump(0.5)
    let ok2 = same2.create()
    pump(0.5)
    report.line("  first: " + (ok1 ? describe(same1.id) : "NOT CREATED"))
    report.line("  second: " + (ok2 ? describe(same2.id) : "NOT CREATED"))
    if ok1 && ok2 {
        report.line("  " + (same1.id == same2.id ? "the SAME display ID" : "two display IDs")
                    + (displayUUID(same1.id) == displayUUID(same2.id) ? ", the SAME UUID" : ", two UUIDs"))
    }
    _ = same1.destroy()
    _ = same2.destroy()
    pump(0.5)

    // 3. Does macOS keep a display's place?
    report.line("")
    report.line("3. Does macOS keep a display's place? (moved to the left of the built-in display with the")
    report.line("   public CGConfigureDisplayOrigin, kept permanently as System Settings → Displays does)")
    let placeA = VirtualScreen(name: "Screens Bench place", width: 1920, height: 1080, product: 0xEDB3, serial: 0x5C00_00A1)
    if placeA.create() {
        pump(0.7)
        let first = CGDisplayBounds(placeA.id).origin
        var config: CGDisplayConfigRef?
        var status = CGBeginDisplayConfiguration(&config)
        if status == .success, let config {
            CGConfigureDisplayOrigin(config, placeA.id, -1920, 0)
            status = CGCompleteDisplayConfiguration(config, .permanently)
        }
        pump(1.0)
        let moved = CGDisplayBounds(placeA.id).origin
        report.line("  new: at (\(Int(first.x)), \(Int(first.y))); moved: at (\(Int(moved.x)), \(Int(moved.y)))"
                    + (status == .success ? "" : " (configuration error \(status.rawValue))"))
        _ = placeA.destroy()
        pump(1.0)
        let placeB = VirtualScreen(name: "Screens Bench place", width: 1920, height: 1080, product: 0xEDB3, serial: 0x5C00_00A1)
        if placeB.create() {
            pump(1.0)
            let again = CGDisplayBounds(placeB.id).origin
            report.line("  removed, then created again with the same serial number: at (\(Int(again.x)), \(Int(again.y))) → "
                        + (again == moved ? "its place WAS KEPT" : "its place was NOT kept"))
            _ = placeB.destroy()
            pump(1.0)
        }
        let placeC = VirtualScreen(name: "Screens Bench place", width: 1920, height: 1080, product: 0xEDB3, serial: 0x5C00_00A2)
        if placeC.create() {
            pump(1.0)
            let other = CGDisplayBounds(placeC.id).origin
            report.line("  another serial number, same product: at (\(Int(other.x)), \(Int(other.y)))")
            _ = placeC.destroy()
            pump(1.0)
        }
    } else {
        report.line("  NOT CREATED")
    }

    // 4. A window on a display that goes away
    report.line("")
    report.line("4. A window on a virtual display: the display goes away, then comes back")
    let windowsA = VirtualScreen(name: "Screens Bench windows", width: 1920, height: 1080, product: 0xEDB4, serial: 0x5C00_00B1)
    if windowsA.create() {
        pump(1.5)
        if let screen = screen(for: windowsA.id) {
            let window = NSWindow(contentRect: NSRect(x: screen.frame.width / 2 - 300, y: screen.frame.height / 2 - 200,
                                                      width: 600, height: 400),
                                  styleMask: [.titled], backing: .buffered, defer: false, screen: screen)
            window.isReleasedWhenClosed = false
            window.setFrameOrigin(NSPoint(x: screen.frame.midX - 300, y: screen.frame.midY - 200))
            window.title = "screens-bench test window"
            window.orderFrontRegardless()
            pump(0.7)
            report.line("  window opened on " + displayName(holding: serverBounds(of: window))
                        + " (the virtual display is ID \(windowsA.id))")
            let ms = windowsA.destroy()
            report.line("  display " + (ms.map { "removed after \(f($0, 0)) ms" } ?? "STILL THERE after 3 s"))
            pump(2.0)
            let after = serverBounds(of: window)
            report.line("  2 s later the window is on " + displayName(holding: after)
                        + (after.map { " at (\(Int($0.origin.x)), \(Int($0.origin.y)))" } ?? ""))
            let windowsB = VirtualScreen(name: "Screens Bench windows", width: 1920, height: 1080, product: 0xEDB4, serial: 0x5C00_00B1)
            if windowsB.create() {
                pump(3.0)
                let back = serverBounds(of: window)
                let onIt = back.map { CGDisplayBounds(windowsB.id).contains(CGPoint(x: $0.midX, y: $0.midY)) } ?? false
                report.line("  display back (same serial number, ID \(windowsB.id)): 3 s later the window is on "
                            + displayName(holding: back) + (onIt ? " → macOS MOVED IT BACK" : " → it stays there"))
                window.orderOut(nil)
                _ = windowsB.destroy()
                pump(0.5)
            }
        } else {
            report.line("  AppKit does not list the new display (no NSScreen)")
            _ = windowsA.destroy()
        }
    } else {
        report.line("  NOT CREATED")
    }

    // 5. The app's own VirtualDisplayManager (SCREENS.md S2): two PCs' screens,
    //    one removed while the other stays, a second screen with the same identity
    report.line("")
    report.line("5. The app's VirtualDisplayManager (since S2): two PCs' screens, one removed while the")
    report.line("   other stays, and a screen with an identity already in use")
    let pcA = VirtualDisplayManager(), pcB = VirtualDisplayManager(), twin = VirtualDisplayManager()
    func identity(_ device: String, _ name: String) -> VirtualDisplayManager.Identity {
        VirtualDisplayManager.Identity(name: name, product: 0xEDB6, serial: ScreenPlan.serial(deviceId: device))
    }
    let madeA = pcA.createDisplay(width: 1920, height: 1080, refreshHz: 60, identity: identity("bench-pc-a", "Screens Bench PC A"))
    let madeB = pcB.createDisplay(width: 1440, height: 900, refreshHz: 60, identity: identity("bench-pc-b", "Screens Bench PC B"))
    var listedA: Bool?, listedB: Bool?
    pcA.whenActive { listedA = $0 }
    pcB.whenActive { listedB = $0 }
    _ = waitFor(6) { listedA != nil && listedB != nil }
    report.line("  PC A: " + (madeA ? "made, " + (listedA == true ? describe(pcA.virtualDisplayID) : "NOT LISTED") : "NOT MADE"))
    report.line("  PC B: " + (madeB ? "made, " + (listedB == true ? describe(pcB.virtualDisplayID) : "NOT LISTED") : "NOT MADE"))
    report.line("  refresh rates in effect: \(f(pcA.refreshHz, 0)) Hz and \(f(pcB.refreshHz, 0)) Hz (60 asked for)")
    let twinMade = twin.createDisplay(width: 1920, height: 1080, refreshHz: 60, identity: identity("bench-pc-a", "Screens Bench twin"))
    report.line("  a second screen with PC A's identity: " + (twinMade ? "MADE (should be refused)" : "refused: \(twin.errorMessage ?? "")"))
    let idA = pcA.virtualDisplayID, idB = pcB.virtualDisplayID
    let removeStart = CACurrentMediaTime()
    pcA.destroyDisplay()
    let goneA = waitFor(3) { !activeDisplays().contains(idA) }
    report.line("  PC A's screen removed: " + (goneA ? "gone after \(f((CACurrentMediaTime() - removeStart) * 1000, 0)) ms" : "STILL THERE after 3 s")
                + "; PC B's " + (activeDisplays().contains(idB) ? "stays" : "WENT TOO"))
    pcB.destroyDisplay()
    let goneB = waitFor(3) { !activeDisplays().contains(idB) }
    report.line("  PC B's screen removed: " + (goneB ? "gone" : "STILL THERE after 3 s"))

    let warnings = BenchLog.take()
    if !warnings.isEmpty { report.line(""); warnings.forEach { report.line("  " + $0) } }
    report.line("")
    report.line("Displays after: \(activeDisplays().count)")
}

func runEncode(seconds: Double) {
    report.line("screens-bench encode — \(stamp()) — \(machineLine())")
    report.line("The app's encoder settings; synthetic NV12 frames scrolling like a web page (8 px a frame);")
    report.line("each row: 1.5 s warm-up, then \(f(seconds, 0)) s measured. 'Encode' = frame in → frame out.")
    report.line("Worst = the slowest encoder of the row. 'Over a frame' = frames that took longer than one frame time.")
    report.line("")
    report.line("| Screens | Size | FPS | Worst FPS out | Encode avg ms (worst) | Encode p95 ms (worst) | Over a frame | Call ms | CPU (all cores) | Memory MB | Keeps up | Encoders |")
    report.line("|---|---|---|---|---|---|---|---|---|---|---|---|")
    let rows = [Row(screens: 1, width: 1920, height: 1080, fps: 60), Row(screens: 2, width: 1920, height: 1080, fps: 60),
                Row(screens: 3, width: 1920, height: 1080, fps: 60), Row(screens: 4, width: 1920, height: 1080, fps: 60),
                Row(screens: 1, width: 1920, height: 1080, fps: 120), Row(screens: 2, width: 1920, height: 1080, fps: 120),
                Row(screens: 1, width: 2560, height: 1440, fps: 60), Row(screens: 2, width: 2560, height: 1440, fps: 60),
                Row(screens: 3, width: 2560, height: 1440, fps: 60), Row(screens: 4, width: 2560, height: 1440, fps: 60)]
    var pool: FramePool?
    var details: [String] = []
    for row in rows {
        if pool?.width != row.width || pool?.height != row.height {
            pool = nil   // the old frames go first: 8 GB is little
            pool = FramePool(width: row.width, height: row.height)
        }
        let (results, refused, usage) = measure(row, pool: pool!, seconds: seconds)
        report.line(rowLine(row, results, usage))
        details.append("\(row.screens) × \(row.name): " + results.enumerated().map { i, r in
            "#\(i + 1) \(f(r.fps)) FPS, \(f(average(r.latencies))) / \(f(percentile(r.latencies, 0.95))) / "
                + "\(f(r.latencies.max() ?? 0)) ms, \(f(r.mbps)) Mbps"
        }.joined(separator: "; ") + (refused.isEmpty ? "" : " — REFUSED: " + refused.joined(separator: "; ")))
        let warnings = BenchLog.take()
        if !warnings.isEmpty { details.append("  app log: " + warnings.joined(separator: " ¦ ")) }
        Thread.sleep(forTimeInterval: 1.0)
    }
    report.line("")
    report.line("Each encoder (FPS out, encode avg / p95 / max, bitrate):")
    details.forEach { report.line("  " + $0) }
    report.line("")
    report.line("Heat at the end: \(thermalName()); power: \(powerSource())")
}

func runSoak(screens: Int, width: Int, height: Int, fps: Int, minutes: Double) {
    report.line("screens-bench soak — \(stamp()) — \(machineLine())")
    report.line("\(screens) encoders × \(width)×\(height) @ \(fps) FPS for \(f(minutes, 0)) min; a line every 30 s")
    report.line("")
    report.line("| Time | Worst FPS out | Encode avg ms (worst) | Encode p95 ms (worst) | Over a frame | CPU (all cores) | Memory MB | Heat | Power |")
    report.line("|---|---|---|---|---|---|---|---|---|")
    let pool = FramePool(width: width, height: height)
    let row = Row(screens: screens, width: width, height: height, fps: fps)
    var sessions: [EncodeSession] = []
    for i in 0..<screens {
        do { sessions.append(try EncodeSession(index: i, pool: pool, fps: fps, bitrate: row.bitrate)) }
        catch { report.line("encoder \(i + 1) REFUSED: \(error.localizedDescription)") }
    }
    sessions.forEach { $0.start() }
    Thread.sleep(forTimeInterval: 1.5)
    let metrics = ProcessMetrics()
    _ = metrics.sample()
    let start = Date()
    let frameMs = 1000 / Double(fps)
    while Date().timeIntervalSince(start) < minutes * 60 {
        sessions.forEach { $0.begin() }
        Thread.sleep(forTimeInterval: 30)
        let usage = metrics.sample()
        let results = sessions.map { $0.end(seconds: 30) }
        let elapsed = Int(Date().timeIntervalSince(start))
        report.line("| \(elapsed / 60):\(String(format: "%02d", elapsed % 60)) | \(f(results.map(\.fps).min() ?? 0)) | "
                    + "\(f(results.map { average($0.latencies) }.max() ?? 0)) | "
                    + "\(f(results.map { percentile($0.latencies, 0.95) }.max() ?? 0)) | "
                    + "\(f((results.map { $0.overShare(frameMs) }.max() ?? 0) * 100, 0)) % | \(f(usage.cpuPercent)) % | "
                    + "\(f(usage.memoryMB, 0)) | \(thermalName()) | \(powerSource()) |")
    }
    sessions.forEach { $0.stop() }
    let warnings = BenchLog.take()
    if !warnings.isEmpty { report.line(""); warnings.forEach { report.line("app log: " + $0) } }
}

// ── capture ─────────────────────────────────────────────────────────────────

/// One virtual display captured and encoded the way the app does it
final class CaptureScreen: NSObject, SCStreamOutput {
    let index: Int
    let fps: Int
    let kind: String
    let queue: DispatchQueue
    var stream: SCStream?
    private let encoder: VideoEncoder
    private let lock = NSLock()
    private var captured = 0, idle = 0, encoded = 0
    private var latencies: [Double] = []

    init(index: Int, width: Int, height: Int, fps: Int) throws {
        self.index = index
        self.fps = fps
        (encoder, kind) = try makeEncoder(width: width, height: height, fps: fps, bitrate: 25_000_000)
        queue = DispatchQueue(label: "screens-bench.capture.\(index)", qos: .userInteractive)
        super.init()
        encoder.onEncodedFrame = { [weak self] _, _, timing in self?.didEncode(timing) }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw) else { return }
        guard status == .complete, let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            lock.lock(); idle += 1; lock.unlock()
            return
        }
        lock.lock(); captured += 1; lock.unlock()
        encoder.encode(pixelBuffer: buffer, presentationTime: CMSampleBufferGetPresentationTimeStamp(sampleBuffer),
                       duration: CMTime(value: 1, timescale: CMTimeScale(fps)),
                       captureUs: HostClock.nowUs(), captureIsReal: true)
    }

    private func didEncode(_ timing: FrameTiming) {
        lock.lock()
        encoded += 1
        latencies.append(timing.encodeLatencyMs)
        lock.unlock()
    }

    /// Counts since the last call
    func second() -> (captured: Int, idle: Int, encoded: Int, latencies: [Double]) {
        lock.lock()
        defer { captured = 0; idle = 0; encoded = 0; latencies = []; lock.unlock() }
        return (captured, idle, encoded, latencies)
    }

    func stop() {
        let done = DispatchSemaphore(value: 0)
        stream?.stopCapture { _ in done.signal() }
        _ = done.wait(timeout: .now() + 2)
        queue.sync {}
        encoder.stop()
    }
}

/// As ScreenCaptureEngine.streamConfiguration (mac-sender/ExternalDisplay/Capture)
func streamConfiguration(width: Int, height: Int, fps: Int) -> SCStreamConfiguration {
    let config = SCStreamConfiguration()
    config.width = width
    config.height = height
    config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
    config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
    config.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
    config.colorSpaceName = CGColorSpace.sRGB
    config.showsCursor = false   // the PC draws the pointer
    config.queueDepth = 3
    return config
}

func grayImage(_ page: Page) -> CGImage? {
    guard let provider = CGDataProvider(data: Data(page.luma) as CFData) else { return nil }
    return CGImage(width: page.width, height: page.height, bitsPerComponent: 8, bitsPerPixel: 8,
                   bytesPerRow: page.width, space: CGColorSpaceCreateDeviceGray(),
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
}

/// A borderless window filling `screen`, the page scrolling at 480 points a
/// second (a Core Animation animation: every refresh changes the picture)
func scrollingWindow(on screen: NSScreen, image: CGImage) -> NSWindow {
    let frame = screen.frame
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: frame.size), styleMask: [.borderless],
                          backing: .buffered, defer: false, screen: screen)
    window.isReleasedWhenClosed = false
    window.setFrame(frame, display: false)
    let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
    view.wantsLayer = true
    let scale = screen.backingScaleFactor
    let pageHeight = CGFloat(image.height) / scale
    let layer = CALayer()
    layer.contents = image
    layer.contentsScale = scale
    layer.anchorPoint = .zero
    layer.bounds = CGRect(x: 0, y: 0, width: CGFloat(image.width) / scale, height: pageHeight)
    layer.position = CGPoint(x: 0, y: frame.height - pageHeight)
    view.layer?.addSublayer(layer)
    window.contentView = view
    window.orderFrontRegardless()
    let animation = CABasicAnimation(keyPath: "position.y")
    animation.fromValue = frame.height - pageHeight
    animation.toValue = 0
    animation.duration = Double(pageHeight - frame.height) / 480
    animation.repeatCount = .infinity
    layer.add(animation, forKey: "scroll")
    return window
}

func runCapture(screens count: Int, width: Int, height: Int, seconds: Double) {
    startAppKit()
    report.line("screens-bench capture — \(stamp()) — \(machineLine())")
    report.line("\(count) virtual displays of \(width)×\(height) @ 60 Hz, each with a scrolling page, captured and")
    report.line("encoded as the app does, for \(f(seconds, 0)) s. Idle sleep stays allowed, as in the app.")
    guard CGPreflightScreenCaptureAccess() else {
        _ = CGRequestScreenCaptureAccess()
        report.line("")
        report.line("NO SCREEN RECORDING PERMISSION. Allow “Screens Bench” in System Settings → Privacy & Security →")
        report.line("Screen & System Audio Recording, then run the same command again.")
        exit(2)
    }
    let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                         reason: "screens-bench capture, like the app streaming")
    let assertionsBefore = assertionCounts()

    var displays: [VirtualScreen] = []
    for i in 1...count {
        let display = VirtualScreen(name: "Screens Bench \(i)", width: width, height: height,
                                    product: 0xEDC0, serial: 0x5C00_0100 + UInt32(i))
        if display.create() { displays.append(display) } else { report.line("display \(i): NOT CREATED") }
        pump(0.3)
    }
    pump(1.0)
    guard let image = grayImage(Page(width: width, height: height * 3)) else { report.line("no page image"); exit(1) }
    var windows: [NSWindow] = []
    for display in displays {
        if let screen = screen(for: display.id) { windows.append(scrollingWindow(on: screen, image: image)) }
        else { report.line("display \(display.id): AppKit does not list it") }
    }
    pump(0.5)

    var content: SCShareableContent?
    var contentError: Error?
    var listed = false
    SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { c, e in
        DispatchQueue.main.async { content = c; contentError = e; listed = true }
    }
    while !listed { pump(0.05) }
    guard let content else {
        report.line("ScreenCaptureKit lists nothing: \(contentError?.localizedDescription ?? "?")")
        exit(1)
    }

    var captures: [CaptureScreen] = []
    for (i, display) in displays.enumerated() {
        guard let scDisplay = content.displays.first(where: { $0.displayID == display.id }) else {
            report.line("screen \(i + 1): ScreenCaptureKit does not list display \(display.id)")
            continue
        }
        do {
            let capture = try CaptureScreen(index: i + 1, width: width, height: height, fps: 60)
            let stream = SCStream(filter: SCContentFilter(display: scDisplay, excludingWindows: []),
                                  configuration: streamConfiguration(width: width, height: height, fps: 60),
                                  delegate: nil)
            try stream.addStreamOutput(capture, type: .screen, sampleHandlerQueue: capture.queue)
            var started = false
            var startError: Error?
            stream.startCapture { e in DispatchQueue.main.async { startError = e; started = true } }
            while !started { pump(0.05) }
            if let startError {
                report.line("screen \(i + 1): capture did not start: \(startError.localizedDescription)")
                continue
            }
            capture.stream = stream
            captures.append(capture)
        } catch {
            report.line("screen \(i + 1): \(error.localizedDescription)")
        }
    }
    report.line("Capturing \(captures.count) screens (\(captures.first?.kind ?? "-") encoders).")

    var events: [String] = []
    let center = NSWorkspace.shared.notificationCenter
    let watched: [(Notification.Name, String)] = [
        (NSWorkspace.willSleepNotification, "Mac goes to sleep"), (NSWorkspace.didWakeNotification, "Mac woke"),
        (NSWorkspace.screensDidSleepNotification, "screens asleep"), (NSWorkspace.screensDidWakeNotification, "screens awake")]
    for (name, label) in watched {
        center.addObserver(forName: name, object: nil, queue: .main) { _ in events.append(label) }
    }

    csv.line("time,second," + (1...max(captures.count, 1)).map { "s\($0)_captured,s\($0)_idle,s\($0)_encoded,s\($0)_enc_avg_ms,s\($0)_enc_p95_ms" }
                .joined(separator: ",") + ",cpu_all_cores_pct,memory_mb,heat,power,lid_closed,main_display_asleep,events")
    let metrics = ProcessMetrics()
    _ = metrics.sample()
    var fpsPerScreen = [[Double]](repeating: [], count: captures.count)
    var allLatencies = [[Double]](repeating: [], count: captures.count)
    var cpu: [Double] = []
    var memoryPeak = 0.0
    var log: [String] = []
    let start = Date()
    var second = 0
    while Date().timeIntervalSince(start) < seconds {
        pump(max(0.01, start.addingTimeInterval(Double(second + 1)).timeIntervalSinceNow))
        guard Date().timeIntervalSince(start) >= Double(second + 1) else { continue }
        second = Int(Date().timeIntervalSince(start))
        let usage = metrics.sample()
        let samples = captures.map { $0.second() }
        let power = powerSource()
        let lid = lidClosed().map { $0 ? "closed" : "open" } ?? "?"
        let asleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
        let happened = events.joined(separator: " + ")
        events = []
        csv.line("\(stamp()),\(second)," + samples.map { s in
            "\(s.captured),\(s.idle),\(s.encoded),\(f(average(s.latencies), 2)),\(f(percentile(s.latencies, 0.95), 2))"
        }.joined(separator: ",") + ",\(f(usage.cpuPercent)),\(f(usage.memoryMB, 0)),\(thermalName()),\(power),\(lid),\(asleep),\(happened)")
        if second > 2 {   // after the start
            for (i, s) in samples.enumerated() {
                fpsPerScreen[i].append(Double(s.captured))
                allLatencies[i].append(contentsOf: s.latencies)
            }
            cpu.append(usage.cpuPercent)
            memoryPeak = max(memoryPeak, usage.memoryMB)
        }
        if !happened.isEmpty {
            log.append("\(stamp()) (second \(second)): \(happened); frames that second: "
                       + samples.map { "\($0.captured)" }.joined(separator: " / ") + "; lid \(lid), power \(power)")
        }
        if second == 5 {
            report.line("Power assertions, before → while capturing: " + assertionChanges(assertionsBefore, assertionCounts()))
            let own = ownAssertions()
            report.line(own.isEmpty ? "This process holds no power assertion." : "This process holds: " + own.joined(separator: " ¦ "))
        }
        if second % 10 == 0 {
            report.line("\(second) s: frames last second " + samples.map { "\($0.captured)" }.joined(separator: " / ")
                        + ", CPU \(f(usage.cpuPercent)) %, memory \(f(usage.memoryMB, 0)) MB, heat \(thermalName()), lid \(lid)")
        }
    }

    captures.forEach { $0.stop() }
    windows.forEach { $0.orderOut(nil) }
    displays.forEach { _ = $0.destroy() }
    ProcessInfo.processInfo.endActivity(activity)

    report.line("")
    report.line("| Screen | Captured FPS avg | Lowest second | Seconds under 55 | Encode avg ms | Encode p95 ms | Encoder |")
    report.line("|---|---|---|---|---|---|---|")
    for (i, capture) in captures.enumerated() {
        let fps = fpsPerScreen[i]
        report.line("| \(capture.index) | \(f(average(fps))) | \(f(fps.min() ?? 0, 0)) | \(fps.filter { $0 < 55 }.count) of \(fps.count) | "
                    + "\(f(average(allLatencies[i]))) | \(f(percentile(allLatencies[i], 0.95))) | \(capture.kind) |")
    }
    report.line("")
    report.line("CPU \(f(average(cpu))) % of all cores on average; memory up to \(f(memoryPeak, 0)) MB; heat at the end: \(thermalName())")
    report.line(log.isEmpty ? "No sleep or wake events." : "Sleep and wake:")
    log.forEach { report.line("  " + $0) }
    let warnings = BenchLog.take()
    if !warnings.isEmpty { report.line(""); warnings.forEach { report.line("app log: " + $0) } }
}

// ── Main ────────────────────────────────────────────────────────────────────

func size(_ text: String) -> (Int, Int)? {
    let parts = text.lowercased().split(separator: "x").compactMap { Int($0) }
    return parts.count == 2 && parts[0] > 0 && parts[1] > 0 ? (parts[0], parts[1]) : nil
}

let usage = """
    screens-bench displays
    screens-bench encode [seconds per row, default 8]
    screens-bench soak <encoders> <W>x<H> <fps> <minutes>
    screens-bench capture <screens> <W>x<H> <seconds>
    screens-bench control
    screens-bench peek | windows | sleep
    screens-bench sharpness codec|speed|screen|latency
    screens-bench clarity codec|screen
    Options: --out=<results file>  --csv=<file> (capture: one row a second)
    """

switch positional.first {
case "displays":
    runDisplays()
case "encode":
    runEncode(seconds: positional.count > 1 ? Double(positional[1]) ?? 8 : 8)
case "soak":
    guard positional.count == 5, let n = Int(positional[1]), let (w, h) = size(positional[2]),
          let fps = Int(positional[3]), let minutes = Double(positional[4]) else { print(usage); exit(1) }
    runSoak(screens: n, width: w, height: h, fps: fps, minutes: minutes)
case "capture":
    guard positional.count == 4, let n = Int(positional[1]), (1...8).contains(n), let (w, h) = size(positional[2]),
          let seconds = Double(positional[3]) else { print(usage); exit(1) }
    runCapture(screens: n, width: w, height: h, seconds: seconds)
case "control":
    runControl()
case "window-host":   // control's helper app
    runWindowHost(Array(positional.dropFirst()))
case "peek":          // S5
    runPeek()
case "windows":
    runWindows()
case "sleep":
    runSleep(dark: positional.count > 1 ? max(3, Int(positional[1]) ?? 15) : 15)
case "dock":
    runDock()
case "fullscreen":    // the Dock in full screen, resolutions, mirroring
    runFullScreen()
case "dockhold":      // which motion at the bottom brings the Dock to a PC's screen
    runDockHold()
case "dockfull":      // 1.1.2: the Dock while this Mac shows a full-screen app; a shaken pointer's size
    runDockFull()
case "dockpause":     // 1.1.2: the capture of a PC's screen paused so the Dock can come
    runDockPause()
case "dockhid":       // 1.1.2: the Dock brought by moves posted as a mouse's (IOHIDPostEvent)
    runDockHID()
case "sharpness":     // ROADMAP R12: how sharp text reaches a PC
    let shots = positional.dropFirst(2).first { $0.hasPrefix("shots=") }.map { String($0.dropFirst(6)) }
        ?? (outPath.map { ($0 as NSString).deletingPathExtension + "-shots" } ?? "sharpness-shots")
    switch positional.count > 1 ? positional[1] : "" {
    case "codec": runSharpnessCodec(shots: shots)
    case "speed": runSharpnessSpeed()
    case "screen": runSharpnessScreen(shots: shots)
    case "latency": runSharpnessLatency()
    default: print("screens-bench sharpness codec|speed|screen|latency [shots=<folder>]"); exit(1)
    }
case "clarity":       // 1.1.3: a Retina screen made as small as its PC's pixels, and its colour on the PC
    let shots = positional.dropFirst(2).first { $0.hasPrefix("shots=") }.map { String($0.dropFirst(6)) }
        ?? (outPath.map { ($0 as NSString).deletingPathExtension + "-shots" } ?? "clarity-shots")
    switch positional.count > 1 ? positional[1] : "" {
    case "codec": runClarityCodec(shots: shots)
    case "screen": runClarityScreen(shots: shots)
    default: print("screens-bench clarity codec|screen [shots=<folder>]"); exit(1)
    }
default:
    print(usage)
    exit(1)
}
exit(0)
