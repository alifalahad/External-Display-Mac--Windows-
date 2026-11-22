// =============================================================================
// ScreenCaptureEngine.swift — ScreenCaptureKit capture engine + H.264 encoder
// =============================================================================
// Captures a selected display at up to 120 FPS via ScreenCaptureKit, then
// feeds CVPixelBuffer frames to:
//   1. VideoToolbox H.264 hardware encoder (GPU→GPU, all frames)
//   2. CIContext → CGImage preview (≤ 10 FPS, downscaled; paused while streaming)
//
// Key design decisions:
// - Captured as full-range YCbCr 4:2:0 (NV12), the encoder's own input format:
//   no conversion pass before encoding (docs/SMOOTHNESS.md, step 4)
// - The preview is a GPU→CPU readback: throttled, downscaled, can be switched off
// - Encoder runs at full capture rate for smooth output
// - UI statistics are pulled once per second (diagnosticsTimer), never pushed per frame
// =============================================================================

import Foundation
import ScreenCaptureKit
import CoreMedia
import CoreImage
import VideoToolbox
import Combine

final class ScreenCaptureEngine: NSObject, ObservableObject {

    // ── Published state (read on main thread) ───────────────────────────────

    @Published var capturedFrame: CGImage?
    @Published var stats = CaptureStats()
    @Published var encoderStats = EncoderStats()
    @Published var networkStats = NetworkStats()
    @Published var processUsage = ProcessUsage()

    /// Live preview while streaming. Off by default (Phase 17): the picture is
    /// on the Windows display anyway, and every preview is a GPU→CPU readback.
    @Published var previewWhileStreaming = false {
        didSet { updatePreviewGate() }
    }

    /// True while streaming with the preview off (the UI explains why it is blank)
    @Published private(set) var previewPaused = false

