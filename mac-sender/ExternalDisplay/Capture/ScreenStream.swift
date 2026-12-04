// =============================================================================
// ScreenStream.swift — One screen a PC shows: display, capture, encoder
// =============================================================================
// SCREENS.md S2. Before S2 ScreenCaptureEngine held one of everything; now it
// holds one ScreenStream per screen (one per PC, or one shared with one PC at
// a time). Each has:
//   - its display: a virtual display made for it (VirtualDisplayManager, the
//     PC's identity and size), or this Mac's own display (a PC that shows it);
//   - a ScreenCaptureKit stream of that display, in the encoder's format
//     (full-range NV12, BT.709: docs/SMOOTHNESS.md step 4);
//   - its encoder and bitrate governor (step 6), keyframes on request with the
//     last frame re-encoded (step 2), and its frame rate (step 7, and the
//     encoder shared with the other screens: ScreenPlan);
//   - the pointer monitor for a PC that draws the pointer (step 1), and an
//     input injector that maps that PC's clicks onto this display.
// Its video goes to `target` (the device ID of the PC that shows it now).
// Main thread, except where marked.
// =============================================================================

import Foundation
import ScreenCaptureKit
import CoreMedia
import CoreImage
import VideoToolbox

final class ScreenStream: NSObject {

    /// What it shows
    enum Source: Equatable {
        case own(VirtualDisplayManager.Identity)   // a virtual display made for it
        case mac(CGDirectDisplayID)                // this Mac's own display
    }

    let key: String                 // the PC's device ID, or "shared" (one PC at a time)
    let source: Source
    let requestedSize: (width: Int, height: Int)
    private(set) var name: String
    private let sender: StreamSender
    private let virtualDisplay: VirtualDisplayManager?

    /// The display captured, and the capture's size (= the stream's)
    private(set) var displayID: CGDirectDisplayID = 0
    private(set) var width = 0
    private(set) var height = 0
    private(set) var isRunning = false
    /// Being made: its display, then its capture
    private(set) var isStarting = false
    /// stop() was called: a start still under way ends without capturing
    private var stopped = false
    /// Its PC's last RECEIVER_CAPS (to make it again after a failure)
    private(set) var lastCaps: ReceiverCapsPayload?

    /// The PC its video goes to (any thread)
    var target: String {
        get { targetLock.lock(); defer { targetLock.unlock() }; return _target }
        set { targetLock.lock(); _target = newValue; targetLock.unlock() }
    }
    private var _target: String
    private let targetLock = NSLock()

    // ── What the engine sets (main thread) ──
    private(set) var fps = 60
    private(set) var preset: QualityPreset
    private(set) var receiverRefreshHz: UInt32 = 0
    private(set) var receiverDrawsPointer = false
    private(set) var displayRefreshHz: Double = 60
    /// Step 7: the encoder could not keep up with 120 FPS at this size
    var encoderTooSlow = false
    /// The capture stopped by itself (display gone, system interruption)
    var onStopped: ((ScreenStream, Error) -> Void)?

    // ── Pipeline ──
    private var stream: SCStream?
    private var encoder: VideoEncoder?
    private(set) var governor: BitrateGovernor
    let injector = InputInjector()
    private let echo = PointerEcho()
    private var pointerMonitor: PointerMonitor?
    let statsTracker = CaptureStatsTracker()

    /// Dedicated queue for its frames — high priority, serial
    private let captureQueue: DispatchQueue

