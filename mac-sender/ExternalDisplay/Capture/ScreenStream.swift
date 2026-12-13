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
// Its video goes to `target` (the device ID of the PC that shows it now) and,
// since SCREENS.md S4, to every PC that watches it: the bitrate then follows
// the slowest of them within limits (ViewerRates), keyframes are merged
// (KeyframePacer), and a watcher far too slow is reported (onTooSlow). This
// Mac's own screen, while watched, is one too (key and target "mac").
//
// It shows what its display shows now: another resolution (setSize, or System
// Settings → Displays) is captured at that size, and while macOS mirrors the
// display to another one, that one is captured: a mirrored display has no
// picture of its own (ScreenCaptureKit does not even list it).
// Sharp text (ROADMAP R12): it is captured at as many pixels as its PC shows
// of it — its own display drawn as Retina when its PC shows more pixels than
// it has points, and made as small as the PC's pixels — or, light, at one pixel
// a point (the engine decides: ScreenPlan.streamsSharp). Clarity (1.1.3): such a
// picture is captured whole and made smaller on the GPU (FrameScaler, Lanczos),
// crisper than ScreenCaptureKit's own scaling, which did it up to 1.1.2.
// The Dock (1.1.2): macOS brings it to no display that is being captured, so
// while its PC's pointer glides at the Dock's edge and the Dock is elsewhere,
// the capture pauses until the Dock is here (DockPause, EdgeHold.swift).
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
    let requestedSize: (width: Int, height: Int)   // the PC's own
    /// The sizes its own display offers (the Resolution menu); empty: this Mac's own display
    let resolutions: [ScreenSize]
    /// The one the Mac's user chose; nil: requestedSize
    private(set) var chosenSize: ScreenSize?
    private(set) var name: String
    private let sender: StreamSender
    private let virtualDisplay: VirtualDisplayManager?

    /// Its display
    private(set) var displayID: CGDirectDisplayID = 0
    /// The display captured (its own, or the one that is mirrored to), and the stream's size
    private(set) var capturedID: CGDirectDisplayID = 0
    private(set) var width = 0
    private(set) var height = 0
    /// The size ScreenCaptureKit captures at: the stream's, or (clarity, 1.1.3) the whole
    /// Retina picture, which FrameScaler makes as small as the stream
    private var captureSize = ScreenSize(width: 0, height: 0)
    private(set) var isRunning = false
    /// Being made: its display, then its capture
    private(set) var isStarting = false
    /// stop() was called: a start still under way ends without capturing
    private var stopped = false
    /// Its PC's last RECEIVER_CAPS (to make it again after a failure)
    private(set) var lastCaps: ReceiverCapsPayload?
    /// R12: captured at its PC's pixels (sharp) or one pixel a point (light)
    private(set) var sharp = false
    /// The captured display's size in points and its picture in pixels while
    /// it runs (the stream's is `width` × `height`)
    private(set) var shownSize = ScreenSize(width: 0, height: 0)
    private var shownPixels = ScreenSize(width: 0, height: 0)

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
    /// Its own display is listed, its capture not started yet (Mirror: the
    /// engine puts it in the mirror set first). Main thread.
    var beforeCapture: (() -> Void)?

    // ── Pipeline ──
    /// nil while it is not captured: before it starts, and while paused for the Dock
    private var stream: SCStream?
    /// What the running capture shows (the Dock's pause captures it again with it)
    private var captureFilter: SCContentFilter?
    /// One more for every capture started from scratch (and stop): a pause for the
    /// Dock ends only the capture it paused
    private var captureGeneration = 0
    private var dockPause = DockPause()
    private var dockPausedAt = 0.0
    private var encoder: VideoEncoder?
    private(set) var governor: BitrateGovernor
    /// S4: the owner's bitrate and the watchers': what the encoder gets
    let rates: ViewerRates
    /// S4: at most one keyframe per 300 ms while several PCs show it
    private let keyframes = KeyframePacer()
    let injector = InputInjector()
    private let echo = PointerEcho()
    private var pointerMonitor: PointerMonitor?
    let statsTracker = CaptureStatsTracker()

    /// Dedicated queue for its frames — high priority, serial
    private let captureQueue: DispatchQueue

    // ── Capture queue only ──
    /// The whole Retina picture made as small as the stream (Lanczos, on the GPU); nil:
    /// captured at the stream's size
    private var scaler: FrameScaler?
    private var lastPixelBuffer: CVPixelBuffer?
    private var lastEncodedPTS = CMTime.invalid
    private var encodeFps = 60
    /// The engine's preview of this screen (≤ 10 FPS, downscaled); nil: none
    private var previewSink: ((CGImage) -> Void)?
    private var lastPreviewTime: Double = 0
    private static let previewInterval = 0.1
    private static let previewMaxWidth: CGFloat = 960
    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false, .cacheIntermediates: false])

    init(key: String, name: String, target: String, source: Source, size: (width: Int, height: Int),
         preset: QualityPreset, sender: StreamSender, resolutions: [ScreenSize] = [], chosenSize: ScreenSize? = nil) {
        self.key = key
        self.name = name
        self._target = target
        self.source = source
        self.requestedSize = size
        self.resolutions = resolutions
        self.chosenSize = chosenSize
        self.preset = preset
        self.sender = sender
        self.governor = BitrateGovernor(preset: preset)
        self.rates = ViewerRates(preset: preset)
        if case .own = source { virtualDisplay = VirtualDisplayManager() } else { virtualDisplay = nil }
        captureQueue = DispatchQueue(label: "com.externaldisplay.capture.\(key.prefix(8))", qos: .userInteractive)
        super.init()
        // S4: a watcher whose link is far slower than the owner's shows its own screen again
        rates.onTooSlow = { [weak self] viewer in
            guard let self else { return }
            self.sender.watcherTooSlow(deviceId: viewer, screen: self.target)
        }
        // 1.1.2: the Dock comes to a screen only while it is not captured
        injector.onDockGlide = { [weak self] gliding in
            DispatchQueue.main.async { self?.dockGlide(gliding) }
        }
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
                  display.createDisplay(width: wantedSize.width, height: wantedSize.height,
                                        refreshHz: Self.displayRefreshHz(for: preset), identity: identity,
                                        sizes: resolutions, retina: wantsRetina,
                                        retinaSizes: resolutions.filter { ScreenPlan.retina(size: $0, pc: pcPixels) }) else {
                return done(virtualDisplay?.errorMessage ?? "Could not make the screen")
            }
            displayID = display.virtualDisplayID
            display.whenActive { [weak self] listed in
                guard let self, !self.stopped else { return }
                guard listed else { return done("macOS did not list the screen") }
                self.displayRefreshHz = display.refreshHz
                self.beforeCapture?()
                self.startCapture(attempt: 1, done: done)
            }
        case .mac(let id):
            displayID = id
            displayRefreshHz = VirtualDisplayManager.refreshRate(of: id)
            startCapture(attempt: 1, done: done)
        }
    }

    /// Its capture again, on the same display (its windows stay where they
    /// are): after ScreenCaptureKit stopped it by itself — for every capture
    /// while the displays sleep (SCREENS.md S5, measured with
    /// `tools/screens-bench.sh sleep`: none starts again by itself after the
    /// wake). `done(nil)` once it runs again. Main thread.
    func resumeCapture(done whenDone: @escaping (String?) -> Void) {
        guard !stopped, displayID != 0 else { return whenDone("the screen is gone") }
        let old = stream
        stream = nil
        captureGeneration += 1
        dockPause.end()
        isRunning = false
        isStarting = true
        pointerMonitor?.stop()
        pointerMonitor = nil
        Task { try? await old?.stopCapture() }
        startCapture(attempt: 1) { [weak self] error in
            self?.isStarting = false
            whenDone(error)
        }
    }

    // ── What its display shows now ──────────────────────────────────────────

    /// The size its own display should have
    var wantedSize: ScreenSize { chosenSize ?? ScreenSize(width: requestedSize.width, height: requestedSize.height) }

    /// Another resolution for its own display (nil: the PC's own size); its
    /// windows stay on it. The capture follows when macOS says the display
    /// changed (needsCapturingAgain). False: not possible. Main thread.
    @discardableResult
    func setSize(_ size: ScreenSize?) -> Bool {
        guard let display = virtualDisplay, display.isActive, !isMirrored else { return false }
        let before = chosenSize
        chosenSize = size
        guard display.setSize(wantedSize, retina: wantsRetina) else {
            chosenSize = before
            return false
        }
        return true
    }

    // ── Sharp text (ROADMAP R12) ────────────────────────────────────────────

    /// Its PC's screen in pixels (RECEIVER_CAPS), nil: not said (an older receiver)
    var pcPixels: ScreenSize? {
        guard let caps = lastCaps, caps.pixelsWide > 0, caps.pixelsHigh > 0 else { return nil }
        return ScreenSize(width: Int(caps.pixelsWide), height: Int(caps.pixelsHigh))
    }

    /// Its own display drawn as Retina: sharp, and its PC shows more pixels than it has points
    var wantsRetina: Bool { sharp && ScreenPlan.retina(size: wantedSize, pc: pcPixels) }

    /// Sharp or light from now on. True when its own display switches to
    /// Retina or back: macOS then reports the change, and the engine captures
    /// it again (displaysChanged).
    @discardableResult
    func setSharp(_ on: Bool) -> Bool {
        guard on != sharp else { return false }
        let retinaBefore = wantsRetina
        sharp = on
        return applyRetina(before: retinaBefore)
    }

    /// Its own display as sharp asks (Retina or not), whatever System Settings
    /// chose: the size is its user's to choose, Retina the app's. True when it
    /// switched (macOS reports that change; it is captured then).
    func keepRetina() -> Bool {
        guard isRunning, let display = virtualDisplay, display.isActive, !isMirrored,
              let mode = CGDisplayCopyDisplayMode(displayID),
              DisplayModeChoice.Facts(mode).isRetina != wantsRetina else { return false }
        let pixelsBefore = VirtualDisplayManager.pixelSize(of: displayID)
        display.setSize(wantedSize, retina: wantsRetina)
        return VirtualDisplayManager.pixelSize(of: displayID) != pixelsBefore
    }

    /// Its own display to Retina or back when that changed (sharp, its PC's pixels)
    private func applyRetina(before: Bool) -> Bool {
        guard wantsRetina != before, let display = virtualDisplay, display.isActive, !isMirrored else { return false }
        let pixelsBefore = VirtualDisplayManager.pixelSize(of: displayID)
        display.setSize(wantedSize, retina: wantsRetina)
        return VirtualDisplayManager.pixelSize(of: displayID) != pixelsBefore
    }

    /// The size it streams at for the display it shows now: as many of that
    /// display's pixels as its PC shows (sharp), or one pixel a point (light)
    func captureSize(of id: CGDirectDisplayID) -> ScreenSize {
        let points = Self.pointSize(of: id)
        let pixels = VirtualDisplayManager.pixelSize(of: id) ?? points
        return ScreenPlan.streamSize(points: points, pixels: pixels, pc: pcPixels, sharp: sharp)
    }

    /// The size it would stream at, sharp or light, as its display will be
    /// then (its own: Retina when sharp asks for it): the engine weighs them
    /// for all screens (ScreenPlan.streamsSharp)
    func plannedStreamSize(sharp: Bool) -> ScreenSize {
        var id = displayID == 0 ? 0 : Self.shown(on: displayID)
        if id == 0, case .mac(let mac) = source { id = mac }
        var points = wantedSize
        var pixels: ScreenSize
        if id != 0, CGDisplayIsOnline(id) != 0 {
            points = Self.pointSize(of: id)
            if id == displayID, case .own = source {
                pixels = ScreenPlan.plannedPixels(points: points, pc: pcPixels, sharp: sharp)
            } else {
                pixels = VirtualDisplayManager.pixelSize(of: id) ?? points   // another display: as it is
            }
        } else if case .own = source {
            pixels = ScreenPlan.plannedPixels(points: points, pc: pcPixels, sharp: sharp)
        } else {
            pixels = points
        }
        return ScreenPlan.streamSize(points: points, pixels: pixels, pc: pcPixels, sharp: sharp)
    }

    /// The Mac's user chose this size in System Settings: as if chosen here
    func sizeChosenElsewhere(_ size: ScreenSize) {
        chosenSize = size == ScreenSize(width: requestedSize.width, height: requestedSize.height) ? nil : size
    }

    /// It mirrors another display (Mirror, System Settings): not a place of its own then
    var isMirrored: Bool { displayID != 0 && CGDisplayMirrorsDisplay(displayID) != kCGNullDirectDisplay }

    /// The display whose picture a display shows: itself, or the one macOS mirrors it to
    static func shown(on id: CGDirectDisplayID) -> CGDirectDisplayID {
        let primary = CGDisplayMirrorsDisplay(id)
        return primary == kCGNullDirectDisplay ? id : primary
    }

    /// A display's size in points, even numbers (4:2:0 video)
    static func pointSize(of id: CGDirectDisplayID) -> ScreenSize {
        let bounds = CGDisplayBounds(id)
        return ScreenSize(width: Int(bounds.width) & ~1, height: Int(bounds.height) & ~1)
    }

    /// Its display has another size now (or another picture: Retina, R12), is
    /// mirrored or no longer, or its PC another screen: the capture that runs
    /// shows something else
    var needsCapturingAgain: Bool {
        guard isRunning, !stopped, displayID != 0, CGDisplayIsOnline(displayID) != 0 else { return false }
        let id = Self.shown(on: displayID)
        let size = captureSize(of: id)
        guard size.width > 0, size.height > 0 else { return false }
        // Another resolution or Retina or not, even when the stream keeps its size (the PC's pixels):
        // captured afresh, so that its numbers and the window say what it shows
        let points = Self.pointSize(of: id), pixels = VirtualDisplayManager.pixelSize(of: id) ?? points
        return id != capturedID || size != ScreenSize(width: width, height: height)
            || points != shownSize || pixels != shownPixels
    }

    /// ScreenCaptureKit lists a new display a little after macOS: a few tries
    private func startCapture(attempt: Int, done: @escaping (String?) -> Void) {
        Task { [weak self] in
            guard let self else { return }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                let id = Self.shown(on: self.displayID)
                guard let display = content.displays.first(where: { $0.displayID == id }) else {
                    guard attempt < 15 else {
                        await MainActor.run { done("ScreenCaptureKit does not list the screen") }
                        return
                    }
                    try? await Task.sleep(nanoseconds: 200_000_000)
                    await MainActor.run { self.startCapture(attempt: attempt + 1, done: done) }
                    return
                }
                // Everything on it, this app's windows too: one left out would still take the
                // clicks of a PC that shows this Mac's screen, without being seen there
                let filter = SCContentFilter(display: display, excludingWindows: [])
                let (fps, pointer) = await MainActor.run { (self.fps, !self.receiverDrawsPointer) }
                // Its size in points (macOS's word: ScreenCaptureKit's list is a moment behind after a
                // change); captured at as many pixels as its PC shows (R12), or one pixel a point
                let listed = ScreenSize(width: display.width & ~1, height: display.height & ~1)
                let measured = Self.pointSize(of: id)
                let points = measured.width > 0 && measured.height > 0 ? measured : listed
                let pixels = VirtualDisplayManager.pixelSize(of: id) ?? points
                let (size, sharp) = await MainActor.run {
                    (ScreenPlan.streamSize(points: points, pixels: pixels, pc: self.pcPixels, sharp: self.sharp), self.sharp)
                }
                // Sharp, a picture with more pixels than the stream: captured whole and made smaller
                // here (FrameScaler: crisper than ScreenCaptureKit's own scaling). Light streams keep
                // ScreenCaptureKit's: they are light to save time and power (120 FPS, Battery Saver).
                let scaler = Self.scalesItself && sharp ? FrameScaler(source: pixels, size: size) : nil
                let capture = scaler?.source ?? size
                let config = Self.streamConfiguration(width: capture.width, height: capture.height,
                                                      fps: fps, capturePointer: pointer)
                let stream = SCStream(filter: filter, configuration: config, delegate: self)
                try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: self.captureQueue)
                self.handOver(scaler)
                try await stream.startCapture()
                await MainActor.run {
                    guard !self.stopped else {   // its PC left while it started
                        Task { try? await stream.stopCapture() }
                        return
                    }
                    self.stream = stream
                    self.captureFilter = filter
                    self.captureGeneration += 1
                    self.dockPause.end()
                    if self.capturedID != id { self.displayRefreshHz = VirtualDisplayManager.refreshRate(of: id) }
                    self.capturedID = id
                    self.width = size.width
                    self.height = size.height
                    self.captureSize = capture
                    self.shownSize = points
                    self.shownPixels = VirtualDisplayManager.pixelSize(of: id) ?? points
                    self.statsTracker.reset()
                    self.startEncoder()
                    self.injector.displayID = id
                    self.injector.displayWidth = CGFloat(points.width)   // points: the PC sends 0…1 across it
                    self.injector.displayHeight = CGFloat(points.height)
                    let bounds = CGDisplayBounds(id)
                    self.injector.displayOriginX = bounds.origin.x
                    self.injector.displayOriginY = bounds.origin.y
                    self.injector.echo = self.echo
                    if self.receiverDrawsPointer { self.startPointerMonitor() }
                    self.isRunning = true
                    let mode = CGDisplayCopyDisplayMode(id).map { DisplayModeChoice.Facts($0).text } ?? "?"
                    Log.info(.capture, "Screen of '\(self.name)' started: \(size.width)×\(size.height) @ \(fps) FPS "
                             + (self.sharp ? "sharp" : "light")
                             + (scaler.map { ", made smaller from \($0.source.width)×\($0.source.height) on the GPU" } ?? "")
                             + " (display \(id)"
                             + "\(id == self.displayID ? "" : ", which \(self.displayID) mirrors"), \(mode))")
                    done(nil)
                }
            } catch {
                await MainActor.run { done("Capture failed: \(error.localizedDescription)") }
            }
        }
    }

    /// The scaler of the capture about to start, to the capture queue before its first
    /// frame (the queue keeps the order)
    private func handOver(_ scaler: FrameScaler?) {
        captureQueue.async { [weak self] in self?.scaler = scaler }
    }

    /// Clarity (1.1.3): a picture with more pixels than its stream is made smaller by
    /// FrameScaler. EXDP_SCK_SCALING=1 leaves it to ScreenCaptureKit, as up to 1.1.2
    /// (`screens-bench clarity` compares the two).
    static let scalesItself = ProcessInfo.processInfo.environment["EXDP_SCK_SCALING"] != "1"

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

    /// Refresh rate for a virtual display: 120 Hz, also for a stream at 60 FPS —
    /// a change waits for half as long before it is drawn and captured
    /// (ROADMAP R12, `screens-bench.sh sharpness latency` on an M2: 13–14 ms
    /// from a change to its captured frame at 120 Hz, 21–23 ms at 60 Hz).
    /// Battery Saver: 60 Hz (macOS draws the screen half as often).
    static func displayRefreshHz(for preset: QualityPreset) -> Double {
        preset == .batterySaver ? 60 : 120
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
            // Adaptive bitrate within the preset (step 6), from its own channel's numbers;
            // S4: with the watchers' through ViewerRates
            let governor = BitrateGovernor(preset: preset)
            rates.onBitrate = { [weak enc] in enc?.updateBitrate($0) }
            governor.onBitrateChange = { [weak self] in self?.rates.setOwnerTarget($0) }
            rates.setOwnerTarget(preset.startBitrateBps)   // a new encoder starts afresh, watchers counted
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

    /// Its PC has another name on this Mac now
    func rename(_ newName: String) { name = newName }

    /// RECEIVER_CAPS: where the pointer is drawn, the refresh rate of the PC's
    /// screen, its pixels (R12: its own display Retina or not; a new capture
    /// size is the engine's to apply)
    func apply(_ caps: ReceiverCapsPayload) {
        let retinaBefore = wantsRetina
        lastCaps = caps
        receiverRefreshHz = caps.refreshHz
        setReceiverDrawsPointer(caps.flags & ReceiverCapsPayload.localCursor != 0)
        _ = applyRetina(before: retinaBefore)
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
        rates.apply(newPreset)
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
        let monitor = PointerMonitor(displayID: capturedID == 0 ? displayID : capturedID, streamWidth: width, echo: echo)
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
        guard let stream, captureSize.width > 0, captureSize.height > 0 else { return }
        let config = Self.streamConfiguration(width: captureSize.width, height: captureSize.height, fps: fps,
                                              capturePointer: !receiverDrawsPointer)
        stream.updateConfiguration(config) { error in
            if let error { Log.warning(.capture, "Could not change \(what): \(error.localizedDescription)") }
        }
    }

    // ── Keyframes (Phase 15) ────────────────────────────────────────────────

    /// Force an IDR frame now: at most one per 100 ms, per 300 ms while several
    /// PCs show the screen (S4); one asked for sooner comes then. The last
    /// captured frame is re-encoded so the receiver recovers even when the
    /// screen is static (no new frames). Any thread.
    func requestKeyframe() {
        captureQueue.async { [weak self] in
            guard let self, let wait = self.keyframes.request(now: CACurrentMediaTime()) else { return }
            guard wait > 0 else { return self.makeKeyframe() }
            self.captureQueue.asyncAfter(deadline: .now() + wait) { [weak self] in
                guard let self else { return }
                self.keyframes.made(now: CACurrentMediaTime())
                self.makeKeyframe()
            }
        }
    }

    /// Capture queue
    private func makeKeyframe() {
        guard let encoder else { return }
        encoder.forceKeyframe()
        if let pixelBuffer = lastPixelBuffer {
            // Old content: its real capture time would count the idle period as latency
            encodeFrame(pixelBuffer, pts: CMClockGetTime(CMClockGetHostTimeClock()),
                        captureUs: HostClock.nowUs(), captureIsReal: false)
        }
    }

    // ── The PCs that show it (SCREENS.md S4) ────────────────────────────────

    /// Who shows it now: its own PC or not, and the PCs that watch it. Network queue.
    func setViewers(ownerShows: Bool, watchers: [String]) {
        let before = Set(rates.watcherIds)
        rates.setViewers(ownerShows: ownerShows, watchers: watchers)
        keyframes.interval = WatchPolicy.keyframeInterval(viewers: (ownerShows ? 1 : 0) + watchers.count)
        guard !Set(watchers).subtracting(before).isEmpty else { return }
        DispatchQueue.main.async { [weak self] in   // a new watcher gets the pointer's image at once
            guard let self, self.isRunning, self.receiverDrawsPointer else { return }
            self.startPointerMonitor()
        }
    }

    /// RATE_FEEDBACK from a PC that shows it: its own PC steers the governor,
    /// a watcher its own share (ViewerRates). Network queue.
    func rateFeedback(from viewer: String, _ feedback: RateFeedbackPayload) {
        if viewer == target {
            governor.onRateFeedback(feedback)
        } else {
            rates.feedback(from: viewer, feedback, encoderBps: governor.encoderOutputBps())
        }
    }

    /// QUALITY_REPORT: only its own PC's steers the bitrate (watchers send RATE_FEEDBACK)
    func qualityReport(from viewer: String, _ report: QualityReportPayload) {
        if viewer == target { governor.onQualityReport(report) }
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

    // ── The Dock (1.1.2) ────────────────────────────────────────────────────

    /// Its PC's pointer rested at the Dock's edge (true: it waits just inside
    /// it until openDockGate) or its glide is over (InputInjector)
    private func dockGlide(_ gliding: Bool) {
        if !gliding {
            if dockPause.glideEnded() { captureAgainAfterDock(captureGeneration) }
            return
        }
        // Its own place only: a mirrored display shows another one's picture
        guard isRunning, !stopped, let running = stream, capturedID == displayID else { return injector.openDockGate() }
        let dockOn = DockPlace.display()
        let fullScreen = dockOn.map { $0 != displayID && DockPlace.showsFullScreen($0) } ?? false
        if fullScreen {
            Log.every(60, key: "dock-full-screen", .info, .capture, "An app is full screen on the display the Dock is on: "
                      + "macOS keeps the Dock there (it comes to a PC's screen once that display shows a desktop)")
        }
        guard dockPause.glideStarted(on: displayID, dockOn: dockOn, spansDisplays: DockPlace.spansDisplays,
                                     heldByFullScreen: fullScreen, now: CACurrentMediaTime()) else {
            return injector.openDockGate()
        }
        stream = nil
        dockPausedAt = CACurrentMediaTime()
        let generation = captureGeneration
        let injector = self.injector
        Task { [weak self] in
            try? await running.stopCapture()
            injector.openDockGate()   // stopped: the pointer goes onto the edge now
            guard let self else { return }
            await MainActor.run {
                guard generation == self.captureGeneration else { return }
                self.dockPause.pointerOnEdge(now: CACurrentMediaTime())
            }
        }
        Log.every(30, key: "dock-pause-\(key)", .info, .capture, "Screen of '\(name)': its capture pauses while the "
                  + "pointer reaches the Dock's edge (macOS brings the Dock to no screen that is being captured)")
        waitForDock(generation)
    }

    /// Paused: captures again a moment after the pointer reached the edge, or
    /// once the Dock is here; then watches whether it came
    private func waitForDock(_ generation: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
            guard let self, generation == self.captureGeneration, self.dockPause.since != nil else { return }
            guard self.dockPause.tick(on: self.displayID, dockOn: DockPlace.display(), now: CACurrentMediaTime()) else {
                return self.waitForDock(generation)
            }
            self.captureAgainAfterDock(generation)
            self.watchDock(generation)
        }
    }

    private func watchDock(_ generation: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, generation == self.captureGeneration else { return }
            switch self.dockPause.watch(on: self.displayID, dockOn: DockPlace.display(), now: CACurrentMediaTime()) {
            case .waiting:
                self.watchDock(generation)
            case .failed:
                Log.info(.capture, "Screen of '\(self.name)': the Dock did not come; the picture does not pause for it "
                         + "for a minute")
            case .came, .idle:
                break
            }
        }
    }

    /// The same capture again after the pause (its filter, size, encoder: the
    /// PC's next frame follows on from its last one)
    private func captureAgainAfterDock(_ generation: Int) {
        guard !stopped, isRunning, stream == nil, generation == captureGeneration, let filter = captureFilter else { return }
        let config = Self.streamConfiguration(width: captureSize.width, height: captureSize.height, fps: fps,
                                              capturePointer: !receiverDrawsPointer)
        let next = SCStream(filter: filter, configuration: config, delegate: self)
        do {
            try next.addStreamOutput(self, type: .screen, sampleHandlerQueue: captureQueue)
        } catch {
            return captureFailedAfterDock(error, generation)
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                try await next.startCapture()
                await MainActor.run {
                    guard !self.stopped, self.isRunning, self.stream == nil, generation == self.captureGeneration else {
                        Task { try? await next.stopCapture() }
                        return
                    }
                    self.stream = next
                    let still = Int((CACurrentMediaTime() - self.dockPausedAt) * 1000)
                    Log.every(30, key: "dock-resume-\(self.key)", .info, .capture, "Screen of '\(self.name)': captured "
                              + "again after the Dock's pause (\(still) ms without new frames)")
                }
            } catch {
                await MainActor.run { self.captureFailedAfterDock(error, generation) }
            }
        }
    }

    /// As when a capture stops by itself: the engine starts it again
    private func captureFailedAfterDock(_ error: Error, _ generation: Int) {
        guard !stopped, isRunning, stream == nil, generation == captureGeneration else { return }
        Log.warning(.capture, "Screen of '\(name)': its capture did not start again after the Dock "
                    + "(\(error.localizedDescription))")
        isRunning = false
        onStopped?(self, error)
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
        captureGeneration += 1
        dockPause.end()
        pointerMonitor?.stop()
        pointerMonitor = nil
        encoder?.stop()
        encoder = nil
        captureQueue.async { [weak self] in
            self?.lastPixelBuffer = nil
            self?.previewSink = nil
            self?.scaler = nil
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
        guard status == .complete, var pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        // The whole Retina picture made as small as the stream (a frame from before a change
        // of size goes on as it is, as before)
        if let scaler, scaler.takes(pixelBuffer) {
            guard let scaled = scaler.scale(pixelBuffer) else { return }
            pixelBuffer = scaled
        }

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