    /// Clipboard sharing with the PC (both directions). Off = nothing copied
    /// on either machine reaches the other.
    @Published var shareClipboard = UserDefaults.standard.object(forKey: "shareClipboard") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(shareClipboard, forKey: "shareClipboard")
            if shareClipboard { clipboardSync?.start() } else { clipboardSync?.stop() }
            Log.info(.clipboard, "Clipboard sharing \(shareClipboard ? "on" : "off")")
        }
    }

    /// Quality preset (Phase 18): frame rate and bitrate ceiling. Applies live.
    @Published var qualityPreset = QualityPreset.saved {
        didSet {
            guard qualityPreset != oldValue else { return }
            QualityPreset.saved = qualityPreset
            applyQualityPreset()
        }
    }
    /// Frames per second streamed now, and why (docs/SMOOTHNESS.md, step 7)
    @Published private(set) var streamFps = 60
    @Published private(set) var frameRateNote = "60 FPS"
    @Published var isCapturing = false
    @Published var isEncoding = false
    @Published var availableDisplays: [SCDisplay] = []
    @Published var selectedDisplayIndex: Int = 0
    @Published var errorMessage: String?

    /// Network sender — published so ContentView can observe connection state
    let sender = StreamSender()

    /// Virtual display manager — creates a second display on macOS
    let virtualDisplayManager = VirtualDisplayManager()

    /// Pairing manager — handles secure device authentication
    let pairingManager = PairingManager(directory: AppInstance.dataDirectory)

    /// This Mac's ID and name as PCs see them (DEVICES.md D2)
    let identity = MacIdentity(directory: AppInstance.dataDirectory, computerName: AppInstance.computerName)

    override init() {
        super.init()
        // Wire pairing manager to sender immediately so it's ready
        // before any connections arrive
        sender.pairingManager = pairingManager
        sender.setIdentity(id: identity.id, name: identity.name)
        // D5: the first start, no PC paired yet: pairing is open until one is,
        // so the first pairing stays as simple as before
        if pairingManager.pairedCount == 0 { sender.openPairingUntilPaired() }
        pairingManager.onDecision = { [weak self] deviceId, approved in
            self?.sender.resolvePairing(deviceId: deviceId, approved: approved)
        }
        sender.onReceiverCaps = { [weak self] caps in
            DispatchQueue.main.async {
                guard let self else { return }
                self.setReceiverDrawsPointer(caps.flags & ReceiverCapsPayload.localCursor != 0)
                self.receiverRefreshHz = caps.refreshHz
                self.updateFrameRate()
            }
        }

        // ContentView only observes the engine; re-publish nested pairing
        // changes so a request appears the moment a receiver connects.
        pairingCancellable = pairingManager.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
        identityCancellable = identity.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
        // The connection state and "moved to … — Move back" (D4) at once
        senderChangeCancellable = sender.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
        // D6: a PC connected (or removed its pairing): also a notification
        noticeCancellable = sender.$deviceNotice
            .compactMap { $0 }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notice in self?.notifier.post(notice.text) }
    }

    private var pairingCancellable: AnyCancellable?
    private var identityCancellable: AnyCancellable?
    private var senderChangeCancellable: AnyCancellable?
    private var noticeCancellable: AnyCancellable?
    private let notifier = ConnectionNotifier()

    // ── Paired PCs (DEVICES.md D6) ──────────────────────────────────────────

    /// What this PC may do: saved, and applied to its connection at once
    func setPermissions(_ permissions: DevicePermissions, for deviceId: String) {
        pairingManager.setPermissions(permissions, for: deviceId)
        sender.permissionsChanged(deviceId: deviceId)
    }

    /// The name this Mac shows for the PC ("" = its own name again)
    func renamePC(_ deviceId: String, to name: String) {
        pairingManager.rename(deviceId: deviceId, to: name)
    }

    /// Forget a PC: it must pair again, and it is disconnected at once
    func forgetPC(_ deviceId: String) {
        pairingManager.unpair(deviceId: deviceId)
        sender.forget(deviceId: deviceId)
    }

    /// "Name shown on PCs" (main thread): announced at once, sent from the
    /// next connection on. Empty: the computer's name.
    func setMacName(_ text: String) {
        let name = identity.setName(text)
        sender.setIdentity(id: identity.id, name: name)
    }

    // ── Internals ───────────────────────────────────────────────────────────

    private var stream: SCStream?
    private var encoder: VideoEncoder?
    private var frameCounter: UInt64 = 0

    // ── Preview throttling (capture queue only) ─────────────────────────────
    private var previewEnabledOnCaptureQueue = true
    private var lastPreviewTime: Double = 0
    private let previewInterval = 0.1        // ≤ 10 FPS
    private let previewMaxWidth: CGFloat = 960

    // ── Diagnostics (main thread) ───────────────────────────────────────────
    private var diagnosticsTimer: DispatchSourceTimer?
    private let processMetrics = ProcessMetrics()

    /// Keeps App Nap from throttling us while the window is hidden (main thread)
    private var streamingActivity: NSObjectProtocol?

    // ── Keyframe recovery (capture queue only) ──────────────────────────────
    /// Last complete frame — re-encoded on keyframe requests, because
    /// ScreenCaptureKit delivers nothing while the screen is static.
    private var lastPixelBuffer: CVPixelBuffer?
    private var lastEncodedPTS = CMTime.invalid
    private var lastKeyframeRequest: Double = 0
    private let minKeyframeRequestInterval = 0.1  // seconds

    // ── Capture auto-restart (main thread) ──────────────────────────────────
    private var captureRestartTask: Task<Void, Never>?
    private var captureRestartAttempts = 0

    /// Dedicated queue for frame processing — high priority, serial
    private let captureQueue = DispatchQueue(
        label: "com.externaldisplay.capture",
        qos: .userInteractive
    )

    /// CIContext for CVPixelBuffer → CGImage conversion (GPU-accelerated)
    private let ciContext = CIContext(options: [
        .useSoftwareRenderer: false,
        .cacheIntermediates: false       // Don't cache — each frame is unique
    ])

    private let statsTracker = CaptureStatsTracker()

    /// Adaptive bitrate: the receiver's delay feedback, or loss/RTT tiers for
    /// older receivers (docs/SMOOTHNESS.md, step 6)
    private var bitrateGovernor: BitrateGovernor?

    /// Input injector — forwards mouse/keyboard from Windows to Mac
    private var inputInjector: InputInjector?

    /// Clipboard sync — bidirectional clipboard between Mac and Windows
    private var clipboardSync: ClipboardSync?

    /// The display being captured (input and pointer positions map to it),
    /// and the capture size in pixels
    private var capturedDisplayID: CGDirectDisplayID = 0
    private var captureWidth = 0
    private var captureHeight = 0

    // ── Frame rate (docs/SMOOTHNESS.md, step 7) ──
    /// Main thread. The PC's screen (RECEIVER_CAPS; 0 = not said), the captured
    /// display, and sizes at which the encoder could not keep up with 120 FPS.
    private var receiverRefreshHz: UInt32 = 0
    private var displayRefreshHz: Double = 60
    private var encoderTooSlowAt = Set<String>()
    /// Capture queue: the frame duration handed to the encoder
    private var encodeFps = 60

    // ── Pointer drawn by the receiver (docs/SMOOTHNESS.md, step 1) ──
    /// Main thread. Set by RECEIVER_CAPS for the current connection.
    private var receiverDrawsPointer = false
    private var pointerMonitor: PointerMonitor?
    private let pointerEcho = PointerEcho()

    // ── Encoder Control ─────────────────────────────────────────────────────

    /// Start the H.264 encoder with the given resolution and frame rate
    func startEncoder(width: Int, height: Int, fps: Int) {
        stopEncoder()
        do {
            let preset = qualityPreset
            var config = EncoderConfig()
            config.width = Int32(width)
            config.height = Int32(height)
            config.fps = Double(fps)
            config.bitrateBps = preset.startBitrateBps
            let enc = try VideoEncoder(config: config)

            enc.onEncodedFrame = { [weak self] sampleBuffer, isKeyframe, timing in
                // Convert AVCC → Annex B (with room for the timing prefix) and send
                guard let self = self, self.sender.state.isStreaming else { return }
                if let frame = H264Converter.annexBData(from: sampleBuffer, isKeyframe: isKeyframe,
                                                       reservedPrefix: FrameTimingPrefix.size) {
                    self.sender.sendVideoFrame(frameData: frame, isKeyframe: isKeyframe, timing: timing)
                } else {
                    // Never sent, never numbered: the receiver cannot notice the
                    // gap, and the next frames build on this one
                    Log.every(5, key: "annexb-failed", .warning, .encoder, "Could not convert a frame — sending a keyframe")
                    self.requestKeyframe()
                }
            }

            // Configure sender with stream parameters
            sender.streamWidth = UInt32(width)
            sender.streamHeight = UInt32(height)
            sender.streamFPS = UInt32(fps)
            sender.streamBitrate = UInt32(preset.startBitrateBps)
            captureQueue.async { [weak self] in self?.encodeFps = fps }

            // Adaptive bitrate (within the preset's bounds): reports from the receiver → governor
            let governor = BitrateGovernor(preset: preset)
            governor.onBitrateChange = { [weak enc] newBps in
                enc?.updateBitrate(newBps)
            }
            governor.encoderOutputBps = { [weak enc] in
                Int((enc?.currentStats().outputBitrateMbps ?? 0) * 1_000_000)
            }
            governor.sentBps = { [weak self] in Int((self?.sender.statsSnapshot().sendMbps ?? 0) * 1_000_000) }
            bitrateGovernor = governor
            sender.onQualityReport = { [weak governor] report in governor?.onQualityReport(report) }
            sender.onRateFeedback = { [weak governor] feedback in governor?.onRateFeedback(feedback) }

            // Set up input injector
            let injector = InputInjector()
            injector.displayWidth = CGFloat(width)
            injector.displayHeight = CGFloat(height)
            injector.displayID = capturedDisplayID
            injector.echo = pointerEcho

            // If virtual display is active, set the display origin offset
            // so mouse events land on the virtual display, not the main screen
            if virtualDisplayManager.isActive {
                let bounds = virtualDisplayManager.getDisplayBounds()
                injector.displayOriginX = bounds.origin.x
                injector.displayOriginY = bounds.origin.y
                Log.info(.app, "Input mapped to virtual display at (\(bounds.origin.x), \(bounds.origin.y))")
            }
            inputInjector = injector

            // Wire up input events from receiver → injector
            sender.onInputEvent = { [weak injector] event in
                injector?.processEvent(event)
            }

            encoder = enc

            // Set up clipboard sync
            let clipboard = ClipboardSync()
            clipboard.onClipboardChanged = { [weak self] data in
                self?.sender.sendClipboardData(data)
            }
            sender.onClipboardData = { [weak self, weak clipboard] data in
                DispatchQueue.main.async {
                    guard self?.shareClipboard == true else { return }   // sharing off: ignore
                    clipboard?.receiveRemoteClipboard(data)
                }
            }
            if shareClipboard { clipboard.start() }
            clipboardSync = clipboard

            DispatchQueue.main.async { [weak self] in
                self?.isEncoding = true
            }

            // Phase 15: receiver asks for a keyframe (stream start, packet loss, decoder reset)
            sender.onKeyframeRequest = { [weak self] in
                self?.requestKeyframe()
            }

            // Phase 15: Set up sleep/wake observer
            setupSleepWakeObserver()

            Log.info(.app, "Encoder started with adaptive quality + input forwarding + clipboard sync")
        } catch {
            DispatchQueue.main.async { [weak self] in
                self?.errorMessage = "Encoder error: \(error.localizedDescription)"
            }
            Log.error(.app, "Encoder error: \(error)")
        }
    }

    /// Stop the H.264 encoder
    func stopEncoder() {
        encoder?.stop()
        encoder = nil
        captureQueue.async { [weak self] in
            // The old frame may have a different size than the next encoder expects
            self?.lastPixelBuffer = nil
            self?.lastEncodedPTS = .invalid
        }
        bitrateGovernor = nil
        sender.onRateFeedback = nil
        inputInjector = nil
        clipboardSync?.stop()
        clipboardSync = nil
        sender.onQualityReport = nil
        sender.onInputEvent = nil
        sender.onClipboardData = nil
        sender.onKeyframeRequest = nil
        removeSleepWakeObserver()
        DispatchQueue.main.async { [weak self] in
            self?.isEncoding = false
            self?.encoderStats = EncoderStats()
        }
    }

    // ── Display Discovery ───────────────────────────────────────────────────

    /// Fetch available displays from ScreenCaptureKit.
    /// On first call, this triggers the screen recording permission prompt.
    /// Auto-retries every 2 seconds if permission is not yet granted.
    func refreshDisplays() async {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(
                false, onScreenWindowsOnly: true
            )
            await MainActor.run {
                self.availableDisplays = content.displays
                if self.selectedDisplayIndex >= content.displays.count {
                    self.selectedDisplayIndex = 0
                }
                self.errorMessage = nil
            }
        } catch {
            await MainActor.run {
                // Keep availableDisplays empty so UI shows permission state
                self.availableDisplays = []
                // Store the error but simplify the message — full detail in logs
                self.errorMessage = "Permission denied"
            }
            Log.error(.capture, "Permission error: \(error.localizedDescription)")

            // Auto-retry after 2s so user doesn't need to click Refresh
            // manually after granting permission in System Settings
            guard !isCapturing else { return }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !isCapturing else { return }
            await refreshDisplays()
        }
    }

    // ── Start Capture ───────────────────────────────────────────────────────

    @discardableResult
    func startCapture() async -> Bool {
        // ── Determine which display to capture ──────────────────────────────
        let display: SCDisplay

        if virtualDisplayManager.isActive {
            // Prefer the virtual display when it's active
            let vdID = virtualDisplayManager.virtualDisplayID
            if let vd = availableDisplays.first(where: { $0.displayID == vdID }) {
                display = vd
                Log.info(.capture, "Using virtual display ID=\(vdID)")
            } else {
                // Virtual display not in the list yet — refresh and retry
                await refreshDisplays()
                if let vd = availableDisplays.first(where: { $0.displayID == vdID }) {
                    display = vd
                    Log.info(.capture, "Using virtual display ID=\(vdID) (after refresh)")
                } else {
                    await MainActor.run {
                        self.errorMessage = "Virtual display not found in ScreenCaptureKit. Refresh displays."
                    }
                    return false
                }
            }
        } else {
            // No virtual display — use selected physical display
            guard selectedDisplayIndex < availableDisplays.count else {
                await MainActor.run { self.errorMessage = "No display selected" }
                return false
            }
            display = availableDisplays[selectedDisplayIndex]
        }

        do {
            // Re-fetch content to get current windows for exclusion
            let content = try await SCShareableContent.excludingDesktopWindows(
                false, onScreenWindowsOnly: true
            )

            // Exclude our own app's windows to avoid the infinite mirror effect
            let excludedWindows = content.windows.filter {
                $0.owningApplication?.bundleIdentifier == Bundle.main.bundleIdentifier
            }

            // Configure the content filter
            let filter = SCContentFilter(
                display: display,
                excludingWindows: excludedWindows
            )

            // Capture at the display's point resolution, at the frame rate this
            // display, the preset, the PC and the encoder allow (step 7)
            capturedDisplayID = display.displayID
            captureWidth = display.width
            captureHeight = display.height
            let displayHz = VirtualDisplayManager.refreshRate(of: display.displayID)
            let (drawsPointer, fps) = await MainActor.run { () -> (Bool, Int) in
                self.displayRefreshHz = displayHz
                self.updateFrameRate()
                return (self.receiverDrawsPointer, self.streamFps)
            }
            let config = Self.streamConfiguration(width: display.width, height: display.height,
                                                  fps: fps, capturePointer: !drawsPointer)

            // Create and configure the stream
            let stream = SCStream(filter: filter, configuration: config, delegate: self)

            try stream.addStreamOutput(
                self,
                type: .screen,
                sampleHandlerQueue: captureQueue
            )

            try await stream.startCapture()

            self.stream = stream
            statsTracker.reset()
            frameCounter = 0

            await MainActor.run {
                self.isCapturing = true
                self.errorMessage = nil
            }

            // Auto-start encoder with capture resolution
            startEncoder(width: display.width, height: display.height, fps: fps)

            // Start network listener (Windows receiver will connect here)
            sender.startListening()

            // Watch for connection state changes — auto-start streaming
            setupSenderObserver()

            await MainActor.run {
                self.startDiagnosticsTimer()
                self.beginStreamingActivity()
                // Restarted capture (maybe another display): the monitor follows it
                if self.receiverDrawsPointer { self.startPointerMonitor() }
            }

            // After an auto-restart the receiver may still be streaming —
            // resend stream parameters (resolution may have changed)
            sender.restartStreamIfActive()
            await MainActor.run { self.captureRestartAttempts = 0 }

            let modeStr = virtualDisplayManager.isActive ? "Virtual" : "Physical"
            Log.info(.capture, "Started (\(modeStr)): \(display.width)×\(display.height) @ \(fps) FPS "
                     + "(display \(Int(displayHz.rounded())) Hz), quality \(qualityPreset.rawValue)")
            return true

        } catch {
            await MainActor.run {
                self.errorMessage = "Capture failed: \(error.localizedDescription)"
                self.isCapturing = false
            }
            Log.error(.capture, "Error: \(error)")
            return false
        }
    }

    // ── Stop Capture ────────────────────────────────────────────────────────

    func stopCapture() {
        // A pending auto-restart must not bring capture back after the user stopped it
        captureRestartTask?.cancel()
        captureRestartTask = nil
        captureRestartAttempts = 0

        let stream = self.stream
        guard stream != nil || isCapturing else { return }
        self.stream = nil

        // Stop network sender and encoder
        sender.stop()
        stopEncoder()
        senderCancellable = nil
        DispatchQueue.main.async { [weak self] in self?.setReceiverDrawsPointer(false) }
        diagnosticsTimer?.cancel()
        diagnosticsTimer = nil
        endStreamingActivity()

        Task {
            do {
                try await stream?.stopCapture()
            } catch {
                Log.error(.capture, "Stop error: \(error)")
            }
            await MainActor.run {
                self.isCapturing = false
                self.capturedFrame = nil
            }
            Log.info(.capture, "Stopped. Total frames: \(statsTracker.totalFrames)")
        }
    }

    /// Stop everything including virtual display
    func stopAll() {
        stopCapture()
        virtualDisplayManager.destroyDisplay()
    }

    // ── Sender State Observer ───────────────────────────────────────────────

    private var senderCancellable: AnyCancellable?

    /// Watch sender state — auto-start streaming when a peer connects
    private func setupSenderObserver() {
        senderCancellable = sender.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] newState in
                switch newState {
                case .connected:
                    // Peer connected — begin streaming, from the preset's start bitrate
                    self?.bitrateGovernor?.reset()
                    self?.sender.startStreaming()
                case .streaming:
                    break
                default:
                    // No receiver: the next one may not draw the pointer, or
                    // have a 120 Hz screen
                    self?.setReceiverDrawsPointer(false)
                    self?.receiverRefreshHz = 0
                    self?.updateFrameRate()
                }
                self?.updatePreviewGate(streaming: newState.isStreaming)
            }
    }

    // ── Keyframe Requests (Phase 15) ────────────────────────────────────────

    /// Force an IDR frame now. The last captured frame is re-encoded so the
    /// receiver recovers even when the screen is static (no new SCK frames).
    func requestKeyframe() {
        captureQueue.async { [weak self] in
            guard let self = self, let encoder = self.encoder else { return }
            let now = CACurrentMediaTime()
            guard now - self.lastKeyframeRequest >= self.minKeyframeRequestInterval else { return }
            self.lastKeyframeRequest = now

            encoder.forceKeyframe()
            if let pixelBuffer = self.lastPixelBuffer {
                let pts = CMClockGetTime(CMClockGetHostTimeClock())
                // Old content: its real capture time would count the idle period as latency
                self.encodeFrame(pixelBuffer, pts: pts, captureUs: HostClock.nowUs(), captureIsReal: false)
            }
            Log.debug(.app, "Keyframe forced")
        }
    }

    /// Encode on the capture queue with strictly increasing timestamps
    private func encodeFrame(_ pixelBuffer: CVPixelBuffer, pts: CMTime,
                             captureUs: UInt64, captureIsReal: Bool) {
        if lastEncodedPTS.isValid && CMTimeCompare(pts, lastEncodedPTS) <= 0 { return }
        lastEncodedPTS = pts
        encoder?.encode(pixelBuffer: pixelBuffer, presentationTime: pts,
                        duration: CMTime(value: 1, timescale: CMTimeScale(encodeFps)),
                        captureUs: captureUs, captureIsReal: captureIsReal)
    }

    // ── Quality (Phase 18) ──────────────────────────────────────────────────

    /// Main thread. New ceiling for adaptive bitrate; new capture frame rate
    /// without restarting the stream.
    private func applyQualityPreset() {
        let preset = qualityPreset
        Log.info(.quality, "Quality preset: \(preset.rawValue) (\(preset.summary))")
        bitrateGovernor?.apply(preset)
        // Step 7: the virtual display refreshes at 120 Hz only for High (also
        // before capture starts: it then captures at the rate set here)
        let vdm = virtualDisplayManager
        if vdm.isActive {
            let hz = vdm.setRefreshRate(Self.displayRefreshHz(for: preset))
            if capturedDisplayID == vdm.virtualDisplayID { displayRefreshHz = hz }
        }
        updateFrameRate()
    }

    /// Refresh rate for a virtual display: 120 Hz for a preset that streams 120 FPS
    static func displayRefreshHz(for preset: QualityPreset) -> Double {
        preset.maxFps > 60 ? 120 : 60
    }

    /// Main thread. A virtual display at the size asked for, refreshing at the
    /// rate the preset streams at
    @discardableResult
    func createVirtualDisplay(width: Int, height: Int) -> Bool {
        virtualDisplayManager.createDisplay(width: width, height: height,
                                            refreshHz: Self.displayRefreshHz(for: qualityPreset))
    }

    /// Main thread. The frame rate FrameRate.choose() allows now; capture,
    /// encoder and sender follow without restarting the stream (the receiver
    /// needs no new START_STREAM for it)
    private func updateFrameRate() {
        let keepsUp = !encoderTooSlowAt.contains("\(captureWidth)x\(captureHeight)")
        let fps = FrameRate.choose(preset: qualityPreset, receiverRefreshHz: receiverRefreshHz,
                                   displayRefreshHz: displayRefreshHz, encoderKeepsUp: keepsUp)
        frameRateNote = FrameRate.describe(preset: qualityPreset, receiverRefreshHz: receiverRefreshHz,
                                           displayRefreshHz: displayRefreshHz, encoderKeepsUp: keepsUp)
        guard fps != streamFps else { return }
        Log.info(.capture, "Frame rate \(streamFps) → \(fps) FPS (\(frameRateNote); PC screen "
                 + "\(receiverRefreshHz) Hz, display \(Int(displayRefreshHz.rounded())) Hz)")
        streamFps = fps
        encoder?.updateFrameRate(fps)
        sender.streamFPS = UInt32(fps)
        captureQueue.async { [weak self] in self?.encodeFps = fps }
        updateStreamConfiguration(what: "the frame rate")
    }

    /// Everything the stream is captured with, in one place
    static func streamConfiguration(width: Int, height: Int, fps: Int,
                                    capturePointer: Bool) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.width = width
        config.height = height
        // Frame rate from FrameRate.choose(): 120, 60, or 30 for Battery Saver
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

    /// Main thread. Apply the current preset and pointer mode without
    /// restarting the stream.
    private func updateStreamConfiguration(what: String) {
        guard let stream else { return }
        let config = Self.streamConfiguration(width: captureWidth, height: captureHeight,
                                              fps: streamFps, capturePointer: !receiverDrawsPointer)
        guard config.width > 0, config.height > 0 else { return }
        stream.updateConfiguration(config) { error in
            if let error {
                Log.warning(.capture, "Could not change \(what): \(error.localizedDescription)")
            }
        }
    }

    // ── Pointer drawn by the receiver (docs/SMOOTHNESS.md, step 1) ──────────

    /// Main thread. RECEIVER_CAPS said whether the receiver draws the pointer:
    /// then capture leaves it out and PointerMonitor sends shape and position.
    private func setReceiverDrawsPointer(_ draws: Bool) {
        if draws {
            // Every announcement starts afresh (it also comes after a
            // reconnect), so the receiver gets the current shape and position
            startPointerMonitor()
        } else {
            pointerMonitor?.stop()
            pointerMonitor = nil
        }
        guard draws != receiverDrawsPointer else { return }
        receiverDrawsPointer = draws
        Log.info(.input, draws ? "The receiver draws the pointer: captured without it"
                               : "Pointer captured in the video")
        updateStreamConfiguration(what: "the pointer capture")
    }

    /// Main thread
    private func startPointerMonitor() {
        pointerMonitor?.stop()
        let monitor = PointerMonitor(displayID: capturedDisplayID, streamWidth: Int(sender.streamWidth),
                                     echo: pointerEcho)
        monitor.onShape = { [weak self] shape in self?.sender.sendCursorShape(shape) }
        monitor.onPosition = { [weak self] position in self?.sender.sendCursorPosition(position) }
        monitor.start()
        pointerMonitor = monitor
    }

    // ── Power (Phase 17) ────────────────────────────────────────────────────

    /// Main thread only. Pause the preview while streaming unless asked for.
    private func updatePreviewGate(streaming: Bool? = nil) {
        let paused = (streaming ?? sender.state.isStreaming) && !previewWhileStreaming
        if previewPaused != paused { previewPaused = paused }
        if paused { capturedFrame = nil }
        captureQueue.async { [weak self] in self?.previewEnabledOnCaptureQueue = !paused }
    }

    /// Main thread only. App Nap would lower our priority and coalesce timers
    /// when the window is hidden — exactly while the user works on the other
    /// display. Idle system sleep stays allowed (forwarded input counts as activity).
    private func beginStreamingActivity() {
        guard streamingActivity == nil else { return }
        streamingActivity = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep,
            reason: "Streaming to an external display")
    }

    private func endStreamingActivity() {
        if let activity = streamingActivity {
            ProcessInfo.processInfo.endActivity(activity)
            streamingActivity = nil
        }
    }

    // ── Diagnostics (Phase 16) ──────────────────────────────────────────────

    /// Once per second: refresh the UI statistics and tell the receiver how the
    /// sender is doing (its overlay shows capture/encode FPS and Mac CPU).
    /// Main thread only
    private func startDiagnosticsTimer() {
        diagnosticsTimer?.cancel()
        _ = processMetrics.sample()  // CPU baseline
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in self?.refreshDiagnostics() }
        timer.resume()
        diagnosticsTimer = timer
    }

    /// Main thread only (diagnosticsTimer runs on the main queue)
    private func refreshDiagnostics() {
        let captureStats = statsTracker.currentStats()
        let encStats = encoder?.currentStats() ?? EncoderStats()
        let usage = processMetrics.sample()

        stats = captureStats
        encoderStats = encStats
        networkStats = sender.statsSnapshot()
        processUsage = usage

        // Step 7: an encoder that falls behind 120 FPS at this size streams 60
        if let load = encoder?.loadSecond(), load.behind, streamFps > 60 {
            Log.warning(.encoder, "The encoder cannot keep up with \(streamFps) FPS at \(captureWidth)×\(captureHeight) "
                        + String(format: "(encode calls %.1f ms on average, %.0f%% of them a frame interval or longer; "
                                 + "%.0f%% of frames out three intervals late)",
                                 load.last.avgCallMs, load.last.slowShare * 100, load.last.lateShare * 100)
                        + ": 60 FPS at this size")
            encoderTooSlowAt.insert("\(captureWidth)x\(captureHeight)")
            updateFrameRate()
        }

        guard sender.state.isStreaming else { return }
        var payload = SenderStatsPayload()
        payload.captureFps100 = UInt32(max(captureStats.fps, 0) * 100)
        payload.encodeFps100 = UInt32(max(encStats.encodedFps, 0) * 100)
        payload.cpuPercent100 = UInt32(max(usage.cpuPercent, 0) * 100)
        payload.memoryMB = UInt32(max(usage.memoryMB, 0))
        payload.encoderKbps = UInt32(max(encStats.outputBitrateMbps, 0) * 1000)
        payload.targetKbps = UInt32(max(encStats.targetBitrateMbps, 0) * 1000)
        payload.flags = encStats.isHardwareAccelerated ? SenderStatsPayload.flagHardwareEncoder : 0
        payload.pacingSpreadUs = UInt32(max(networkStats.pacingSpreadUs, 0))
        sender.sendSenderStats(payload)
    }

    // ── Capture Auto-Restart (Phase 15) ─────────────────────────────────────

    /// ScreenCaptureKit stopped on its own (display removed, virtual display
    /// gone, system interruption). Restart with backoff; keep the receiver connected.
    @MainActor
    private func handleCaptureStopped(_ failedStream: SCStream, error: Error) {
        guard failedStream === stream else { return }  // stale or user-stopped

        if let scError = error as? SCStreamError, scError.code == .userStopped {
            Log.info(.capture, "Stopped by user from system UI")
            stopCapture()
            errorMessage = "Capture stopped from the system menu"
            return
        }

        stream = nil
        captureRestartAttempts += 1
        let delay = min(pow(2.0, Double(captureRestartAttempts - 1)), 10.0)
        errorMessage = "Capture interrupted — restarting in \(Int(delay))s…"
        Log.warning(.capture, "Restart attempt \(captureRestartAttempts) in \(delay)s")

        captureRestartTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self = self, !Task.isCancelled else { return }
            await self.restartCapture()
        }
    }

    private func restartCapture() async {
        await refreshDisplays()

        // Virtual display vanished (e.g. WindowServer reset) — recreate it at the same size
        let vdm = virtualDisplayManager
        let vdMissing = await MainActor.run {
            vdm.isActive && !self.availableDisplays.contains { $0.displayID == vdm.virtualDisplayID }
        }
        if vdMissing {
            Log.warning(.capture, "Virtual display missing — recreating")
            let (w, h, hz) = await MainActor.run { (vdm.width, vdm.height, vdm.refreshHz) }
            await MainActor.run {
                vdm.destroyDisplay()
                _ = vdm.createDisplay(width: w, height: h, refreshHz: hz)
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)  // let WindowServer register it
            await refreshDisplays()
        }

        let restarted = await startCapture()
        if !restarted {
            await MainActor.run {
                guard self.captureRestartTask?.isCancelled == false else { return }
                self.captureRestartAttempts += 1
                let delay = min(pow(2.0, Double(self.captureRestartAttempts - 1)), 10.0)
                Log.warning(.capture, "Restart failed — retrying in \(delay)s")
                self.captureRestartTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    guard let self = self, !Task.isCancelled else { return }
                    await self.restartCapture()
                }
            }
        }
    }

    // ── Sleep/Wake Recovery (Phase 15) ──────────────────────────────────────

    private var sleepWakeObservers: [NSObjectProtocol] = []

    /// Observe system sleep/wake to handle recovery
    private func setupSleepWakeObserver() {
        let wakeObs = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            guard let self = self, self.isCapturing else { return }
            Log.info(.app, "System wake detected — forcing keyframe for stream recovery")

            // Force keyframe so receiver can resume decoding immediately
            self.requestKeyframe()
        }

        let sleepObs = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil, queue: .main
        ) { _ in
            Log.info(.app, "System going to sleep")
        }

        sleepWakeObservers = [wakeObs, sleepObs]
    }

    /// Remove sleep/wake observers
    private func removeSleepWakeObserver() {
        for obs in sleepWakeObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        sleepWakeObservers.removeAll()
    }
}