    // ── Capture queue only ──
    private var lastPixelBuffer: CVPixelBuffer?
    private var lastEncodedPTS = CMTime.invalid
    private var lastKeyframeRequest: Double = 0
    private let minKeyframeRequestInterval = 0.1   // seconds
    private var encodeFps = 60
    /// The engine's preview of this screen (≤ 10 FPS, downscaled); nil: none
    private var previewSink: ((CGImage) -> Void)?
    private var lastPreviewTime: Double = 0
    private static let previewInterval = 0.1
    private static let previewMaxWidth: CGFloat = 960
    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false, .cacheIntermediates: false])

    init(key: String, name: String, target: String, source: Source, size: (width: Int, height: Int),
         preset: QualityPreset, sender: StreamSender) {
        self.key = key
        self.name = name
        self._target = target
        self.source = source
        self.requestedSize = size
        self.preset = preset
        self.sender = sender
        self.governor = BitrateGovernor(preset: preset)
        if case .own = source { virtualDisplay = VirtualDisplayManager() } else { virtualDisplay = nil }
        captureQueue = DispatchQueue(label: "com.externaldisplay.capture.\(key.prefix(8))", qos: .userInteractive)
        super.init()
    }

    // ── Start ───────────────────────────────────────────────────────────────

    /// Makes its display (own: a virtual one; macOS lists it a moment later),
    /// starts capturing and encoding. `done(nil)` once it runs, else why not.
    func start(fps: Int, done whenDone: @escaping (String?) -> Void) {
        self.fps = fps
        isStarting = true
        let done: (String?) -> Void = { [weak self] error in
            self?.isStarting = false
            whenDone(error)
        }
        switch source {
        case .own(let identity):
            guard let display = virtualDisplay,
                  display.createDisplay(width: requestedSize.width, height: requestedSize.height,
                                        refreshHz: Self.displayRefreshHz(for: preset), identity: identity) else {
                return done(virtualDisplay?.errorMessage ?? "Could not make the screen")
            }
            displayID = display.virtualDisplayID
            display.whenActive { [weak self] listed in
                guard let self, !self.stopped else { return }
                guard listed else { return done("macOS did not list the screen") }
                self.displayRefreshHz = display.refreshHz
                self.startCapture(attempt: 1, done: done)
            }
        case .mac(let id):
            displayID = id
            displayRefreshHz = VirtualDisplayManager.refreshRate(of: id)
            startCapture(attempt: 1, done: done)
        }
    }

    /// ScreenCaptureKit lists a new display a little after macOS: a few tries
    private func startCapture(attempt: Int, done: @escaping (String?) -> Void) {
        Task { [weak self] in
            guard let self else { return }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let display = content.displays.first(where: { $0.displayID == self.displayID }) else {
                    guard attempt < 15 else {
                        await MainActor.run { done("ScreenCaptureKit does not list the screen") }
                        return
                    }
                    try? await Task.sleep(nanoseconds: 200_000_000)
                    await MainActor.run { self.startCapture(attempt: attempt + 1, done: done) }
                    return
                }
                // Our own windows are left out: no picture of the picture
                let excluded = content.windows.filter {
                    $0.owningApplication?.bundleIdentifier == Bundle.main.bundleIdentifier
                }
                let filter = SCContentFilter(display: display, excludingWindows: excluded)
                let (fps, pointer) = await MainActor.run { (self.fps, !self.receiverDrawsPointer) }
                // At the display's point resolution, as before S2
                let config = Self.streamConfiguration(width: display.width, height: display.height,
                                                      fps: fps, capturePointer: pointer)
                let stream = SCStream(filter: filter, configuration: config, delegate: self)
                try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: self.captureQueue)
                try await stream.startCapture()
                await MainActor.run {
                    guard !self.stopped else {   // its PC left while it started
                        Task { try? await stream.stopCapture() }
                        return
                    }
                    self.stream = stream
                    self.width = display.width
                    self.height = display.height
                    self.statsTracker.reset()
                    self.startEncoder()
                    self.injector.displayID = self.displayID
                    self.injector.displayWidth = CGFloat(display.width)
                    self.injector.displayHeight = CGFloat(display.height)
                    let bounds = CGDisplayBounds(self.displayID)
                    self.injector.displayOriginX = bounds.origin.x
                    self.injector.displayOriginY = bounds.origin.y
                    self.injector.echo = self.echo
                    if self.receiverDrawsPointer { self.startPointerMonitor() }
                    self.isRunning = true
                    Log.info(.capture, "Screen of '\(self.name)' started: \(display.width)×\(display.height) @ \(fps) FPS "
                             + "(display \(self.displayID), \(Int(self.displayRefreshHz.rounded())) Hz)")
                    done(nil)
                }
            } catch {
                await MainActor.run { done("Capture failed: \(error.localizedDescription)") }
            }
        }
    }

    /// Everything a stream is captured with, in one place
    static func streamConfiguration(width: Int, height: Int, fps: Int, capturePointer: Bool) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.width = width
        config.height = height
        // Frame rate from FrameRate.choose() and ScreenPlan: 120, 60, 45 or 30
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        // YCbCr 4:2:0 in full range, BT.709 (step 4): the H.264 encoder's input
        // format, so it needs no conversion pass — and exactly what the
        // receiver's shader expects. BGRA made VideoToolbox convert to video
        // range (16–235), which the receiver showed washed out.
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        config.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        config.colorSpaceName = CGColorSpace.sRGB
        // Left out when the receiver draws the pointer itself
        config.showsCursor = capturePointer
        // Surfaces ScreenCaptureKit can fill while we hold others (the encoder's,
        // and the frame kept for keyframe re-encodes). Not a delay: frames are
        // delivered at once. Fewer surfaces can stall the stream.
        config.queueDepth = 3
        return config
    }

    /// Refresh rate for a virtual display: 120 Hz for a preset that streams 120 FPS
    static func displayRefreshHz(for preset: QualityPreset) -> Double {
        preset.maxFps > 60 ? 120 : 60
    }

    private func startEncoder() {
        encoder?.stop()
        do {
            var config = EncoderConfig()
            config.width = Int32(width)
            config.height = Int32(height)
            config.fps = Double(fps)
            config.bitrateBps = preset.startBitrateBps
            let enc = try VideoEncoder(config: config)
            enc.onEncodedFrame = { [weak self] sampleBuffer, isKeyframe, timing in
                guard let self else { return }
                // Convert AVCC → Annex B (with room for the timing prefix) and send
                if let frame = H264Converter.annexBData(from: sampleBuffer, isKeyframe: isKeyframe,
                                                       reservedPrefix: FrameTimingPrefix.size) {
                    self.sender.sendVideoFrame(deviceId: self.target, frameData: frame, isKeyframe: isKeyframe, timing: timing)
                } else {
                    // Never sent, never numbered: the receiver cannot notice the
                    // gap, and the next frames build on this one
                    Log.every(5, key: "annexb-failed", .warning, .encoder, "Could not convert a frame — sending a keyframe")
                    self.requestKeyframe()
                }
            }
            encoder = enc
            captureQueue.async { [weak self] in
                self?.encodeFps = self?.fps ?? 60
                self?.lastPixelBuffer = nil   // another size than the next encoder expects
                self?.lastEncodedPTS = .invalid
            }
            // Adaptive bitrate within the preset (step 6), from its own channel's numbers
            let governor = BitrateGovernor(preset: preset)
            governor.onBitrateChange = { [weak enc] in enc?.updateBitrate($0) }
            governor.encoderOutputBps = { [weak enc] in Int((enc?.currentStats().outputBitrateMbps ?? 0) * 1_000_000) }
            governor.sentBps = { [weak self] in Int((self.map { $0.sender.sendMbps(deviceId: $0.target) } ?? 0) * 1_000_000) }
            self.governor = governor
        } catch {
            Log.error(.encoder, "Encoder for '\(name)': \(error)")
        }
    }

    // ── Its PC: who, and what it can do ─────────────────────────────────────

    /// Another PC shows it now (one PC at a time), or its PC came back: the
    /// bitrate starts afresh and the next frame is a keyframe
    func streamTo(_ deviceId: String, name: String) {
        target = deviceId
        self.name = name
        governor.reset()
        requestKeyframe()
    }

    /// RECEIVER_CAPS: where the pointer is drawn, the refresh rate of the PC's screen
    func apply(_ caps: ReceiverCapsPayload) {
        lastCaps = caps
        receiverRefreshHz = caps.refreshHz
        setReceiverDrawsPointer(caps.flags & ReceiverCapsPayload.localCursor != 0)
    }

    /// Step 7 and the shared encoder (ScreenPlan): the frame rate it streams at
    func setFrameRate(_ newFps: Int) {
        guard newFps != fps else { return }
        Log.info(.capture, "'\(name)': frame rate \(fps) → \(newFps) FPS")
        fps = newFps
        encoder?.updateFrameRate(newFps)
        captureQueue.async { [weak self] in self?.encodeFps = newFps }
        updateStreamConfiguration(what: "the frame rate")
    }

    func setPreset(_ newPreset: QualityPreset) {
        preset = newPreset
        governor.apply(newPreset)
        if let display = virtualDisplay, display.isActive {
            displayRefreshHz = display.setRefreshRate(Self.displayRefreshHz(for: newPreset))
        }
    }

    private func setReceiverDrawsPointer(_ draws: Bool) {
        if draws {
            // Every announcement starts afresh (it also comes after a
            // reconnect), so the receiver gets the current shape and position
            if isRunning { startPointerMonitor() }
        } else {
            pointerMonitor?.stop()
            pointerMonitor = nil
        }
        guard draws != receiverDrawsPointer else { return }
        receiverDrawsPointer = draws
        Log.info(.input, "'\(name)': " + (draws ? "the receiver draws the pointer: captured without it"
                                                 : "pointer captured in the video"))
        updateStreamConfiguration(what: "the pointer capture")
    }

    private func startPointerMonitor() {
        pointerMonitor?.stop()
        let monitor = PointerMonitor(displayID: displayID, streamWidth: width, echo: echo)
        monitor.onShape = { [weak self] shape in
            guard let self else { return }
            self.sender.sendCursorShape(deviceId: self.target, shape)
        }
        monitor.onPosition = { [weak self] position in
            guard let self else { return }
            self.sender.sendCursorPosition(deviceId: self.target, position)
        }
        monitor.start()
        pointerMonitor = monitor
    }

    /// Apply the frame rate and pointer mode without restarting the stream
    private func updateStreamConfiguration(what: String) {
        guard let stream, width > 0, height > 0 else { return }
        let config = Self.streamConfiguration(width: width, height: height, fps: fps, capturePointer: !receiverDrawsPointer)
        stream.updateConfiguration(config) { error in
            if let error { Log.warning(.capture, "Could not change \(what): \(error.localizedDescription)") }
        }
    }

    // ── Keyframes (Phase 15) ────────────────────────────────────────────────

    /// Force an IDR frame now. The last captured frame is re-encoded so the
    /// receiver recovers even when the screen is static (no new frames). Any thread.
    func requestKeyframe() {
        captureQueue.async { [weak self] in
            guard let self, let encoder = self.encoder else { return }
            let now = CACurrentMediaTime()
            guard now - self.lastKeyframeRequest >= self.minKeyframeRequestInterval else { return }
            self.lastKeyframeRequest = now
            encoder.forceKeyframe()
            if let pixelBuffer = self.lastPixelBuffer {
                // Old content: its real capture time would count the idle period as latency
                self.encodeFrame(pixelBuffer, pts: CMClockGetTime(CMClockGetHostTimeClock()),
                                 captureUs: HostClock.nowUs(), captureIsReal: false)
            }
        }
    }

    /// Capture queue: encode with strictly increasing timestamps
    private func encodeFrame(_ pixelBuffer: CVPixelBuffer, pts: CMTime, captureUs: UInt64, captureIsReal: Bool) {
        if lastEncodedPTS.isValid && CMTimeCompare(pts, lastEncodedPTS) <= 0 { return }
        lastEncodedPTS = pts
        encoder?.encode(pixelBuffer: pixelBuffer, presentationTime: pts,
                        duration: CMTime(value: 1, timescale: CMTimeScale(encodeFps)),
                        captureUs: captureUs, captureIsReal: captureIsReal)
    }

    // ── Statistics and preview ──────────────────────────────────────────────

    func encoderStats() -> EncoderStats { encoder?.currentStats() ?? EncoderStats() }

    /// Step 7, once a second: did the encoder fall behind?
    func encoderLoadSecond() -> (behind: Bool, last: EncoderLoad.Second)? { encoder?.loadSecond() }

    /// The engine's preview of this screen, or none
    func setPreview(_ sink: ((CGImage) -> Void)?) {
        captureQueue.async { [weak self] in self?.previewSink = sink }
    }

    // ── Stop ────────────────────────────────────────────────────────────────

    /// Stops capturing and encoding. removeDisplay: its own display goes too,
    /// its windows moved to this Mac's main display first (WindowRescuer).
    func stop(removeDisplay: Bool = true) {
        stopped = true
        isRunning = false
        isStarting = false
        let stream = self.stream
        self.stream = nil
        pointerMonitor?.stop()
        pointerMonitor = nil
        encoder?.stop()
        encoder = nil
        captureQueue.async { [weak self] in
            self?.lastPixelBuffer = nil
            self?.previewSink = nil
        }
        Task { try? await stream?.stopCapture() }
        if removeDisplay, let display = virtualDisplay, display.isActive {
            WindowRescuer.moveWindows(off: display.virtualDisplayID)
            display.destroyDisplay()
        }
        Log.info(.capture, "Screen of '\(name)' stopped" + (removeDisplay && virtualDisplay != nil ? " and removed" : ""))
    }

    deinit {
        encoder?.stop()
    }
}

