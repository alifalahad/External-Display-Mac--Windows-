// =============================================================================
// ScreenCaptureEngine.swift — Sharing: a screen for each PC, and the window's numbers
// =============================================================================
// Since SCREENS.md S2 the engine does not capture one display itself: it
// makes a ScreenStream for each PC that gets a screen (StreamSender decides
// who does) and feeds the window:
//   - "Start" shares this Mac: the listener runs, PCs connect and pair;
//   - a screen for each PC (the default), up to ScreenPlan.maxScreens: a
//     virtual display made for that PC at its size (ScreenPlan.size), or this
//     Mac's own display for a PC set to show it (Paired PCs). It goes when
//     the PC leaves for good; its windows come back to this Mac's screen;
//   - one PC at a time (as before S2): one shared virtual display, at the size
//     of the PC it was made for, shown on whichever PC shows the display
//     (DEVICES.md D4);
//   - all screens share the encoder: they stream at the frame rate
//     ScreenPlan allows together, at most what each PC's screen and the
//     preset allow (FrameRate.choose, docs/SMOOTHNESS.md step 7);
//   - input and clipboard: from and to the PC that controls the Mac; when
//     control moves (SCREENS.md S3), what the old PC held is let go and the
//     pointer and keyboard focus go to the new PC's screen (ControlHandover);
//   - watching (SCREENS.md S4): a PC may show another PC's screen or this
//     Mac's own; each screen's frames go to every PC that shows it, its
//     bitrate follows the slowest within limits (ScreenStream, ViewerRates).
//     This Mac's own screen is a stream of its own while someone watches it;
//   - the hub (SCREENS.md S5): every screen with its PC's numbers for the
//     window, the Mac's user's actions on a screen (stop it, give its PC the
//     mouse and keyboard, move the front window there), and the Mac kept
//     awake while PCs are connected (KeepAwake);
//   - two monitors on one PC (SCREENS.md S6): its second monitor's connection
//     gets a screen of its own (key "device#2"), placed beside its first as the
//     PC's monitors are (arrangeSecondScreen);
//   - Extend or Mirror (mirrorsMac): each PC an extra screen, or every PC this
//     Mac's own screen;
//   - resolutions: a PC's screen offers several (ScreenPlan.resolutions). One
//     chosen here or in System Settings → Displays applies at once, and the
//     captures follow whatever macOS does to the displays (displaysChanged).
// UI statistics are pulled once per second (diagnosticsTimer), never pushed per frame.
// =============================================================================

import Foundation
import ScreenCaptureKit
import CoreMedia
import Combine
import AppKit

/// One screen, as the window lists it
struct ScreenInfo: Equatable, Identifiable {
    let id: String              // the PC's device ID, or "shared"
    var name: String            // the PC it shows on now
    var width: Int
    var height: Int
    var fps: Int
    var showsMac: Bool          // this Mac's own screen
    var controls: Bool          // its PC's mouse and keyboard reach the Mac
    var away = false            // its PC has control but lost its connection (S3: kept for it)
    var watchers: [String] = [] // S4: the PCs that watch it
    var pcShows: String?        // S4: its PC shows another screen now ("‘PC A’'s", "this Mac's")
    var delayMs: Double?        // S5: its PC's delay, capture → on its screen (nil: not measured)
    var rttMs: Double?          // S5: its PC's round trip
    var lossPercent: Double?    // S5: its PC's packet loss
    var mayControl = false      // S5: its PC may have the mouse and keyboard (Give …)
    var resolutions: [ScreenSize] = []   // the sizes it offers (none: this Mac's own screen)
    var automatic = ScreenSize(width: 0, height: 0)   // its PC's own size
    var chosen: ScreenSize?     // the one the Mac's user chose (nil: automatic)
    var mirrored = false        // System Settings mirrors it to another display now
    var running: Bool
    var encodedFps: Double
    var mbps: Double
}

final class ScreenCaptureEngine: NSObject, ObservableObject {

    // ── Published state (read on main thread) ───────────────────────────────

    @Published var capturedFrame: CGImage?
    @Published var stats = CaptureStats()            // the screen previewed
    @Published var encoderStats = EncoderStats()     // the screen previewed
    @Published var networkStats = NetworkStats()
    @Published var processUsage = ProcessUsage()
    @Published private(set) var screens: [ScreenInfo] = []