// MARK: - SCStreamOutput (Frame Processing)

extension ScreenCaptureEngine: SCStreamOutput {

    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        // Only process screen frames (not audio)
        guard type == .screen else { return }

        // ── Check frame status ──────────────────────────────────────────────
        guard let attachmentsArray = CMSampleBufferGetSampleAttachmentsArray(
                  sampleBuffer, createIfNecessary: false
              ) as? [[String: Any]],
              let attachments = attachmentsArray.first,
              let statusRawValue = attachments[SCStreamFrameInfo.status.rawValue] as? Int,
              let status = SCFrameStatus(rawValue: statusRawValue)
        else {
            return
        }

        // Only process complete frames
        switch status {
        case .complete:
            break // Process below
        case .idle:
            return // Screen unchanged — no new content
        case .blank, .suspended, .stopped:
            return
        case .started:
            Log.debug(.capture, "Stream started")
            return
        @unknown default:
            return
        }

        // ── Extract CVPixelBuffer ───────────────────────────────────────────
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return
        }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)

        // ── Record timing ───────────────────────────────────────────────────
        // displayTime = when this frame was on screen (mach absolute time)
        let nowUs = HostClock.nowUs()
        var captureUs = nowUs
        if let displayTicks = (attachments[SCStreamFrameInfo.displayTime.rawValue] as? NSNumber)?.uint64Value,
           displayTicks > 0 {
            captureUs = min(HostClock.microseconds(fromMachTicks: displayTicks), nowUs)
        }
        let captureTime = CACurrentMediaTime()
        statsTracker.recordFrame(time: captureTime, width: width, height: height,
                                 captureLatencyMs: Double(nowUs - captureUs) / 1000)
        frameCounter += 1

        // ── Feed ALL frames to encoder (GPU→GPU, fast) ──────────────────────
        lastPixelBuffer = pixelBuffer
        encodeFrame(pixelBuffer, pts: CMSampleBufferGetPresentationTimeStamp(sampleBuffer),
                    captureUs: captureUs, captureIsReal: true)

        // ── Throttled, downscaled preview ───────────────────────────────────
        // CGImage creation is a GPU→CPU readback. At full size and 30 FPS that
        // was ~16 MB per frame for a 2560×1600 display; 960 px wide at ≤ 10 FPS
        // is ~2 MB per frame and plenty for a thumbnail.
        guard previewEnabledOnCaptureQueue,
              captureTime - lastPreviewTime >= previewInterval else { return }
        lastPreviewTime = captureTime

        var ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        if ciImage.extent.width > previewMaxWidth {
            let scale = previewMaxWidth / ciImage.extent.width
            ciImage = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        guard let cgImage = ciContext.createCGImage(ciImage, from: ciImage.extent) else {
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self = self, !self.previewPaused else { return }
            self.capturedFrame = cgImage
        }
    }
}

// MARK: - SCStreamDelegate (Error Handling)

extension ScreenCaptureEngine: SCStreamDelegate {

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        Log.error(.capture, "Stream stopped with error: \(error)")
        Task { @MainActor [weak self] in
            self?.handleCaptureStopped(stream, error: error)
        }
    }
}