// MARK: - SCStreamOutput (its frames)

extension ScreenStream: SCStreamOutput {

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let attachmentsArray = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[String: Any]],
              let attachments = attachmentsArray.first,
              let statusRawValue = attachments[SCStreamFrameInfo.status.rawValue] as? Int,
              let status = SCFrameStatus(rawValue: statusRawValue) else { return }

        // Only complete frames: idle = the screen did not change
        guard status == .complete, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        // displayTime = when this frame was on screen (mach absolute time)
        let nowUs = HostClock.nowUs()
        var captureUs = nowUs
        if let displayTicks = (attachments[SCStreamFrameInfo.displayTime.rawValue] as? NSNumber)?.uint64Value,
           displayTicks > 0 {
            captureUs = min(HostClock.microseconds(fromMachTicks: displayTicks), nowUs)
        }
        let captureTime = CACurrentMediaTime()
        statsTracker.recordFrame(time: captureTime, width: CVPixelBufferGetWidth(pixelBuffer),
                                 height: CVPixelBufferGetHeight(pixelBuffer),
                                 captureLatencyMs: Double(nowUs - captureUs) / 1000)

        // Every frame to the encoder (GPU→GPU, fast)
        lastPixelBuffer = pixelBuffer
        encodeFrame(pixelBuffer, pts: CMSampleBufferGetPresentationTimeStamp(sampleBuffer),
                    captureUs: captureUs, captureIsReal: true)

        // Throttled, downscaled preview: a GPU→CPU readback, ≤ 10 FPS at 960 px wide
        guard let previewSink, captureTime - lastPreviewTime >= Self.previewInterval else { return }
        lastPreviewTime = captureTime
        var image = CIImage(cvPixelBuffer: pixelBuffer)
        if image.extent.width > Self.previewMaxWidth {
            let scale = Self.previewMaxWidth / image.extent.width
            image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        if let cgImage = Self.ciContext.createCGImage(image, from: image.extent) { previewSink(cgImage) }
    }
}

// MARK: - SCStreamDelegate (it stopped by itself)

extension ScreenStream: SCStreamDelegate {

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        Log.error(.capture, "Screen of '\(name)': capture stopped with error: \(error)")
        DispatchQueue.main.async { [weak self] in
            guard let self, self.stream === stream else { return }   // stale, or stopped on purpose
            self.stream = nil
            self.isRunning = false
            self.onStopped?(self, error)
        }
    }
}