    /// Live preview while streaming. Off by default (Phase 17): the picture is
    /// on the Windows display anyway, and every preview is a GPU→CPU readback.
    @Published var previewWhileStreaming = false {
        didSet { updatePreview() }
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

    /// SCREENS.md S2: a screen for each PC (true), or one PC at a time as
    /// before. A change restarts sharing: the PCs connect again by themselves.
    @Published var screenForEachPC = UserDefaults.standard.object(forKey: "screenForEachPC") as? Bool ?? true {
        didSet {
            guard screenForEachPC != oldValue else { return }
            UserDefaults.standard.set(screenForEachPC, forKey: "screenForEachPC")
            Log.info(.app, screenForEachPC ? "A screen for each PC" : "One PC at a time")
            restartSharing()
        }
    }

    /// Mirror (true): every PC shows this Mac's own screen. Extend (false): a
    /// screen of its own, except the PCs set to show this Mac's (Paired PCs).
    /// Applies at once; the PCs stay connected.
    @Published var mirrorsMac = UserDefaults.standard.bool(forKey: "mirrorsMac") {
        didSet {
            guard mirrorsMac != oldValue else { return }
            UserDefaults.standard.set(mirrorsMac, forKey: "mirrorsMac")
            Log.info(.app, mirrorsMac ? "Mirror: every PC shows this Mac's screen" : "Extend: a screen of its own for each PC")
            sender.setMirrorsMac(mirrorsMac)
        }
    }

    /// SCREENS.md S3: the mouse and keyboard are free after this many minutes
    /// without input from the PC that has them (0: never): F9 on another PC
    /// then takes them without asking
    @Published var controlFreeAfterMinutes = UserDefaults.standard.object(forKey: "controlFreeAfterMinutes") as? Int ?? 2 {
        didSet {
            guard controlFreeAfterMinutes != oldValue else { return }
            UserDefaults.standard.set(controlFreeAfterMinutes, forKey: "controlFreeAfterMinutes")
            sender.setControlFreeAfter(Double(controlFreeAfterMinutes * 60))
            Log.info(.app, controlFreeAfterMinutes > 0
                     ? "The mouse and keyboard are free after \(controlFreeAfterMinutes) min without input"
                     : "The mouse and keyboard are never free by time")
        }
    }

    /// SCREENS.md S5: while a PC is connected the Mac does not go to sleep
    /// when idle (KeepAwake); its own display stays on too while a PC shows
    /// a screen, when that is what the PCs' screens need
    @Published var keepAwakeForPCs = UserDefaults.standard.object(forKey: "keepAwakeForPCs") as? Bool ?? true {
        didSet {
            guard keepAwakeForPCs != oldValue else { return }
            UserDefaults.standard.set(keepAwakeForPCs, forKey: "keepAwakeForPCs")
            Log.info(.app, keepAwakeForPCs ? "Keep the Mac awake for its PCs: on" : "Keep the Mac awake for its PCs: off")
            updateKeepAwake()
        }
    }
    /// S5: what the Mac holds now, and whether it runs on its battery (the window's note)
    @Published private(set) var keepingAwake = KeepAwake.Wanted()
    @Published private(set) var onBattery = KeepAwake.onBattery()

    /// The size of a PC's screen when the PC does not say its own (an app before S2)
    @Published var defaultScreenWidth = UserDefaults.standard.object(forKey: "defaultScreenWidth") as? Int ?? 1920 {
        didSet { saveDefaultSize() }
    }
    @Published var defaultScreenHeight = UserDefaults.standard.object(forKey: "defaultScreenHeight") as? Int ?? 1080 {
        didSet { saveDefaultSize() }
    }

    /// Frames per second streamed now (the screen previewed), and why (step 7, S2)
    @Published private(set) var streamFps = 60
    @Published private(set) var frameRateNote = "60 FPS"
    /// Sharing: the listener runs and PCs get screens
    @Published var isCapturing = false
    @Published var isEncoding = false
    /// This Mac's own displays (not the screens made for PCs): what a PC set to
    /// show this Mac's screen shows (selectedDisplayIndex)
    @Published var availableDisplays: [SCDisplay] = []
    @Published var selectedDisplayIndex: Int = 0 {
        didSet { applyScreenSettings() }
    }
    @Published var errorMessage: String?

    /// Network sender — published so ContentView can observe connection state
    let sender = StreamSender()

    /// Pairing manager — handles secure device authentication
    let pairingManager = PairingManager(directory: AppInstance.dataDirectory)

    /// This Mac's ID and name as PCs see them (DEVICES.md D2)
    let identity: MacIdentity
    /// The password a new PC may pair with (Settings); none: new PCs need the code
    let password: AccessPassword

    override init() {
        identity = MacIdentity(directory: AppInstance.dataDirectory, computerName: AppInstance.computerName)
        password = AccessPassword(directory: AppInstance.dataDirectory, macId: identity.id)
        super.init()
        // Wire pairing manager to sender immediately so it's ready
        // before any connections arrive
        sender.pairingManager = pairingManager
        sender.accessPassword = password
        sender.setIdentity(id: identity.id, name: identity.name)
        // D5: the first start, no PC paired yet: pairing is open until one is,
        // so the first pairing stays as simple as before
        if pairingManager.pairedCount == 0 { sender.openPairingUntilPaired() }
        pairingManager.onDecision = { [weak self] deviceId, approved in
            self?.sender.resolvePairing(deviceId: deviceId, approved: approved)
        }
        wireScreens()
        sender.setControlFreeAfter(Double(controlFreeAfterMinutes * 60))   // S3
        sender.setMirrorsMac(mirrorsMac)
        displayWatch.onChange = { [weak self] in self?.displaysChanged() }

        // ContentView only observes the engine; re-publish nested pairing
        // changes so a request appears the moment a receiver connects.
        pairingCancellable = pairingManager.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
        identityCancellable = identity.objectWillChange.merge(with: password.objectWillChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
        // A PC waits for this Mac's user: the Dock icon bounces once while another app is in front
        attentionCancellable = sender.$unknownAttempt.map { $0?.at }
            .merge(with: pairingManager.$request.map { $0 == nil ? nil : Date() })
            .compactMap { $0 }
            .receive(on: DispatchQueue.main)
            .sink { _ in
                guard NSApp != nil, !NSApp.isActive else { return }
                NSApp.requestUserAttention(.informationalRequest)
            }
        unknownCancellable = sender.$unknownAttempt.compactMap { $0?.name }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] name in self?.notifier.post("‘\(name)’ wants to connect. Open External Display to pair it.") }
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
        stateCancellable = sender.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in self?.updatePreview(streaming: state.isStreaming) }
        controllerCancellable = sender.$controllerDeviceId.combineLatest(sender.$controllerAway)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in DispatchQueue.main.async { self?.publishScreens() } }
        watchersCancellable = sender.$watchers.combineLatest(sender.$connectedDevices)   // S4
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in DispatchQueue.main.async { self?.publishScreens() } }
        // S5: awake while PCs are connected or a screen is kept for one
        awakeCancellable = sender.$connectedDevices.combineLatest(sender.$displayKeptFor)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in DispatchQueue.main.async { self?.updateKeepAwake() } }
        WindowMover.track()   // S5: "the front window" is the one of the app in front before this one
    }

    private var pairingCancellable: AnyCancellable?
    private var identityCancellable: AnyCancellable?
    private var attentionCancellable: AnyCancellable?
    private var unknownCancellable: AnyCancellable?
    private var senderChangeCancellable: AnyCancellable?
    private var noticeCancellable: AnyCancellable?
    private var stateCancellable: AnyCancellable?
    private var controllerCancellable: AnyCancellable?
    private var watchersCancellable: AnyCancellable?
    private var awakeCancellable: AnyCancellable?
    private let keepAwake = KeepAwake()
    private let notifier = ConnectionNotifier()

    // ── Paired PCs (DEVICES.md D6) ──────────────────────────────────────────

    /// What this PC may do: saved, and applied to its connection at once
    func setPermissions(_ permissions: DevicePermissions, for deviceId: String) {
        pairingManager.setPermissions(permissions, for: deviceId)
        sender.permissionsChanged(deviceId: deviceId)
    }

    /// A screen's ⋯ menu: its PC shows this Mac's own screen (a mirror), or a
    /// screen of its own again ("Shows this Mac's screen" in Paired PCs)
    func setMirror(_ on: Bool, for screen: ScreenInfo) {
        let device = ScreenKey.device(of: screen.id)
        guard var permissions = pairingManager.permissions(for: device) else { return }
        permissions.showsMacScreen = on
        setPermissions(permissions, for: device)
        Log.info(.app, "'\(screen.name)' \(on ? "mirrors this Mac's screen" : "shows a screen of its own")")
    }

    /// The name this Mac shows for the PC ("" = its own name again): at once, also while it shows a screen
    func renamePC(_ deviceId: String, to name: String) {
        pairingManager.rename(deviceId: deviceId, to: name)
        for s in streams.values where ScreenKey.device(of: s.target) == deviceId {
            let base = pairingManager.pairedName(for: deviceId) ?? s.name
            s.rename(ScreenKey.label(pairingManager.label(for: deviceId, name: base), key: s.target))
        }
        sender.namesChanged()
        publishScreens()
    }

    /// The password new PCs may pair with. False: it will not do (PasswordPairing.problem). Main thread.
    @discardableResult
    func setPassword(_ text: String) -> Bool {
        guard password.set(text) else { return false }
        sender.passwordChanged()
        return true
    }

    func removePassword() {
        password.remove()
        sender.passwordChanged()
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

    /// The screens, by key: the PC's device ID, or "shared" (main thread)
    private var streams: [String: ScreenStream] = [:]
    /// Device ID → its screen, for the network queue (input, keyframes, reports)
    private var lookup: [String: ScreenStream] = [:]
    private let lookupLock = NSLock()

    private var diagnosticsTimer: DispatchSourceTimer?
    private let processMetrics = ProcessMetrics()
    /// Keeps App Nap from throttling us while the window is hidden (main thread)
    private var streamingActivity: NSObjectProtocol?
    /// Clipboard sync — bidirectional, with the PC that controls the Mac
    private var clipboardSync: ClipboardSync?
    private var sleepWakeObservers: [NSObjectProtocol] = []
    private let displayWatch = DisplayWatch()
    /// The resolutions the Mac's user chose, by screen key (kept between runs)
    private var chosenSizes: [String: ScreenSize] = ScreenCaptureEngine.savedSizes()
    /// Restarts of a screen whose capture stopped by itself, by key
    private var restartAttempts: [String: Int] = [:]
    /// S5: screens whose capture stopped while the displays slept: started again when they wake
    private var asleepScreens: Set<String> = []

    // ── The sender's screens (SCREENS.md S2) ────────────────────────────────

    private func wireScreens() {
        sender.onScreenShow = { [weak self] request in DispatchQueue.main.async { self?.show(request) } }
        sender.onScreenCaps = { [weak self] deviceId, caps in DispatchQueue.main.async { self?.capsChanged(deviceId, caps) } }
        sender.onScreenPause = { deviceId in
            Log.info(.capture, "The PC of screen \(deviceId.prefix(8))… lost its connection: its screen waits for it")
        }
        sender.onScreenRemove = { [weak self] deviceId in DispatchQueue.main.async { self?.remove(deviceId) } }
        // Network queue: straight to the screen (S4: the one the PC shows, its own or another)
        sender.onKeyframeRequest = { [weak self] screen in self?.stream(for: screen)?.requestKeyframe() }
        sender.onQualityReport = { [weak self] screen, from, report in self?.stream(for: screen)?.qualityReport(from: from, report) }
        sender.onRateFeedback = { [weak self] screen, from, feedback in self?.stream(for: screen)?.rateFeedback(from: from, feedback) }
        sender.onInputEvent = { [weak self] screen, event in self?.stream(for: screen)?.injector.processEvent(event) }
        sender.onViewers = { [weak self] screen, ownerShows, watchers in
            self?.stream(for: screen)?.setViewers(ownerShows: ownerShows, watchers: watchers)
        }
        // S4: this Mac's own screen streams while a PC watches it
        sender.onMacScreen = { [weak self] wanted in DispatchQueue.main.async { self?.macScreen(wanted) } }
        sender.onClipboardData = { [weak self] data in
            DispatchQueue.main.async {
                guard self?.shareClipboard == true else { return }   // sharing off: ignore
                self?.clipboardSync?.receiveRemoteClipboard(data)
            }
        }
        // S3: control moved (network queue): what the old PC held is let go at
        // once, before the new PC's input; then the pointer and the focus follow.
        // S4: on the screens they show (the PC in control may watch another one)
        sender.onControlMoved = { [weak self] move in
            guard let self else { return }
            if let from = move.fromScreen { self.stream(for: from)?.injector.releaseAll() }
            guard move.to != nil, let screen = move.toScreen else { return }
            DispatchQueue.main.async { self.controlMoved(to: screen) }
        }
    }

    /// This Mac's own screen, made while a PC watches it (SCREENS.md S4). Main thread.
    private func macScreen(_ wanted: Bool) {
        if wanted {
            guard isCapturing, screenForEachPC, streams[WatchPolicy.macScreenKey] == nil else { return }
            show(ScreenRequest(deviceId: WatchPolicy.macScreenKey, name: "this Mac", caps: nil, showsMacScreen: true,
                               ownScreenAware: true))
        } else {
            remove(WatchPolicy.macScreenKey)
        }
    }

    /// The pointer to the middle of the screen the PC that has control shows
    /// now (S4: its own or another), and the keyboard focus to the front window
    /// there (SCREENS.md S3). Main thread. Nothing while that screen is still
    /// being made (the first PC).
    private func controlMoved(to key: String) {
        guard let screen = stream(for: key), screen.isRunning, screen.displayID != 0 else { return }
        let display = screen.displayID
        ControlHandover.movePointer(toMiddleOf: display)
        DispatchQueue.global(qos: .userInitiated).async {
            if let app = ControlHandover.focusFrontWindow(on: display) {
                Log.info(.input, "Keyboard focus to \(app), the front window on the screen of the PC that has control")
            }
        }
    }

    /// Any thread
    private func stream(for deviceId: String) -> ScreenStream? {
        lookupLock.lock()
        defer { lookupLock.unlock() }
        return lookup[deviceId]
    }

    private func updateLookup() {
        var map: [String: ScreenStream] = [:]
        for s in streams.values { map[s.target] = s }
        lookupLock.lock()
        lookup = map
        lookupLock.unlock()
    }

    private var defaultSize: (width: Int, height: Int) { (defaultScreenWidth, defaultScreenHeight) }

    /// The display a PC set to show this Mac's screen shows
    private var macDisplayID: CGDirectDisplayID {
        selectedDisplayIndex < availableDisplays.count ? availableDisplays[selectedDisplayIndex].displayID : CGMainDisplayID()
    }

    /// A PC gets (or gets back) a screen. Main thread.
    private func show(_ request: ScreenRequest) {
        guard isCapturing else { return }
        let multi = screenForEachPC
        let key = multi ? request.deviceId : "shared"
        let size: (width: Int, height: Int)
        if request.showsMacScreen {
            let bounds = CGDisplayBounds(macDisplayID)
            size = (Int(bounds.width), Int(bounds.height))
        } else if !multi, let shared = streams[key], case .own = shared.source {
            size = shared.requestedSize   // the one screen goes from PC to PC as it is, with its windows
        } else {
            size = ScreenPlan.size(pixelsWide: Int(request.caps?.pixelsWide ?? 0), pixelsHigh: Int(request.caps?.pixelsHigh ?? 0),
                                   scalePercent: Int(request.caps?.scalePercent ?? 0), fallback: defaultSize)
        }
        let source = screenSource(for: request, key: key, size: size)

        if let existing = streams[key] {
            if existing.source == source && existing.requestedSize == size && (existing.isRunning || existing.isStarting) {
                // Its PC is back (D8), or another PC shows the shared screen (D4)
                existing.streamTo(request.deviceId, name: request.name)
                if let caps = request.caps { existing.apply(caps) }
                updateLookup()
                applyFrameRates()
                if existing.isRunning {
                    sender.startStreaming(deviceId: request.deviceId, width: existing.width, height: existing.height,
                                          fps: existing.fps, bitrate: qualityPreset.startBitrateBps)
                }   // else its start sends it when done
                publishScreens()
                return
            }
            existing.stop()   // another size or source: made again
            streams[key] = nil
        }

        // The resolutions it offers, and the one chosen for it (one no longer offered: the PC's own)
        var offered: [ScreenSize] = []
        if case .own = source {
            let automatic = ScreenSize(width: size.width, height: size.height)
            offered = ScreenPlan.resolutions(automatic: automatic, pixelsWide: Int(request.caps?.pixelsWide ?? 0),
                                             pixelsHigh: Int(request.caps?.pixelsHigh ?? 0))
        }
        let stream = ScreenStream(key: key, name: request.name, target: request.deviceId, source: source, size: size,
                                  preset: qualityPreset, sender: sender, resolutions: offered,
                                  chosenSize: chosenSizes[key].flatMap { offered.contains($0) ? $0 : nil })
        if let caps = request.caps { stream.apply(caps) }
        stream.onStopped = { [weak self] s, error in self?.captureStopped(s, error: error) }
        // S6: a PC's two screens share what it holds down (a drag from one to the
        // other), set before this screen takes input
        if let other = streams[ScreenKey.sibling(of: key)] { stream.injector.held = other.injector.held }
        streams[key] = stream
        updateLookup()
        let fps = plannedFps(for: stream)
        Log.info(.capture, "A screen for '\(request.name)': \(size.width)×\(size.height)"
                 + (request.showsMacScreen ? " (this Mac's screen)" : multi ? "" : " (one PC at a time)"))
        stream.start(fps: fps) { [weak self, weak stream] error in
            guard let self, let stream, self.streams[key] === stream else { return }
            if let error {
                Log.error(.capture, "Screen for '\(request.name)': \(error)")
                self.retry(stream, request: request, why: error)
                return
            }
            self.errorMessage = nil
            self.restartAttempts[key] = nil
            self.applyFrameRates()
            self.sender.startStreaming(deviceId: stream.target, width: stream.width, height: stream.height,
                                       fps: stream.fps, bitrate: self.qualityPreset.startBitrateBps)
            stream.requestKeyframe()
            self.updatePreview()
            self.publishScreens()
            self.arrangeSecondScreens()   // S6: a new display may have pushed one aside
            DispatchQueue.main.async {
                self.isEncoding = true
                self.displaysChanged()   // what changed while it started
            }
        }
        publishScreens()
    }

    /// Its own virtual display (identity from its device ID), the shared one,
    /// or this Mac's own display
    private func screenSource(for request: ScreenRequest, key: String, size: (width: Int, height: Int)) -> ScreenStream.Source {
        if request.showsMacScreen { return .mac(macDisplayID) }
        if key == "shared" { return .own(.legacy(width: size.width)) }
        let taken = Set(streams.values.compactMap { s -> UInt32? in
            guard s.key != key, case .own(let identity) = s.source else { return nil }
            return identity.serial
        })
        return .own(VirtualDisplayManager.Identity(name: request.name, product: ScreenPlan.product(width: size.width),
                                                   serial: ScreenPlan.serial(deviceId: request.deviceId, besides: taken)))
    }

    /// RECEIVER_CAPS of a PC that shows a screen: pointer, refresh rate; a new
    /// size (its window went to another monitor) makes its screen again
    private func capsChanged(_ deviceId: String, _ caps: ReceiverCapsPayload) {
        guard let stream = stream(for: deviceId) else { return }
        if screenForEachPC, stream.key == deviceId, case .own = stream.source {
            let size = ScreenPlan.size(pixelsWide: Int(caps.pixelsWide), pixelsHigh: Int(caps.pixelsHigh),
                                       scalePercent: Int(caps.scalePercent), fallback: defaultSize)
            if size != stream.requestedSize {
                Log.info(.capture, "'\(stream.name)' has another screen size now: \(size.width)×\(size.height)")
                show(ScreenRequest(deviceId: deviceId, name: stream.name, caps: caps, showsMacScreen: false,
                                   ownScreenAware: true))
                return
            }
        }
        stream.apply(caps)
        applyFrameRates()
        publishScreens()
        if ScreenKey.monitor(of: deviceId) == 1 { arrangeSecondScreen(of: ScreenKey.device(of: deviceId)) }   // S6: it moved
    }

    /// S6: every PC's second screen beside its first (after a display came:
    /// macOS may have moved the others). Main thread.
    private func arrangeSecondScreens() {
        for key in streams.keys where ScreenKey.monitor(of: key) == 1 { arrangeSecondScreen(of: ScreenKey.device(of: key)) }
    }

    /// Tests (the loopback's real mode): a screen's own display, and what it shows now
    func displayForTests(_ key: String) -> (own: CGDirectDisplayID, captured: CGDirectDisplayID)? {
        guard let s = streams[key], s.displayID != 0 else { return nil }
        return (s.displayID, s.capturedID)
    }

    /// Tests (the loopback's real mode): each running screen's display, by screen key
    func displayBoundsForTests() -> [String: CGRect] {
        var bounds: [String: CGRect] = [:]
        for (key, stream) in streams where stream.displayID != 0 { bounds[key] = CGDisplayBounds(stream.displayID) }
        return bounds
    }

    /// SCREENS.md S6: a PC's second screen beside its first, on the side its
    /// second monitor is (its RECEIVER_CAPS), once both run; when another
    /// display is in the way, the two move as one (ScreenPlan.pairOrigins).
    /// Main thread.
    private func arrangeSecondScreen(of device: String) {
        guard let first = streams[device], let second = streams[ScreenKey.of(device: device, monitor: 1)],
              first.isRunning, second.isRunning, first.displayID != 0, second.displayID != 0,
              let caps = second.lastCaps, caps.side != 0 else { return }
        let firstBounds = CGDisplayBounds(first.displayID), secondBounds = CGDisplayBounds(second.displayID)
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        CGGetActiveDisplayList(32, &ids, &count)
        let others = ids.prefix(Int(count)).filter { $0 != first.displayID && $0 != second.displayID }.map { CGDisplayBounds($0) }
        guard let place = ScreenPlan.pairOrigins(first: firstBounds, second: secondBounds.size, side: caps.side,
                                                 offset: caps.offset, others: others),
              place.first != firstBounds.origin || place.second != secondBounds.origin else { return }
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else { return }
        if place.first != firstBounds.origin {
            CGConfigureDisplayOrigin(config, first.displayID, Int32(place.first.x), Int32(place.first.y))
        }
        CGConfigureDisplayOrigin(config, second.displayID, Int32(place.second.x), Int32(place.second.y))
        let result = CGCompleteDisplayConfiguration(config, .forSession)
        Log.info(.display, "'\(second.name)' placed " + ["", "right of", "left of", "above", "below"][Int(caps.side)]
                 + " '\(first.name)' at \(Int(place.second.x)),\(Int(place.second.y))"
                 + (place.first != firstBounds.origin ? " (both moved past the other displays: '\(first.name)' at "
                    + "\(Int(place.first.x)),\(Int(place.first.y)))" : "")
                 + (result == .success ? "" : " (refused: \(result.rawValue))"))
    }

    /// The PC no longer shows its screen (it left, it was forgotten, its
    /// screen was kept for it in vain): with a screen for each PC, it goes.
    /// The shared screen stays until sharing stops.
    private func remove(_ deviceId: String) {
        guard screenForEachPC, let stream = streams.removeValue(forKey: deviceId) else { return }
        stream.stop()
        updateLookup()
        applyFrameRates()
        updatePreview()
        publishScreens()
        isEncoding = !streams.isEmpty
    }

    /// A screen did not start: made again with backoff, at most `maxStartAttempts`
    /// times; then it goes from the list and the window says why (its PC stays
    /// connected, without a picture)
    private static let maxStartAttempts = 5

    private func retry(_ stream: ScreenStream, request: ScreenRequest, why: String) {
        let key = stream.key
        let attempts = (restartAttempts[key] ?? 0) + 1
        restartAttempts[key] = attempts
        stream.stop()
        guard attempts < Self.maxStartAttempts else {
            streams[key] = nil
            restartAttempts[key] = nil
            updateLookup()
            errorMessage = "No screen for ‘\(request.name)’: \(why)"
            publishScreens()
            return
        }
        let delay = min(pow(2.0, Double(attempts - 1)), 10.0)
        errorMessage = "Screen for ‘\(request.name)’: \(why) — trying again in \(Int(delay)) s"
        publishScreens()
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.isCapturing, self.streams[key] === stream else { return }
            self.streams[key] = nil
            self.show(ScreenRequest(deviceId: stream.target, name: request.name, caps: stream.lastCaps ?? request.caps,
                                    showsMacScreen: request.showsMacScreen, ownScreenAware: request.ownScreenAware))
        }
    }

    /// A screen's capture stopped by itself (display gone, system interruption):
    /// made again with backoff, its PC stays connected
    private func captureStopped(_ stream: ScreenStream, error: Error) {
        if let scError = error as? SCStreamError, scError.code == .userStopped {
            Log.info(.capture, "Stopped by user from system UI")
            stopCapture()
            errorMessage = "Capture stopped from the system menu"
            return
        }
        let key = stream.key
        // S5: the displays went to sleep. ScreenCaptureKit then stops every capture ("no capture
        // source") and starts none again: the screen and its windows stay, and its capture starts
        // again when the displays wake (before S5 the screen was made again, its windows moved to
        // this Mac's screen, and after five failures while the displays slept it was given up)
        if CGDisplayIsAsleep(stream.displayID) != 0 || CGDisplayIsAsleep(CGMainDisplayID()) != 0 {
            Log.info(.capture, "Screen of '\(stream.name)': its capture stopped while the displays sleep; "
                     + "it starts again when they wake")
            asleepScreens.insert(key)
            return
        }
        let attempts = (restartAttempts[key] ?? 0) + 1
        restartAttempts[key] = attempts
        // S5, measured with the app's engine: when one PC's screen goes, macOS may stop another
        // screen's capture too ("no capture source") while its display stays. Its capture is
        // started again at once then (a quarter of a second, not a second: its PC's picture waits)
        let displayThere = CGDisplayIsOnline(stream.displayID) != 0
        let delay = attempts == 1 && displayThere ? 0.25 : min(pow(2.0, Double(attempts - 1)), 10.0)
        errorMessage = "Capture of ‘\(stream.name)’ interrupted — restarting…"
        Log.warning(.capture, "Screen of '\(stream.name)': restart attempt \(attempts) in \(delay)s")
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.isCapturing, self.streams[key] === stream else { return }
            // Its display still there: only its capture again; else the screen is made again
            if CGDisplayIsOnline(stream.displayID) != 0 {
                self.resume(stream)
            } else {
                self.remake(stream)
            }
        }
    }

    /// A screen made again from scratch (its display gone)
    private func remake(_ stream: ScreenStream) {
        stream.stop()
        streams[stream.key] = nil
        var showsMac = false
        if case .mac = stream.source { showsMac = true }
        show(ScreenRequest(deviceId: stream.target, name: stream.name, caps: stream.lastCaps,
                           showsMacScreen: showsMac, ownScreenAware: true))
    }

    /// A screen's capture again on its display (S5); made again if that fails
    private func resume(_ stream: ScreenStream) {
        let key = stream.key
        stream.resumeCapture { [weak self, weak stream] error in
            guard let self, let stream, self.streams[key] === stream else { return }
            if let error {
                Log.warning(.capture, "Screen of '\(stream.name)': capture did not start again (\(error)): made again")
                self.remake(stream)
                return
            }
            Log.info(.capture, "Screen of '\(stream.name)': capturing again")
            self.errorMessage = nil
            self.restartAttempts[key] = nil
            self.applyFrameRates()
            self.sender.startStreaming(deviceId: stream.target, width: stream.width, height: stream.height,
                                       fps: stream.fps, bitrate: self.qualityPreset.startBitrateBps)
            stream.requestKeyframe()
            self.updatePreview()
            self.publishScreens()
            if stream.needsCapturingAgain { self.displaysChanged() }   // it changed again meanwhile
        }
    }

    /// S5: the displays are awake again: the captures that stopped while they slept start again
    private func resumeAsleepScreens() {
        guard isCapturing, !asleepScreens.isEmpty,
              CGDisplayIsAsleep(CGMainDisplayID()) == 0 else { return }
        let keys = asleepScreens
        asleepScreens = []
        for key in keys {
            guard let stream = streams[key] else { continue }
            Log.info(.capture, "The displays are awake: capturing '\(stream.name)' again")
            resume(stream)
        }
    }

    // ── Resolutions, and what System Settings does to the displays ──────────

    private static let sizesKey = "screenSizes"

    private static func savedSizes() -> [String: ScreenSize] {
        guard let data = UserDefaults.standard.data(forKey: sizesKey) else { return [:] }
        return (try? JSONDecoder().decode([String: ScreenSize].self, from: data)) ?? [:]
    }

    private func keepSize(_ size: ScreenSize?, for key: String) {
        guard chosenSizes[key] != size else { return }
        chosenSizes[key] = size
        if let data = try? JSONEncoder().encode(chosenSizes) { UserDefaults.standard.set(data, forKey: Self.sizesKey) }
    }

    /// "Resolution" of a PC's screen: nil = the PC's own size. At once: its
    /// windows stay on it, its PC stays connected. Main thread.
    func setResolution(_ size: ScreenSize?, for screen: ScreenInfo) {
        guard let stream = streams[screen.id] else { return }
        let ok = stream.setSize(size)   // then displaysChanged captures it at that size
        if ok { keepSize(size, for: stream.key) }
        Log.info(.display, "Resolution of '\(stream.name)': \(size?.text ?? "the PC's own")" + (ok ? "" : " (not possible now)"))
        publishScreens()
    }

    /// macOS changed the displays: a resolution (chosen here or in System
    /// Settings → Displays), mirroring on or off, a monitor in or out. Every
    /// screen whose display shows something else now is captured again. Main thread.
    private func displaysChanged() {
        guard isCapturing else { return }
        applyScreenSettings()   // this Mac's own screen may have another size
        for stream in streams.values {
            // A resolution chosen in System Settings: kept, as if chosen here
            if case .own = stream.source, stream.isRunning, !stream.isMirrored, CGDisplayIsInMirrorSet(stream.displayID) == 0,
               let now = VirtualDisplayManager.size(of: stream.displayID), now != stream.wantedSize {
                Log.info(.display, "'\(stream.name)': \(now.text) in System Settings")
                stream.sizeChosenElsewhere(now)
                keepSize(stream.chosenSize, for: stream.key)
            }
            guard stream.needsCapturingAgain else { continue }
            Log.info(.capture, "'\(stream.name)': its display changed"
                     + (stream.isMirrored ? " (System Settings mirrors it)" : "") + ": captured again")
            stream.encoderTooSlow = false   // step 7: another size, another verdict
            resume(stream)
        }
        publishScreens()
    }

    // ── Frame rates: each screen's, and the shared encoder's (S2) ───────────

    /// The frame rate a new screen starts at (with the others)
    private func plannedFps(for stream: ScreenStream) -> Int {
        let sizes = streams.values.map { (width: $0.requestedSize.width, height: $0.requestedSize.height) }
        let budget = ScreenPlan.framesPerSecond(screens: sizes, maxFps: qualityPreset.maxFps) ?? ScreenPlan.lowestFps
        return min(wantedFps(for: stream), budget)
    }

    private func wantedFps(for stream: ScreenStream) -> Int {
        FrameRate.choose(preset: qualityPreset, receiverRefreshHz: stream.receiverRefreshHz,
                         displayRefreshHz: stream.displayRefreshHz, encoderKeepsUp: !stream.encoderTooSlow)
    }

    /// Main thread. Every screen streams at what its PC's screen and the
    /// preset allow, and at most what the shared encoder carries for all
    /// (ScreenPlan); capture and encoder follow without restarting
    private func applyFrameRates() {
        let sizes = streams.values.map { s -> (width: Int, height: Int) in
            s.isRunning ? (s.width, s.height) : s.requestedSize
        }
        let budget = ScreenPlan.framesPerSecond(screens: sizes, maxFps: qualityPreset.maxFps) ?? ScreenPlan.lowestFps
        for s in streams.values { s.setFrameRate(min(wantedFps(for: s), budget)) }
        if let shown = previewedStream() {
            let wanted = wantedFps(for: shown)
            streamFps = shown.fps
            frameRateNote = wanted > budget
                ? "\(budget) FPS (\(streams.count) screens share the encoder)"
                : FrameRate.describe(preset: qualityPreset, receiverRefreshHz: shown.receiverRefreshHz,
                                     displayRefreshHz: shown.displayRefreshHz, encoderKeepsUp: !shown.encoderTooSlow)
        } else {
            streamFps = min(qualityPreset.maxFps, 60)
            frameRateNote = "\(streamFps) FPS"
        }
    }

    // ── Settings ────────────────────────────────────────────────────────────

    /// Main thread. New ceiling for adaptive bitrate; new frame rates without
    /// restarting the streams
    private func applyQualityPreset() {
        let preset = qualityPreset
        Log.info(.quality, "Quality preset: \(preset.rawValue) (\(preset.summary))")
        for s in streams.values { s.setPreset(preset) }
        applyFrameRates()
    }

    /// Refresh rate for a virtual display: 120 Hz for a preset that streams 120 FPS
    static func displayRefreshHz(for preset: QualityPreset) -> Double {
        ScreenStream.displayRefreshHz(for: preset)
    }

    /// Everything a stream is captured with (ScreenStream)
    static func streamConfiguration(width: Int, height: Int, fps: Int, capturePointer: Bool) -> SCStreamConfiguration {
        ScreenStream.streamConfiguration(width: width, height: height, fps: fps, capturePointer: capturePointer)
    }

    private func saveDefaultSize() {
        UserDefaults.standard.set(defaultScreenWidth, forKey: "defaultScreenWidth")
        UserDefaults.standard.set(defaultScreenHeight, forKey: "defaultScreenHeight")
        applyScreenSettings()
    }

    /// Tell the sender how many screens, the size for PCs that say none, and
    /// this Mac's screen's (what the shared encoder must carry)
    private func applyScreenSettings() {
        let bounds = CGDisplayBounds(macDisplayID)
        sender.setScreens(max: screenForEachPC ? ScreenPlan.maxScreens : 1, fallbackSize: defaultSize,
                          macScreenSize: (Int(bounds.width), Int(bounds.height)))
    }

    private func restartSharing() {
        guard isCapturing else { return applyScreenSettings() }
        stopCapture()
        Task { await self.startCapture() }
    }

    // ── Display Discovery ───────────────────────────────────────────────────

    /// This Mac's own displays (for a PC set to show this Mac's screen), and
    /// whether Screen Recording is allowed: the first call asks for it, and
    /// it tries again every 2 seconds until it is.
    func refreshDisplays() async {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            // The screens made for PCs are not this Mac's own displays
            let own = content.displays.filter { CGDisplayVendorNumber($0.displayID) != ScreenPlan.vendor }
            await MainActor.run {
                self.availableDisplays = own
                if self.selectedDisplayIndex >= own.count { self.selectedDisplayIndex = 0 }
                if self.errorMessage == "Permission denied" { self.errorMessage = nil }
            }
        } catch {
            await MainActor.run {
                // Keep availableDisplays empty so UI shows permission state
                self.availableDisplays = []
                self.errorMessage = "Permission denied"
            }
            Log.error(.capture, "Permission error: \(error.localizedDescription)")
            // Auto-retry after 2s so the user doesn't need to click Refresh
            // after granting permission in System Settings
            guard !isCapturing else { return }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !isCapturing else { return }
            await refreshDisplays()
        }
    }

    // ── Start / Stop sharing ────────────────────────────────────────────────

    /// Share this Mac: PCs connect, pair, and get screens
    @discardableResult
    func startCapture() async -> Bool {
        await refreshDisplays()
        let permitted = await MainActor.run { !self.availableDisplays.isEmpty }
        guard permitted else { return false }
        await MainActor.run {
            guard !self.isCapturing else { return }
            self.applyScreenSettings()
            self.isCapturing = true
            self.errorMessage = nil
            self.sender.startListening()
            self.startClipboard()
            self.setupSleepWakeObserver()
            self.startDiagnosticsTimer()
            self.beginStreamingActivity()
            self.applyFrameRates()
            Log.info(.capture, "Sharing started: " + (self.screenForEachPC ? "a screen for each PC" : "one PC at a time")
                     + ", quality \(self.qualityPreset.rawValue)")
        }
        return true
    }

    /// Stop sharing: every PC is disconnected and every screen goes
    func stopCapture() {
        guard isCapturing else { return }
        isCapturing = false
        sender.shutdown()
        for s in streams.values { s.stop() }
        streams = [:]
        restartAttempts = [:]
        asleepScreens = []
        updateLookup()
        clipboardSync?.stop()
        clipboardSync = nil
        removeSleepWakeObserver()
        diagnosticsTimer?.cancel()
        diagnosticsTimer = nil
        endStreamingActivity()
        capturedFrame = nil
        isEncoding = false
        encoderStats = EncoderStats()
        stats = CaptureStats()
        publishScreens()   // and KeepAwake lets go: no PC, not sharing
        Log.info(.capture, "Sharing stopped")
    }

    /// Stop everything
    func stopAll() {
        stopCapture()
    }

    // ── Clipboard ───────────────────────────────────────────────────────────

    private func startClipboard() {
        let clipboard = ClipboardSync()
        clipboard.onClipboardChanged = { [weak self] data in self?.sender.sendClipboardData(data) }
        if shareClipboard { clipboard.start() }
        clipboardSync = clipboard
    }

    // ── Preview and the window's numbers ────────────────────────────────────

    /// The screen the window previews: the one of the PC that controls the Mac, else any
    private func previewedStream() -> ScreenStream? {
        if let id = sender.controllerDeviceId, let s = stream(for: id), streams[s.key] === s { return s }
        return streams.values.sorted { $0.key < $1.key }.first
    }

    /// Main thread only. Paused while streaming unless asked for; one screen at a time.
    private func updatePreview(streaming: Bool? = nil) {
        let paused = (streaming ?? sender.state.isStreaming) && !previewWhileStreaming
        if previewPaused != paused { previewPaused = paused }
        if paused { capturedFrame = nil }
        let shown = paused ? nil : previewedStream()
        for s in streams.values {
            s.setPreview(s === shown ? { [weak self] image in
                DispatchQueue.main.async {
                    guard let self, !self.previewPaused else { return }
                    self.capturedFrame = image
                }
            } : nil)
        }
    }

    private func publishScreens() {
        let controlling = sender.controllerDeviceId
        let watching = sender.watchers
        let connected = sender.connectedDevices
        let numbers = sender.receiverNumbers()   // S5
        let list = streams.values.map { s -> ScreenInfo in
            let es = s.encoderStats()
            var showsMac = false
            if case .mac = s.source { showsMac = true }
            return ScreenInfo(id: s.key, name: s.name, width: s.isRunning ? s.width : s.requestedSize.width,
                              height: s.isRunning ? s.height : s.requestedSize.height, fps: s.fps, showsMac: showsMac,
                              controls: ScreenKey.device(of: s.target) == controlling,   // S6: both of its screens
                              away: ScreenKey.device(of: s.target) == controlling && sender.controllerAway,
                              watchers: watching[s.target] ?? [], pcShows: connected[ScreenKey.device(of: s.target)]?.watching,
                              delayMs: numbers[s.target]?.latencyMs, rttMs: numbers[s.target]?.rttMs,
                              lossPercent: numbers[s.target]?.lossPercent,
                              mayControl: connected[ScreenKey.device(of: s.target)] != nil
                                  && (pairingManager.permissions(for: ScreenKey.device(of: s.target))?.control ?? false),
                              resolutions: s.resolutions,
                              automatic: ScreenSize(width: s.requestedSize.width, height: s.requestedSize.height),
                              chosen: s.chosenSize, mirrored: s.isMirrored,
                              running: s.isRunning, encodedFps: es.encodedFps, mbps: es.outputBitrateMbps)
        }.sorted { ($0.controls ? 0 : 1, $0.id == WatchPolicy.macScreenKey ? 1 : 0, $0.name)
                 < ($1.controls ? 0 : 1, $1.id == WatchPolicy.macScreenKey ? 1 : 0, $1.name) }
        if screens != list { screens = list }
        updateKeepAwake()
    }

    // ── The hub (SCREENS.md S5; main thread) ────────────────────────────────

    /// The Mac awake while PCs are connected (KeepAwake), as the switch says
    private func updateKeepAwake() {
        let wanted = KeepAwake.wanted(enabled: keepAwakeForPCs && isCapturing,
                                      connectedPCs: sender.connectedDevices.count,
                                      keptScreens: sender.displayKeptFor == nil ? 0 : 1,
                                      screensShown: streams.values.filter(\.isRunning).count)
        keepAwake.apply(wanted)
        if keepingAwake != keepAwake.holding { keepingAwake = keepAwake.holding }
    }

    /// "Stop this screen": its PC is disconnected until its user connects
    /// again; this Mac's own screen: the PCs that watch it show their own
    func stopScreen(_ screen: ScreenInfo) {
        if screen.id == WatchPolicy.macScreenKey {
            sender.stopWatchers(of: WatchPolicy.macScreenKey)
        } else if let target = stream(forKey: screen.id)?.target {
            sender.stopScreen(deviceId: ScreenKey.device(of: target))   // S6: the PC, both of its screens
        }
    }

    /// "Give the mouse and keyboard to …"
    func giveControl(to screen: ScreenInfo) {
        guard let target = stream(forKey: screen.id)?.target, target != WatchPolicy.macScreenKey else { return }
        sender.giveControl(to: ScreenKey.device(of: target))
    }

    /// "Move the front window here": the front window of the app you work in, to this screen
    @discardableResult
    func moveFrontWindow(to screen: ScreenInfo) -> WindowMover.Outcome {
        guard let stream = stream(forKey: screen.id), stream.isRunning, stream.displayID != 0 else { return .noWindow }
        let outcome = WindowMover.moveFrontWindow(to: stream.displayID)
        lastWindowMove = WindowMoveNote(screen: screen.name, outcome: outcome, id: (lastWindowMove?.id ?? 0) + 1)
        return outcome
    }

    /// "Move the front window to this Mac's screen": back from a PC's screen
    @discardableResult
    func moveFrontWindowToMac() -> WindowMover.Outcome {
        let outcome = WindowMover.moveFrontWindow(to: CGMainDisplayID())
        lastWindowMove = WindowMoveNote(screen: "this Mac's screen", outcome: outcome, id: (lastWindowMove?.id ?? 0) + 1)
        return outcome
    }

    /// What the last "Move the front window" did, for the window's line
    @Published private(set) var lastWindowMove: WindowMoveNote?
    struct WindowMoveNote: Equatable {
        let screen: String
        let outcome: WindowMover.Outcome
        let id: Int
    }

    /// System Settings → Displays, to arrange the screens
    func showDisplaySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    /// A screen by its key (main thread)
    private func stream(forKey key: String) -> ScreenStream? { streams[key] }

    /// Tests (the loopback's real mode): each screen's bitrate and its own PC's, by its PC's device ID
    func bitrates() -> [String: (screen: Int, ownPC: Int)] {
        var map: [String: (screen: Int, ownPC: Int)] = [:]
        for s in streams.values { map[s.target] = (s.rates.bitrate, s.rates.ownerBitrate) }
        return map
    }

    // ── Power (Phase 17) ────────────────────────────────────────────────────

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

    /// Once per second: refresh the UI statistics and tell each PC how its
    /// screen's sender is doing (its overlay shows capture/encode FPS and Mac CPU).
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
        let usage = processMetrics.sample()
        processUsage = usage
        let battery = KeepAwake.onBattery()   // S5: the window's note
        if battery != onBattery { onBattery = battery }
        resumeAsleepScreens()   // S5: should the displays' wake have come before a capture's stop
        networkStats = sender.statsSnapshot()
        var slower = false
        for s in streams.values where s.isRunning {
            let captureStats = s.statsTracker.currentStats()
            let encStats = s.encoderStats()
            // Step 7: an encoder that falls behind 120 FPS at this size streams 60
            if let load = s.encoderLoadSecond(), load.behind, s.fps > 60 {
                Log.warning(.encoder, "The encoder cannot keep up with \(s.fps) FPS at \(s.width)×\(s.height) "
                            + String(format: "(encode calls %.1f ms on average, %.0f%% of them a frame interval or longer; "
                                     + "%.0f%% of frames out three intervals late)",
                                     load.last.avgCallMs, load.last.slowShare * 100, load.last.lateShare * 100)
                            + ": 60 FPS at this size")
                s.encoderTooSlow = true
                slower = true
            }
            var payload = SenderStatsPayload()
            payload.captureFps100 = UInt32(max(captureStats.fps, 0) * 100)
            payload.encodeFps100 = UInt32(max(encStats.encodedFps, 0) * 100)
            payload.cpuPercent100 = UInt32(max(usage.cpuPercent, 0) * 100)
            payload.memoryMB = UInt32(max(usage.memoryMB, 0))
            payload.encoderKbps = UInt32(max(encStats.outputBitrateMbps, 0) * 1000)
            payload.targetKbps = UInt32(max(encStats.targetBitrateMbps, 0) * 1000)
            payload.flags = encStats.isHardwareAccelerated ? SenderStatsPayload.flagHardwareEncoder : 0
            payload.pacingSpreadUs = UInt32(max(sender.pacingSpreadUs(deviceId: s.target), 0))
            sender.sendSenderStats(deviceId: s.target, payload)
        }
        if slower { applyFrameRates() }
        if let shown = previewedStream() {
            stats = shown.statsTracker.currentStats()
            encoderStats = shown.encoderStats()
        }
        publishScreens()
    }

    // ── Sleep/Wake Recovery (Phase 15) ──────────────────────────────────────

    /// Observe system sleep/wake to handle recovery
    private func setupSleepWakeObserver() {
        let wakeObs = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, self.isCapturing else { return }
            Log.info(.app, "System wake detected — forcing keyframes for stream recovery")
            for s in self.streams.values { s.requestKeyframe() }
        }
        // S5: the displays woke (also after only they slept): stopped captures start again
        let screensWakeObs = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Log.info(.app, "The displays are awake")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self?.resumeAsleepScreens() }
        }
        let sleepObs = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil, queue: .main
        ) { _ in
            Log.info(.app, "System going to sleep")
        }
        sleepWakeObservers = [wakeObs, sleepObs, screensWakeObs]
    }

    /// Remove sleep/wake observers
    private func removeSleepWakeObserver() {
        for obs in sleepWakeObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        sleepWakeObservers.removeAll()
    }
}
