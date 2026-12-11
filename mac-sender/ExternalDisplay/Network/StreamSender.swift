// =============================================================================
// StreamSender.swift — Network sender for Mac → Windows streaming
// =============================================================================
// Manages the TCP connections, the UDP video channel and the Bonjour service.
//
// Connection flow (protocol v2):
//   1. Start listening (TCP + Bonjour)
//   2. Windows connects via TCP → HELLO / KEY_EXCHANGE / KEY_REVEAL
//   3. Authentication: PAIR_CONFIRM / PAIR_ACCEPT (new devices: the user
//      approves after Windows entered the verification code)
//   4. Everything after PAIR_ACCEPT is AES-GCM encrypted: START_STREAM,
//      video over UDP (fragmented if needed), input, clipboard, statistics
//
// Several connections at once (DEVICES.md D4): every connection is a Peer
// with its own handshake, session and heartbeat. One authenticated PC is the
// active one: it gets the video, and only its input, clipboard and feedback
// are taken. ConnectionPolicy decides who may wait and who is turned away;
// a connection that has not proven who it is never touches the active one.
//
// A screen for each PC (SCREENS.md S2): with maxScreens above 1, every PC
// that is allowed gets a screen of its own while there is room, each with its
// own video channel (UDP, sequence numbers, parity, pacing). The engine makes
// the screens (onScreenShow / onScreenPause / onScreenRemove) and feeds each
// one's video (sendVideoFrame(deviceId:…)). The first PC that shows a screen
// controls the Mac: only its input and clipboard are taken. With maxScreens 1
// everything is as in D4: one PC shows the display, the others wait.
//
// One PC controls, the others watch (SCREENS.md S3): control (mouse,
// keyboard, clipboard) is its own state, no longer "the first screen". F9 on
// a PC that watches asks for it (CONTROL_REQUEST); its setting decides: at
// once, the Mac's user is asked first, or never (view only). It is free —
// F9 takes it without asking — when nobody has it, when its PC lost its
// connection (kept for it, D8), or after a while without its input
// (ControlPolicy). Each PC hears who has it (CONTROL_STATE); the engine moves
// the pointer and the keyboard focus to the screen of the PC that takes it.
//
// Watching another screen (SCREENS.md S4): a PC the Mac lets ("May watch
// other screens") gets the list of screens it may show (SCREEN_LIST: the
// other PCs' screens whose users can be told, and this Mac's own) and asks
// for one (WATCH_REQUEST). Its channel then carries that screen's frames from
// its next keyframe (START_STREAM with that screen's size first): one encoder
// per screen, every frame encrypted for each PC on its own. The owner hears
// who watches (SCREEN_WATCHERS); the engine makes this Mac's own screen while
// someone watches it, and its bitrate follows the slowest watcher, within
// limits (ViewerRates). Input from the PC in control lands on the screen it
// shows. Starts, ends and refusals are in the security record.
//
// Two monitors on one PC (SCREENS.md S6): a PC may connect a second time as
// its second monitor (HELLO monitor record; only to a Mac that says it takes
// it, KEY_EXCHANGE macFeatures). That connection gets a screen of its own, keyed
// by ScreenKey ("device#2"), counted against the limit like any screen, placed
// beside its first one by the engine (RECEIVER_CAPS side and offset). Pairing,
// rights and control stay by device: both connections' input counts while the
// PC has control, each on its own screen.
//
// The Mac as a hub (SCREENS.md S5): the Mac's window lists every screen with
// its PC's numbers (receiverNumbers), and the Mac's user may stop a PC's
// screen (stopScreen: the PC is told, disconnected, and connects again only
// when its user asks) or give the mouse and keyboard to a PC (giveControl).
//
// Uses Apple's Network.framework (NWConnection/NWListener).
// =============================================================================

import Foundation
import Network
import Combine
import QuartzCore
import CryptoKit

/// Connection state machine (the active PC's)
enum SenderState: Equatable {
    case idle
    case listening(UInt16)    // the port (D8: another one when the usual one is taken)
    case pairing(String)      // peer connected, waiting for PIN / HMAC verification
    case connected(String)    // peer name (authenticated)
    case streaming(String)    // peer name
    case error(String)

    var displayText: String {
        switch self {
        case .idle:             return "Idle"
        case .listening(let port): return "Listening on port \(port)…"
        case .pairing(let p):   return "Authenticating \(p)…"
        case .connected(let p): return "Connected: \(p)"
        case .streaming(let p): return "Streaming to \(p)"
        case .error(let e):     return "Error: \(e)"
        }
    }

    var isStreaming: Bool {
        if case .streaming = self { return true }
        return false
    }
}

/// Network statistics snapshot
struct NetworkStats {
    var bytesSent: UInt64 = 0
    var packetsSent: UInt64 = 0
    var parityPacketsSent: UInt64 = 0        // included in packetsSent (step 5)
    var pacingSpreadUs: Double = 0           // a paced frame, first to last datagram (0: not paced)
    var framesSent: UInt64 = 0
    var sendMbps: Double = 0                 // last second
    var sendLatency = LatencySummary()       // encoder output → packetization start

    // Reported by the receiver (QUALITY_REPORT, every 2 s)
    var receiverRttMs: Double? = nil
    var receiverLatencyMs: Double? = nil     // capture → on screen, clock-synced
    var receiverLossPercent: Double = 0

    // D6: messages a PC may not send (view only, no clipboard, not showing the display)
    var inputDropped: UInt64 = 0
    var clipboardDropped: UInt64 = 0

    // D8: PCs that looked for another Mac here (an old address), told so quietly
    var otherMacLookups: UInt64 = 0
}

/// SCREENS.md S5: what a PC measured lately (its QUALITY_REPORT), for the Mac's list of screens
struct ReceiverNumbers: Equatable {
    var rttMs: Double?          // round trip
    var latencyMs: Double?      // capture → on its screen, clock-synced (nil: it does not measure it)
    var lossPercent: Double
    var at: Double              // CACurrentMediaTime of the report
}

/// D8: the PC that showed the display lost its connection; it is kept for it
/// until `until` (CACurrentMediaTime, which stops while the Mac sleeps)
fileprivate struct KeptDisplay {
    let deviceId: String
    let name: String
    let until: Double
    var size = (width: 1920, height: 1080)   // its screen, still counted (SCREENS.md S2)
}

/// The display moved from one PC to another (D4): the Mac shows a short notice
struct HandoffNotice: Equatable {
    let from: String
    let to: String
    let canMoveBack: Bool     // the PC it came from still waits, connected
    let id: Int
}

/// Pairing new PCs, as the Mac app shows it (DEVICES.md D5)
struct PairingStatus: Equatable {
    var open = false
    var until: Date?                          // open: when it closes; nil = until a PC is paired
    var closed: PairingWindow.Closed = .never // why it closed last
    var closedAt: Date?
}

/// An unknown PC tried to connect while pairing was closed (D5): a quiet line, no dialog
struct UnknownAttempt: Equatable {
    let name: String
    let address: String
    var at: Date
    var count: Int
}

/// A paired PC that is connected now (D6), for the Paired PCs window
struct ConnectedDevice: Equatable {
    var showsDisplay = false
    var waitingForApproval = false   // "ask me each time": the Mac's user is asked
    var watching: String?            // SCREENS.md S4: the screen it shows instead of its own ("‘PC A’'s", "this Mac's")
}

/// Control moved to another PC, or the PC that has it shows another screen
/// now (SCREENS.md S4): `from` let go on `fromScreen`, the pointer and the
/// keyboard focus go to `toScreen` (screen keys: a device ID, or
/// WatchPolicy.macScreenKey)
struct ControlMove: Equatable {
    let to: String?
    let from: String?
    let toScreen: String?
    let fromScreen: String?
}

/// "‘Office PC’ wants to connect" or "… wants the display" (D6): the Mac's user decides
struct DeviceQuestion: Equatable {
    enum Kind: Equatable { case connect, takeDisplay(from: String), takeControl(from: String) }
    let peerId: Int
    let deviceId: String
    let name: String
    let address: String
    let kind: Kind
}

/// The mouse and keyboard moved to another PC (SCREENS.md S3): the Mac shows
/// a short notice, with "Give back" while the PC that had them still shows
struct ControlNotice: Equatable {
    let from: String
    let to: String
    let why: String            // "F9 on that PC", "allowed on this Mac", "‘A’ left", …
    let canGiveBack: Bool
    let id: Int
}

/// A PC that gets a screen (SCREENS.md S2), as the engine needs it
struct ScreenRequest: Equatable {
    let deviceId: String
    let name: String                      // as this Mac shows it
    let caps: ReceiverCapsPayload?        // nil: it said nothing (an app before step 1)
    let showsMacScreen: Bool              // D6 setting: this Mac's own screen instead of its own
    let ownScreenAware: Bool              // HELLO feature bit 5: it says its size, reads DISPLAY_STATE 7 and 8
}

/// A PC connected, or removed its pairing (D6): a line, and a notification
struct DeviceNotice: Equatable {
    let text: String
    let at: Date
    let id: Int
}

/// A handshake in progress, until it is accepted
fileprivate struct Handshake {
    var hello: HelloPayload
    var helloBytes: Data              // exactly as received, extension included: part of the transcript
    var mode: HandshakeMode
    var ephemeral: P256.KeyAgreement.PrivateKey
    var keyExchangeBytes: Data
    var keys: SessionKeys? = nil      // after KEY_REVEAL (password: after its PASSWORD_SHARE)
    var windowsConfirmed = false      // new pairing: Windows entered the code
    // Pairing with the password, between KEY_REVEAL and PASSWORD_SHARE
    var sharedSecret: Data? = nil
    var transcript: Data? = nil
}

/// One TCP connection from a receiver, from its first byte until it closes
/// (networkQueue only)
fileprivate final class Peer {
    let id: Int
    let connection: NWConnection
    let host: NWEndpoint.Host?
    let address: String                // for the limits and the pairing request
    let openedAt: Double
    var sawHello = false
    var handshake: Handshake?
    var session: SecureSession?        // after PAIR_ACCEPT: everything is encrypted
    var name = "Receiver"
    var deviceId = ""
    var canWait = false                // HELLO feature: display handoff (D4)
    var udpPort: UInt16 = ProtocolConstants.udpPort
    var sequence: UInt32 = 0           // control messages sent to it
    var lastHeard: Double
    var lastPing: Double = 0
    var caps: ReceiverCapsPayload?     // its last RECEIVER_CAPS
    var rejected = false               // PAIR_REJECT sent: nothing more is read from it
    // D6
    var rights = DevicePermissions()   // what it may do (from its pairing)
    var allowed = false                // may show or wait for the display (asked first if wanted)
    var askedSince: Double?            // authenticated, the Mac's user is asked whether it may connect
    var askedForDisplaySince: Double?  // it wants the display, the Mac's user is asked
    var managesRights = false          // HELLO feature: reads PERMISSIONS, ACCESS, FORGOTTEN
    var goodbye = false                // HELLO feature: only asks to be forgotten
    var keptDisplayAware = false       // HELLO feature: reads DISPLAY_STATE 6, sends DISCONNECT (D8)
    var ownScreenAware = false         // HELLO feature: says its size, reads DISPLAY_STATE 7 and 8 (SCREENS.md S2)
    var controlAware = false           // HELLO feature: asks for control with F9, reads CONTROL_STATE (SCREENS.md S3)
    var askedForControlSince: Double?  // F9 on it: the Mac's user is asked whether it may have control (S3)
    var watchAware = false             // HELLO feature: may watch other screens, shows who watches its own (SCREENS.md S4)
    var watching: String?              // the screen it shows instead of its own: a device ID or WatchPolicy.macScreenKey (S4)
    var lastScreenList: Data?          // the SCREEN_LIST it got last: sent again only when it changes (S4)
    var lastWatchers: [String]?        // the names SCREEN_WATCHERS told it last (S4)
    var hubAware = false               // HELLO feature: reads ACCESS 3 ("its screen stopped on the Mac", S5)
    var monitor = 0                    // HELLO record: 1 = this connection shows the PC's second monitor (S6)
    /// Its screen's key: the device ID, or "device#2" for a second monitor (S6)
    var screenKey: String { ScreenKey.of(device: deviceId, monitor: monitor) }
    // SCREENS.md S2, while it shows a screen
    var channel: VideoChannel?         // its video: UDP, sequence numbers, parity, pacing
    var screenAnnounced = false        // the engine was asked for its screen
    var screenWaited = false           // its size was waited for once (RECEIVER_CAPS)

    var authenticated: Bool { session != nil }
    /// A new pairing whose code is shown on the Mac: the user takes time
    var waitingForUser: Bool { handshake?.mode == .newPairing && handshake?.keys != nil }

    init(id: Int, connection: NWConnection, now: Double) {
        self.id = id
        self.connection = connection
        if case .hostPort(let host, _) = connection.endpoint {
            self.host = host
            address = "\(host)"
        } else {
            host = nil
            address = "\(connection.endpoint)"
        }
        openedAt = now
        lastHeard = now
    }
}

/// One PC's video (SCREENS.md S2: one per PC that shows a screen; networkQueue)
fileprivate final class VideoChannel {
    let udp: NWConnection
    let startTime: Double
    var packetSequence: UInt32 = 0     // UDP video packets — gaps = loss
    var frameSequence: UInt32 = 0
    var width: UInt32, height: UInt32, fps: UInt32, bitrate: UInt32
    var sendParity = false             // asked for in RECEIVER_CAPS (step 5)
    var needsKeyframe = false          // SCREENS.md S4: it shows another screen now: nothing before that screen's keyframe
    var pacePackets = false
    let pacer = PacketPacer()

    init(udp: NWConnection, width: Int, height: Int, fps: Int, bitrate: Int, startTime: Double) {
        self.udp = udp
        self.width = UInt32(width)
        self.height = UInt32(height)
        self.fps = UInt32(fps)
        self.bitrate = UInt32(bitrate)
        self.startTime = startTime
    }

    func apply(_ caps: ReceiverCapsPayload) {
        sendParity = caps.flags & ReceiverCapsPayload.parity != 0
        pacePackets = caps.flags & ReceiverCapsPayload.pacing != 0
    }

    func nextPacketSequence() -> UInt32 {
        packetSequence &+= 1
        return packetSequence
    }

    var startPayload: StartStreamPayload {
        var payload = StartStreamPayload()
        payload.width = width
        payload.height = height
        payload.fps = fps
        payload.bitrate = bitrate
        return payload
    }
}

final class StreamSender: ObservableObject {

    // ── Published state (main thread) ───────────────────────────────────────

    @Published var state: SenderState = .idle
    /// The display just moved to another PC (D4); nil after a while
    @Published private(set) var handoff: HandoffNotice?
    /// Whether unknown PCs may pair now (D5)
    @Published private(set) var pairingStatus = PairingStatus()
    /// The last unknown PC that tried to connect while pairing was closed (D5)
    @Published private(set) var unknownAttempt: UnknownAttempt?
    /// Paired PCs connected now, by device ID (D6)
    @Published private(set) var connectedDevices: [String: ConnectedDevice] = [:]
    /// D8: the PC the display is kept for after it lost its connection (its label), for a while
    @Published private(set) var displayKeptFor: String?
    /// The oldest question for the Mac's user: may this PC connect / take the display (D6)
    @Published private(set) var question: DeviceQuestion?
    /// The last PC that connected, or removed its pairing (D6)
    @Published private(set) var deviceNotice: DeviceNotice?
    /// The PC whose mouse and keyboard reach the Mac (SCREENS.md S3: also while
    /// it is away, its screen kept for it); nil: nobody
    @Published private(set) var controllerDeviceId: String?
    /// The PC that has control lost its connection: kept for it (D8), free for F9
    @Published private(set) var controllerAway = false
    /// Control just moved to another PC (S3); nil after a while
    @Published private(set) var controlNotice: ControlNotice?
    /// SCREENS.md S4: who watches each screen (screen key → the PCs' names)
    @Published private(set) var watchers: [String: [String]] = [:]

    /// Counters are updated per packet on the network queue and read by the UI
    /// through statsSnapshot() — never published per packet (that was ~3,600
    /// main-thread dispatches per second at 40 Mbps).
    private var counters = NetworkStats()
    private var numbersByDevice: [String: ReceiverNumbers] = [:]   // S5: each PC's last report (countersLock)
    private var sendRate = RateMeter()
    private var sendLatencies = RollingWindow(capacity: 120)
    private let countersLock = NSLock()

    // ── Network objects (networkQueue) ──────────────────────────────────────

    private var tcpListener: NWListener?

    /// SCREENS.md S7: a PC's last connection and name are written to disk here,
    /// in order: on the network queue a write held up every PC's video (40–70 ms
    /// seen in the long run, while one PC connected again and again)
    private let pairingSaves = DispatchQueue(label: "com.externaldisplay.pairing-saves", qos: .utility)

    private let networkQueue = DispatchQueue(
        label: "com.externaldisplay.network",
        qos: .userInteractive
    )

    // ── Connections (D4; networkQueue) ──────────────────────────────────────

    private var peers: [Int: Peer] = [:]
    private var nextPeerId = 1
    /// The PCs that show a screen, in the order they got one (SCREENS.md S2;
    /// at most one with maxScreens 1, as in D4). The first one controls the Mac.
    private var showing: [Int] = []
    /// The PC that shows the display, one PC at a time (D4); with a screen for
    /// each PC, the first one: it controls the Mac
    private var active: Peer? { showing.first.flatMap { peers[$0] } }
    /// SCREENS.md S3: the device whose mouse and keyboard reach the Mac. It
    /// keeps control while its screen is kept for it (away). nil: nobody.
    private var controlDevice: String?
    private var controlName = ""                   // its label, also while it is away
    private var controlSince: Double = 0           // when it got control
    private var lastControlInput: Double = 0       // its last input event
    /// Free after this long without its input (ControlPolicy; a setting; 0: never)
    private var controlFreeAfter = ControlPolicy.freeAfterSeconds
    /// The last move by a PC's F9 or the Mac's user, for "Give back"
    private var lastControlMove: (fromDevice: String, notice: ControlNotice)?
    private var nextControlNoticeId = 1
    /// The connection of the PC that has control, while it shows its screen
    /// SCREENS.md S4: the screen the controller's input lands on (the one it shows)
    private var controlScreen: String?

    // ── Watching another screen (SCREENS.md S4; network queue) ──────────────
    /// Each screen's number in SCREEN_LIST, for this run (this Mac's own: 1)
    private var screenNumbers: [String: UInt32] = [WatchPolicy.macScreenKey: WatchPolicy.macScreenNumber]
    private var nextScreenNumber: UInt32 = WatchPolicy.macScreenNumber + 1
    /// Each screen's stream now (the engine's startStreaming), by screen key
    private var screenParams: [String: StartStreamPayload] = [:]
    /// The engine was asked to make this Mac's own screen (someone watches it)
    private var macScreenWanted = false
    /// The screens' PCs' names, also once they have gone (for "‘PC A’'s screen is gone")
    private var screenNames: [String: String] = [:]

    /// The PC that has control: its first monitor's connection (S6: a second
    /// one's input counts too, see dispatchMessage)
    private var controller: Peer? {
        guard let device = controlDevice else { return nil }
        let shown = showing.compactMap { peers[$0] }.filter { $0.deviceId == device }
        return shown.first { $0.monitor == 0 } ?? shown.first
    }
    /// SCREENS.md S2: 1 = one PC at a time (D4), more = a screen for each PC
    private var maxScreens = 1
    private var multiScreen: Bool { maxScreens > 1 }
    /// The size of a PC's screen when it says none, and of this Mac's own screen
    /// (for a PC that shows it): what the encoder must carry (ScreenPlan.fits)
    private var fallbackSize = (width: 1920, height: 1080)
    private var macScreenSize = (width: 1920, height: 1080)
    /// Mirror: every PC shows this Mac's own screen (setMirrorsMac)
    private var mirrorsMac = false
    /// Every channel's pacer and send rate, by device ID, for the statistics (countersLock)
    private var pacers: [String: PacketPacer] = [:]
    private var channelRates: [String: RateMeter] = [:]
    private var pairingPeerId: Int?                // the one new PC pairing: from its HELLO (its request shows after KEY_REVEAL)
    private var pairingWindow = PairingWindow()    // D5: unknown PCs pair only while it is open
    private var passwordGate = PasswordGate()      // wrong passwords: only so many
    private var pairingQueue = PairingQueue()      // D5: and one at a time, in order of arrival
    private var pairingClosedAt: Date?
    private var pairingOpenUntil: Date?            // for the UI's countdown, fixed when it opens
    // D6: "ask me each time" — a PC that was allowed is not asked again for a
    // reconnect within `askGraceSeconds`; "Not now" is remembered for PCs that retry
    // on their own (before D6), so they are not asked again and again
    private var allowedLately: [String: Double] = [:]  // device ID → when its allowed session ended
    private var refusedLately: [String: Double] = [:]  // device ID → when its user said "Not now"
    private var stoppedLately: [String: Double] = [:]  // S5: device ID → when its screen was stopped on the Mac
    /// A reconnect within this many seconds is not asked again (tests: 0)
    var askGraceSeconds: Double = 60
    private let refusalMemory: Double = 120
    private let askWithin: Double = 120                // then "Not now" by itself
    private var nextDeviceNoticeId = 1
    private var policy = ConnectionPolicy()
    private var lastHandoff: (fromPeer: Int, notice: HandoffNotice)?
    private var nextNoticeId = 1

    // ── Heartbeat (Phase 15) and deadlines (D4) ─────────────────────────────

    private var housekeepingTimer: DispatchSourceTimer?
    private let heartbeatInterval: TimeInterval = 5.0   // Send Ping every 5s
    private let heartbeatTimeout: TimeInterval = 15.0    // Dead if nothing heard in 15s


    /// Largest control payload accepted (clipboard text is the biggest, ≤ 1 MB).
    /// Anything larger means a corrupted or hostile stream.
    private let maxControlPayload = 4 * 1024 * 1024
    /// Before authentication only the handshake: a few hundred bytes (D4)
    private let maxHandshakePayload = 4096

    // ── What the engine is told, and does (SCREENS.md S2; network queue) ────

    /// Make (or resume) this PC's screen, then call startStreaming(deviceId:…)
    var onScreenShow: ((ScreenRequest) -> Void)?
    /// A PC that shows a screen said what it can do (RECEIVER_CAPS: pointer,
    /// refresh rate, size)
    var onScreenCaps: ((String, ReceiverCapsPayload) -> Void)?
    /// Its PC lost its connection: its screen is kept for it for a while (D8)
    var onScreenPause: ((String) -> Void)?
    /// The PC no longer shows its screen: remove it
    var onScreenRemove: ((String) -> Void)?

    /// A screen needs a keyframe (stream start, packet loss, decoder reset, a
    /// PC that starts watching it). By screen key: the device ID of the PC
    /// whose screen it is, or WatchPolicy.macScreenKey (SCREENS.md S4)
    var onKeyframeRequest: ((String) -> Void)?
    /// A quality report (every 2 s) on a screen (key), from the PC that shows it (device ID)
    var onQualityReport: ((_ screen: String, _ from: String, QualityReportPayload) -> Void)?
    /// Queuing delay and received rate, every 100 ms (step 6): on a screen, from a PC that shows it
    var onRateFeedback: ((_ screen: String, _ from: String, RateFeedbackPayload) -> Void)?
    /// Input from the PC that controls the Mac, on the screen it shows (screen key)
    var onInputEvent: ((String, InputEventPayload) -> Void)?
    /// Clipboard text from the PC that controls the Mac
    var onClipboardData: ((Data) -> Void)?
    /// Control moved (SCREENS.md S3), or the PC that has it shows another screen
    /// (S4). Network queue: release what the old one still held on the screen it
    /// showed; then the pointer and the focus to the screen the new one shows.
    var onControlMoved: ((ControlMove) -> Void)?
    /// SCREENS.md S4: this Mac's own screen is watched (true: make it, then
    /// startStreaming(deviceId: WatchPolicy.macScreenKey, …)) or not any more
    var onMacScreen: ((Bool) -> Void)?
    /// S4: who shows a screen now — its own PC or not, and the device IDs of
    /// the PCs that watch it (their bitrate counts: ViewerRates)
    var onViewers: ((_ screen: String, _ ownerShows: Bool, _ watchers: [String]) -> Void)?

    /// Pairing manager for secure authentication
    var pairingManager: PairingManager?
    /// The password a new PC may pair with, when the Mac's user set one
    var accessPassword: AccessPassword?

    /// False in tests: nothing is announced on the network
    var advertise = true

    // ── This Mac as PCs see it (DEVICES.md D2; networkQueue) ────────────────
    private var macId: Data? = nil
    private var macName = DeviceName.sanitized(Host.current().localizedName ?? "Mac")

    // ── Lifecycle ───────────────────────────────────────────────────────────

    /// This Mac's ID and name (D2): announced in the Bonjour TXT record and
    /// sent in KEY_EXCHANGE. Call from any thread; a new name is announced at once.
    func setIdentity(id: Data, name: String) {
        networkQueue.async { [weak self] in
            guard let self else { return }
            let changed = self.macId != id || self.macName != name
            self.macId = id
            self.macName = name
            if changed, let listener = self.tcpListener {
                listener.service = self.makeService()
                Log.info(.net, "Announcing this Mac as '\(name)'")
            }
        }
    }

    /// The password was set, changed or removed: wrong ones before no longer
    /// count, and the announcement says whether there is one. Any thread.
    func passwordChanged() {
        networkQueue.async { [weak self] in
            guard let self else { return }
            self.passwordGate.reset()
            if let listener = self.tcpListener { listener.service = self.makeService() }
        }
    }

    /// Start listening for incoming connections
    func startListening() {
        // On the network queue: the published state may still say the last
        // session's (main thread), right after a shutdown
        networkQueue.async { [weak self] in
            guard let self, self.tcpListener == nil else { return }
            self.createListener()
        }
    }

    /// Phase 15: a listener fails when the network interface goes away
    /// (Wi-Fi switch, sleep). Recreate it so the receiver can find us again.
    private func scheduleListenerRestart() {
        tcpListener?.cancel()
        tcpListener = nil
        Log.every(30, key: "listener-restart", .warning, .net, "Restarting listener in 2s…")
        networkQueue.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            guard let self = self, self.tcpListener == nil, self.listenerWanted else { return }
            self.createListener()
        }
    }

    /// False after shutdown() — prevents a pending restart from resurrecting the listener
    private var listenerWanted = false
    /// The port the listener has (networkQueue)
    private var boundPort: UInt16 = AppInstance.tcpPort

    /// The port this Mac listens on, and why it is not the usual one (main thread, D8)
    @Published private(set) var listeningPort: UInt16 = AppInstance.tcpPort
    @Published private(set) var portNote: String?

    private func createListener() {
        listenerWanted = true
        // D8: the usual port, or the next free one when another program holds it
        let usual = AppInstance.tcpPort
        let chosen = ListeningPort.choose(preferred: usual, isFree: ListeningPort.isFree)
        let note = ListeningPort.note(usual: usual, got: chosen,
                                      holder: chosen == usual ? nil : ListeningPort.holder(of: usual, besides: getpid()))
        let port = chosen ?? usual
        boundPort = port
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.listeningPort != port { self.listeningPort = port }
            if self.portNote != note { self.portNote = note }
        }
        if let note { Log.every(60, key: "port-note", .warning, .net, note) }
        guard chosen != nil else {
            publishState(.error("Port \(usual) is in use by another program"))
            scheduleListenerRestart()
            return
        }
        do {
            // TCP_NODELAY: control messages are tiny (PONG, clipboard, START);
            // Nagle would hold them back behind unacknowledged data.
            let tcpOptions = NWProtocolTCP.Options()
            tcpOptions.noDelay = true
            let params = NWParameters(tls: nil, tcp: tcpOptions)
            params.acceptLocalOnly = false
            params.allowLocalEndpointReuse = true

            let listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!)

            // Publish via Bonjour: the name, and in the TXT record the ID and versions (D2)
            listener.service = makeService()

            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    Log.info(.net, "TCP listener ready on port \(port)")
                    self?.publishIdleState()
                case .failed(let error):
                    Log.error(.net, "Listener failed: \(error)")
                    self?.publishState(.error("Listener: \(error.localizedDescription)"))
                    self?.scheduleListenerRestart()
                default:
                    break
                }
            }

            // D4: a new connection never drops the PC that shows the display;
            // ConnectionPolicy decides once it has proven who it is
            listener.newConnectionHandler = { [weak self] connection in
                guard let self = self else { connection.cancel(); return }
                self.admit(connection)
            }

            listener.start(queue: networkQueue)
            tcpListener = listener
            startHousekeeping()

        } catch {
            publishState(.error("Listen failed: \(error.localizedDescription)"))
            scheduleListenerRestart()
        }
    }

    /// The Bonjour service: "ExternalDisplay-<name>" (what a 0.1.0 PC shows),
    /// and a TXT record a PC from D2 on reads: id, name, app, proto, and pw when
    /// a new PC can pair with a password
    private func makeService() -> NWListener.Service? {
        guard advertise else { return nil }
        var txt = NWTXTRecord()
        txt["proto"] = String(ProtocolConstants.version)
        txt["app"] = AppInstance.appVersion
        if let macId { txt["id"] = macId.map { String(format: "%02x", $0) }.joined() }
        txt["name"] = macName
        if accessPassword?.verifier != nil { txt["pw"] = "1" }
        return NWListener.Service(name: Self.serviceName(for: macName), type: ProtocolConstants.bonjourType,
                                  txtRecord: txt)
    }

    /// One DNS label holds at most 63 bytes: the name is cut to fit (the TXT
    /// record has it whole)
    static func serviceName(for name: String) -> String {
        let prefix = "ExternalDisplay-"
        return prefix + DeviceName.sanitized(name, maxBytes: 63 - prefix.utf8.count)
    }

    /// Stop streaming and disconnect every receiver, but keep the listener for reconnects.
    /// Runs on the network queue: the sessions' nonce counters live there.
    func stop() {
        networkQueue.sync { self.stopOnNetworkQueue() }
    }

    private func stopOnNetworkQueue() {
        setKept([:])
        for peer in Array(peers.values) { closeQuietly(peer) }   // its video too
        showing = []
        resetControl()
        publishState(tcpListener != nil ? .listening(boundPort) : .idle)
        resetCounters()
    }

    /// Full shutdown — stop everything including the listener
    func shutdown() {
        networkQueue.sync { self.shutdownOnNetworkQueue() }
    }

    private func shutdownOnNetworkQueue() {
        listenerWanted = false
        setKept([:])
        for peer in Array(peers.values) { closeQuietly(peer) }   // its video too
        showing = []
        resetControl()
        tcpListener?.cancel()
        tcpListener = nil
        housekeepingTimer?.cancel()
        housekeepingTimer = nil
        publishState(.idle)
        resetCounters()
    }

    /// The app's state follows the PCs that show a screen; with none, a handshake in progress.
    /// Network queue: published in order, and only when it changes.
    private func publishState(_ newState: SenderState) {
        guard newState != publishedState else { return }
        publishedState = newState
        DispatchQueue.main.async { [weak self] in
            self?.state = newState
        }
    }

    private var publishedState: SenderState = .idle

    private func publishIdleState() {
        guard showing.isEmpty else { return publishShowingState() }
        if let pairing = peers.values.first(where: { $0.sawHello && !$0.authenticated }) {
            publishState(.pairing(label(pairing)))
        } else {
            publishState(tcpListener != nil ? .listening(boundPort) : .idle)
        }
    }

    /// The PCs that show a screen (streaming once video flows to one of them)
    private func publishShowingState() {
        let shown = showing.compactMap { peers[$0] }
        guard !shown.isEmpty else { return publishIdleState() }
        let names = shown.map { screenLabel($0) }.joined(separator: ", ")   // S6: "PC A · 2" for its second monitor
        publishState(shown.contains { $0.channel != nil } ? .streaming(names) : .connected(names))
    }

    // ── Connections (D4) ────────────────────────────────────────────────────

    private func admit(_ connection: NWConnection) {
        let now = CACurrentMediaTime()
        let peer = Peer(id: nextPeerId, connection: connection, now: now)
        nextPeerId += 1
        let pending = peers.values.filter { !$0.authenticated }.map {
            ConnectionPolicy.Pending(id: $0.id, address: $0.address, openedAt: $0.openedAt, sawHello: $0.sawHello)
        }
        switch policy.admit(address: peer.address, now: now, pending: pending) {
        case .accept:
            break
        case .acceptEvicting(let id):
            if let silent = peers[id] { close(silent, "made room: it sent nothing") }
        case .refuse(let why):
            Log.every(5, key: "refused-\(peer.address)", .warning, .net, "Refused a connection from \(peer.address): \(why)")
            connection.cancel()
            return
        }
        // Debug only: a PC is named at its HELLO; address checks and strays stay quiet (D7)
        Log.debug(.net, "New TCP connection #\(peer.id) from \(connection.endpoint)")
        peers[peer.id] = peer
        connection.stateUpdateHandler = { [weak self, weak peer] state in
            guard let self, let peer else { return }
            switch state {
            case .ready:
                Log.debug(.net, "TCP connection #\(peer.id) ready")
                self.receiveTCPMessages(from: peer)
            case .failed(let error):
                Log.error(.net, "TCP connection #\(peer.id) failed: \(error)")
                self.close(peer, "connection failed")
            default:
                break
            }
        }
        connection.start(queue: networkQueue)
    }

    /// Ends a connection. failure: a handshake that went wrong (counts against
    /// its address). deliberate: the PC said DISCONNECT, or the Mac's user
    /// forgot it; otherwise the connection broke, and the display is kept for
    /// the PC that showed it (D8).
    private func close(_ peer: Peer, _ reason: String, failure: Bool = false, deliberate: Bool = false) {
        guard peers[peer.id] === peer else { return }
        let wasShowing = showing.contains(peer.id)
        let wasController = controller === peer
        let size = screenSize(of: peer)
        closeQuietly(peer)   // its video stops; it no longer shows
        if failure { noteFailure(peer) }
        if peer.authenticated || (peer.sawHello && !peer.rejected) {
            Log.info(.net, "Connection #\(peer.id) ('\(label(peer))') closed: \(reason)")
        } else if peer.sawHello {
            // Turned away at HELLO (pairing closed, busy, not this Mac): as often as it comes back
            Log.every(10, key: "closed-\(peer.address)", .info, .net, "Connection #\(peer.id) ('\(label(peer))') closed: \(reason)")
        } else {
            Log.debug(.net, "Connection #\(peer.id) from \(peer.address) closed: \(reason)")
        }
        guard wasShowing else {
            publishIdleState()
            return
        }
        // A PC that showed a screen is gone
        if !deliberate && peer.authenticated {
            // D8: it lost its connection (its PC slept, the network dropped): kept
            // for it, so that it shows again even when another PC is back first
            keep(for: peer, size: size)
            onScreenPause?(peer.screenKey)
        } else {
            if !multiScreen { setKept([:]) }
            removeScreen(peer.screenKey)
            if multiScreen { admitWaiting() } else { tellDisplayFree() }   // the others may take it
        }
        // S3: the next PC has the mouse and keyboard, unless its screen is kept for it (away)
        let before = controlDevice
        ensureController(why: "‘\(label(peer))’ left")
        if wasController && controlDevice == before { tellControl() }   // the others hear it is away
        tellScreens()   // S4
        tellWatchers()
        Log.info(.net, "Client disconnected — waiting for reconnection...")
        publishIdleState()
    }

    // ── Kept for a PC that lost its connection (DEVICES.md D8) ──────────────

    /// Screens kept for PCs that lost their connection, by device ID (D8; one
    /// PC at a time: at most one)
    private var kept: [String: KeptDisplay] = [:]

    /// The devices whose screen is kept now, oldest first
    private var keptDevices: [String] {
        let now = CACurrentMediaTime()
        return kept.values.filter { now < $0.until }.sorted { $0.until < $1.until }.map(\.deviceId)
    }

    private func setKept(_ value: [String: KeptDisplay]) {
        kept = value
        publishKept()
    }

    private func publishKept() {
        let names = kept.values.sorted { $0.until < $1.until }.map(\.name)
        let text = names.isEmpty ? nil : names.joined(separator: ", ")
        DispatchQueue.main.async { [weak self] in
            if self?.displayKeptFor != text { self?.displayKeptFor = text }
        }
    }

    /// How long (ConnectionPolicy.keepForSeconds; the loopback test shortens it)
    var keepForSeconds = ConnectionPolicy.keepForSeconds

    private func keep(for peer: Peer, size: (width: Int, height: Int)) {
        let name = screenLabel(peer)   // S6: "PC A · 2" for its second monitor's screen
        if !multiScreen { kept = [:] }
        kept[peer.screenKey] = KeptDisplay(deviceId: peer.screenKey, name: name,
                                          until: CACurrentMediaTime() + keepForSeconds, size: size)
        publishKept()
        Log.info(.net, "'\(name)' lost its connection: " + (multiScreen ? "its screen" : "the display")
                 + " is kept for it for \(Int(keepForSeconds)) s")
        SecurityLog.record("Display kept for ‘\(name)’ for \(Int(keepForSeconds)) s (it lost its connection)")
        if multiScreen {
            tellWaiting()
        } else {
            for other in peers.values where other.authenticated && other.allowed && other.canWait {
                sendKept(to: other)
            }
        }
    }

    /// A PC that waits: who the display is kept for (one before D8 hears "in use by")
    private func sendKept(to peer: Peer) {
        guard let kept = kept.values.first else { return }
        let state: DisplayStatePayload.State = peer.keptDisplayAware ? .reconnecting : .inUse
        send(peer, .displayState, DisplayStatePayload(state: state, otherName: kept.name).serialize())
    }

    /// Housekeeping: a PC did not come back in time; its screen is free
    private func expireKept(now: Double) {
        let expired = kept.values.filter { now >= $0.until }
        guard !expired.isEmpty else { return }
        for gone in expired { kept[gone.deviceId] = nil }
        publishKept()
        for gone in expired {
            if multiScreen || showing.isEmpty {
                Log.info(.net, "'\(gone.name)' did not come back in time: "
                         + (multiScreen ? "its screen goes" : "the display is free"))
            }
            removeScreen(gone.deviceId)
        }
        if multiScreen { admitWaiting() } else if showing.isEmpty { tellDisplayFree() }
        ensureController(why: "‘\(expired[0].name)’ did not come back")   // S3: control was kept for it
    }

    /// The loopback test (DEVICES.md D8): the Mac "sleeps" — every connection
    /// fails as on a real wake (the one that showed the display is kept for its
    /// PC), and nothing listens for `seconds`. Any thread.
    func simulateSleep(seconds: Double) {
        networkQueue.async { [weak self] in
            guard let self else { return }
            for peer in Array(self.peers.values) { self.close(peer, "connection failed (the Mac slept)") }
            self.tcpListener?.cancel()
            self.tcpListener = nil
            Log.info(.net, "Sleeping for \(Int(seconds)) s (test)")
            self.networkQueue.asyncAfter(deadline: .now() + seconds) { [weak self] in
                guard let self, self.listenerWanted, self.tcpListener == nil else { return }
                Log.info(.net, "Awake again (test)")
                self.createListener()
            }
        }
    }

    /// Every PC that waits (allowed, D6: not one still asked about) may take the display now
    private func tellDisplayFree() {
        for other in peers.values where other.authenticated && other.allowed && other.canWait {
            send(other, .displayState, DisplayStatePayload(state: .free).serialize())
        }
    }

    /// D8: the PC's name as this Mac shows it, with a short tag when another
    /// paired PC has the same name ("Office PC · 3f2a"): lists, notices, the
    /// other PCs, the log
    private func label(_ peer: Peer) -> String {
        pairingManager?.label(for: peer.deviceId, name: peer.name) ?? peer.name
    }

    /// Ends a connection without consequences for the others
    private func closeQuietly(_ peer: Peer) {
        peers.removeValue(forKey: peer.id)
        peer.connection.cancel()
        dropHandoff(ifFrom: peer)
        if pairingPeerId == peer.id { pairingAttemptFailed(by: peer) }
        // D6: a reconnect soon after is not asked again; its questions go
        if peer.allowed { allowedLately[peer.deviceId] = CACurrentMediaTime() }
        if peer.askedSince != nil || peer.askedForDisplaySince != nil || peer.askedForControlSince != nil { publishQuestion() }
        if peer.authenticated { publishConnected() }
        if let index = showing.firstIndex(of: peer.id) {
            stopVideo(peer, sendStop: false)
            showing.remove(at: index)
            viewersChanged(peer.screenKey)   // S4: its own screen, kept or gone, is not shown on it any more
        }
    }

    private func receiveTCPMessages(from peer: Peer) {
        // Step 1: Read exactly the 28-byte header
        peer.connection.receive(
            minimumIncompleteLength: ProtocolConstants.headerSize,
            maximumLength: ProtocolConstants.headerSize
        ) { [weak self, weak peer] headerData, _, _, error in
            guard let self, let peer, self.peers[peer.id] === peer else { return }

            if let error = error {
                self.close(peer, "receive error: \(error)")
                return
            }
            // D8: the last message may come with the end of the stream (a PC's
            // DISCONNECT): it is read before the connection counts as closed
            guard let headerData, headerData.count >= ProtocolConstants.headerSize else {
                self.close(peer, (headerData?.isEmpty ?? true) ? "closed by the receiver" : "closed during a message")
                return
            }
            guard let header = ProtocolHeader.deserialize(from: headerData) else {
                // Not our protocol: whatever follows cannot be read either
                if peer.authenticated {
                    self.close(peer, "not a protocol message")
                } else {
                    self.refuseUnproven(peer, "did not speak this app's protocol")
                }
                return
            }

            let payloadLen = Int(header.payloadLength)
            let limit = peer.authenticated ? self.maxControlPayload : self.maxHandshakePayload
            guard payloadLen <= limit else {
                if peer.authenticated {
                    Log.every(10, key: "too-large-\(peer.id)", .warning, .net,
                              "Payload too large (\(payloadLen) bytes) from #\(peer.id) — dropping connection")
                    self.close(peer, "payload too large")
                } else {
                    self.refuseUnproven(peer, "announced a message of \(payloadLen) bytes before proving who it is")
                }
                return
            }

            // With the end of the stream already seen, the next read says so (and closes)
            if payloadLen == 0 {
                // No payload — dispatch immediately
                self.processMessage(header: header, rawHeader: headerData, payload: Data(), from: peer)
                if self.peers[peer.id] === peer { self.receiveTCPMessages(from: peer) }
            } else {
                // Step 2: Read exactly payloadLength bytes
                self.readTCPPayload(from: peer, header: header, rawHeader: headerData,
                                    remaining: payloadLen, accumulated: Data())
            }
        }
    }

    /// Read exactly `remaining` bytes of payload from TCP, accumulating chunks
    private func readTCPPayload(from peer: Peer, header: ProtocolHeader, rawHeader: Data,
                                remaining: Int, accumulated: Data) {
        peer.connection.receive(
            minimumIncompleteLength: remaining,
            maximumLength: remaining
        ) { [weak self, weak peer] data, _, isComplete, error in
            guard let self, let peer, self.peers[peer.id] === peer else { return }

            if let error = error {
                self.close(peer, "payload read error: \(error)")
                return
            }
            if isComplete && (data == nil || data!.isEmpty) {
                self.close(peer, "closed during a message")
                return
            }

            var acc = accumulated
            if let data = data {
                acc.append(data)
            }

            let left = remaining - (data?.count ?? 0)
            if left > 0 {
                // Need more data
                self.readTCPPayload(from: peer, header: header, rawHeader: rawHeader,
                                    remaining: left, accumulated: acc)
            } else {
                // Full payload received
                self.processMessage(header: header, rawHeader: rawHeader, payload: acc, from: peer)
                if self.peers[peer.id] === peer { self.receiveTCPMessages(from: peer) }
            }
        }
    }

    /// Version check and decryption, then dispatch
    private func processMessage(header: ProtocolHeader, rawHeader: Data, payload: Data, from peer: Peer) {
        guard !peer.rejected else { return }   // turned away: closed in a moment
        guard header.version == ProtocolConstants.version else {
            Log.error(.net, "Receiver speaks protocol v\(header.version), this Mac app v\(ProtocolConstants.version) — update both apps")
            reject(peer, .versionMismatch)
            return
        }
        peer.lastHeard = CACurrentMediaTime()

        if MessageFlags(rawValue: header.flags).contains(.encrypted) {
            guard let session = peer.session else {
                refuseUnproven(peer, "sent an encrypted message before the handshake")
                return
            }
            do {
                let plaintext = try session.openControl(payload, aad: Data(rawHeader.prefix(ProtocolConstants.headerSize)))
                dispatchMessage(header: header, payload: plaintext, from: peer)
            } catch {
                // Changed on the way (someone in between), or a damaged connection
                Log.every(10, key: "failed-auth-\(peer.address)", .error, .net,
                          "Control message failed authentication — dropping connection")
                SecurityLog.record(every: 60, key: "failed-auth-\(peer.address)",
                                   "Closed: a message from ‘\(label(peer))’ at \(peer.address) failed authentication "
                                   + "(changed on the way, or a damaged connection)")
                close(peer, "a message failed authentication")
            }
            return
        }

        if peer.authenticated {
            // Only a PONG the receiver sent before it saw PAIR_ACCEPT may still be plaintext
            if header.type == MessageType.pong.rawValue { return }
            Log.every(10, key: "plain-after-\(peer.address)", .warning, .net,
                      "Unencrypted message type \(header.type) after authentication — dropping connection")
            SecurityLog.record(every: 60, key: "plain-after-\(peer.address)",
                               "Closed: ‘\(label(peer))’ at \(peer.address) got an unencrypted message after its proof "
                               + "(someone in between, or a damaged connection)")
            close(peer, "unencrypted after authentication")
            return
        }
        dispatchMessage(header: header, payload: payload, from: peer)
    }

    /// Dispatch a fully-received TCP message to the appropriate handler
    private func dispatchMessage(header: ProtocolHeader, payload: Data, from peer: Peer) {
        // Before authentication only the handshake and keepalives: anything else
        // (input, clipboard, an unknown type) closes the connection as a failed
        // handshake (D9; before, each was dropped with a line in the log)
        if !peer.authenticated && !MessageRules.allowedBeforeProof(header.type) {
            refuseUnproven(peer, "sent message type 0x\(String(header.type, radix: 16)) before proving who it is")
            return
        }
        guard let msgType = MessageType(rawValue: header.type) else {
            // From a newer PC, after its proof: ignored (PROTOCOL.md, versioning)
            Log.every(60, key: "unknown-type-\(header.type)", .warning, .net, "Unknown message type: \(header.type) (ignored)")
            return
        }

        // Every PC that shows a screen steers its own stream; only the one that
        // controls the Mac (D4: the one that shows the display; S2: the first) reaches it
        let shows = showing.contains(peer.id)
        let controls = shows && controlDevice != nil && controlDevice == peer.deviceId   // S6: either of its monitors
        switch msgType {
        case .hello:
            handleHello(payload, from: peer)
        case .who:
            tellWho(peer)
        case .ping:
            sendPong(to: peer, sequence: header.sequence, echoTimestamp: header.timestamp)
        case .pong:
            break   // lastHeard is updated for every message
        case .keyframeReq:
            if shows { onKeyframeRequest?(viewKey(peer)) }   // S4: of the screen it shows
        case .qualityReport:
            if shows { handleQualityReport(payload, from: peer) }
        case .rateFeedback:
            if shows, let feedback = RateFeedbackPayload.deserialize(from: payload) {
                onRateFeedback?(viewKey(peer), peer.screenKey, feedback)
            }
        case .inputEvent:
            // D6: only from the PC that controls the Mac, allowed, with mouse and keyboard
            if controls && peer.allowed && peer.rights.control {
                lastControlInput = CACurrentMediaTime()   // S3: it uses control (not free after a pause)
                handleInputEvent(payload, from: peer)
            } else {
                dropped(.input, from: peer)
            }
        case .clipboardData:
            if controls && peer.allowed && peer.rights.clipboard { handleClipboardData(payload) } else { dropped(.clipboard, from: peer) }
        case .receiverCaps:
            if let caps = ReceiverCapsPayload.deserialize(from: payload) { receivedCaps(caps, from: peer) }
        case .takeDisplay:
            if !shows && peer.allowed { takeDisplay(for: peer) }
        case .controlRequest:
            requestedControl(by: peer)   // S3: F9 on that PC
        case .watchRequest:
            if let request = WatchRequestPayload.deserialize(from: payload) { requestedWatch(by: peer, request) }   // S4
        case .keyReveal:
            handleKeyReveal(payload, from: peer)
        case .passwordShare:
            handlePasswordShare(payload, from: peer)
        case .pairConfirm:
            handlePairConfirm(payload, from: peer)
        case .disconnect:
            close(peer, "it said goodbye", deliberate: true)   // D8: its user ended the session
        default:
            Log.warning(.net, "Unhandled message type: \(msgType)")
        }
    }

    /// RECEIVER_CAPS: kept for its screen. A PC that shows one gets its video as
    /// it asked (parity, pacing), and the engine follows (pointer, refresh rate, size).
    private func receivedCaps(_ caps: ReceiverCapsPayload, from peer: Peer) {
        peer.caps = caps
        let parity = caps.flags & ReceiverCapsPayload.parity != 0
        let pacing = caps.flags & ReceiverCapsPayload.pacing != 0
        Log.info(.net, "Receiver capabilities: 0x\(String(caps.flags, radix: 16)) — parity "
                 + (parity ? "on" : "off") + ", pacing " + (pacing ? "on" : "off")
                 + ", screen \(caps.refreshHz) Hz"
                 + (caps.pixelsWide > 0 ? ", \(caps.pixelsWide)×\(caps.pixelsHigh) px at \(caps.scalePercent) %" : "")
                 + (caps.side != 0 ? ", " + ["", "right of", "left of", "above", "below"][Int(caps.side)]
                    + " its first monitor (\(caps.offset) pt along)" : "")   // S6
                 + " ('\(screenLabel(peer))')")
        guard showing.contains(peer.id) else { return }
        peer.channel?.apply(caps)
        if peer.screenAnnounced { onScreenCaps?(peer.screenKey, caps) } else { announceScreen(peer) }
    }

    private func handleInputEvent(_ payload: Data, from peer: Peer) {
        guard let event = InputEventPayload.deserialize(from: payload) else {
            return  // Silent fail — input events are high frequency
        }
        onInputEvent?(viewKey(peer), event)   // S4: on the screen it shows
    }

    private func handleQualityReport(_ payload: Data, from peer: Peer) {
        guard let report = QualityReportPayload.deserialize(from: payload) else {
            Log.error(.net, "Invalid QualityReport payload")
            return
        }
        countersLock.lock()
        if controller === peer {   // the window's numbers: the PC that controls the Mac
            counters.receiverRttMs = report.rttMs > 0 ? Double(report.rttMs) : nil
            counters.receiverLatencyMs = report.latencyUs > 0 ? Double(report.latencyUs) / 1000 : nil
            counters.receiverLossPercent = Double(report.packetLossPercent) / 100
        }
        // S5: every PC's, for the list of screens
        numbersByDevice[peer.screenKey] = ReceiverNumbers(rttMs: report.rttMs > 0 ? Double(report.rttMs) : nil,
                                                         latencyMs: report.latencyUs > 0 ? Double(report.latencyUs) / 1000 : nil,
                                                         lossPercent: Double(report.packetLossPercent) / 100,
                                                         at: CACurrentMediaTime())
        countersLock.unlock()
        onQualityReport?(viewKey(peer), peer.screenKey, report)
    }

    private func handleClipboardData(_ payload: Data) {
        guard !payload.isEmpty else { return }
        onClipboardData?(payload)
    }

    // ── Handshake (protocol v2, see SecureChannel.swift) ────────────────────

    private func handleHello(_ payload: Data, from peer: Peer) {
        guard peer.handshake == nil, !peer.authenticated, !peer.sawHello else {
            if peer.authenticated {
                Log.every(60, key: "repeated-hello-\(peer.id)", .warning, .net, "Ignoring repeated HELLO")
            } else {
                refuseUnproven(peer, "sent HELLO twice")
            }
            return
        }
        // Every receiver authenticates; a missing device ID is a broken receiver
        guard let hello = HelloPayload.deserialize(from: payload), !hello.deviceId.isEmpty else {
            Log.warning(.pairing, "Malformed HELLO — rejecting")
            reject(peer, .badHandshake)
            return
        }
        // D2: a PC that reads extensions says so after the 162 bytes
        var wantsIdentity = false
        var takesPassword = false
        var wantedMac: Data?
        var receiverApp = "0.1.0 or older"
        if !hello.extensionData.isEmpty {
            guard let ext = HandshakeExtension.parseHello(hello.extensionData) else {
                Log.warning(.pairing, "Malformed HELLO extension — rejecting")
                reject(peer, .badHandshake)
                return
            }
            wantsIdentity = ext.features & HandshakeExtension.featureMacIdentity != 0
            peer.canWait = ext.features & HandshakeExtension.featureDisplayHandoff != 0   // D4
            peer.managesRights = ext.features & HandshakeExtension.featureDeviceRights != 0   // D6
            peer.goodbye = ext.features & HandshakeExtension.featureGoodbye != 0
            peer.keptDisplayAware = ext.features & HandshakeExtension.featureKeptDisplay != 0   // D8
            peer.ownScreenAware = ext.features & HandshakeExtension.featureOwnScreen != 0   // SCREENS.md S2
            peer.controlAware = ext.features & HandshakeExtension.featureControl != 0      // SCREENS.md S3
            peer.watchAware = ext.features & HandshakeExtension.featureWatch != 0          // SCREENS.md S4
            peer.hubAware = ext.features & HandshakeExtension.featureHub != 0              // SCREENS.md S5
            takesPassword = ext.features & HandshakeExtension.featurePassword != 0
            peer.monitor = ext.monitor == 0 ? 0 : 1                                         // SCREENS.md S6
            wantedMac = ext.wantedMac
            receiverApp = ext.appVersion.isEmpty ? "unknown" : ext.appVersion
        }
        peer.sawHello = true
        peer.udpPort = hello.udpPort
        peer.deviceId = hello.deviceId
        let name = DeviceName.sanitized(hello.receiverName)
        peer.name = name.isEmpty ? "Windows PC" : name

        // D8: a PC looking for another Mac (at an old address of it, now this
        // Mac's) is told so, and nothing shows here: no request, no line
        if let wantedMac, let macId, wantedMac != macId {
            Log.every(30, key: "other-mac-\(peer.address)", .info, .pairing,
                      "'\(label(peer))' at \(peer.address) looks for another Mac: told so, nothing shown")
            countersLock.lock()
            counters.otherMacLookups += 1
            countersLock.unlock()
            reject(peer, .notThisMac, failure: false)
            return
        }

        var mode: HandshakeMode = pairingManager?.pairingKey(for: hello.deviceId) != nil ? .paired : .newPairing
        if mode == .newPairing && !peer.goodbye && takesPassword && asksForPassword(now: CACurrentMediaTime()) {
            mode = .password
            let wait = passwordGate.wait(now: CACurrentMediaTime())
            if wait > 0 {
                Log.every(10, key: "password-paused", .info, .pairing,
                          "'\(label(peer))' must wait: too many wrong passwords (\(Int(wait.rounded(.up))) s left)")
                reject(peer, .passwordPaused)
                return
            }
        }
        if peer.goodbye && mode == .newPairing {
            // D6: it wants to be forgotten, and this Mac does not know it (any more)
            Log.info(.pairing, "'\(label(peer))' asked to be forgotten: this Mac does not know it")
            reject(peer, .unknownDevice, failure: false)
            return
        }
        if mode == .newPairing {
            // All decided here, before any code exists: a PC that may not pair
            // now never opens its code prompt.
            let now = CACurrentMediaTime()
            if pairingWindow.expire(now: now) { pairingClosed() }
            // D5: only while the user opened pairing (or none is paired yet)
            guard pairingWindow.isOpen(now: now) else {
                noteUnknownAttempt(peer)
                reject(peer, .pairingClosed)
                return
            }
            // A PC before D4 could not wait once paired: no pairing for it while
            // no screen is free (another PC shows the display; it retries quietly)
            if !peer.canWait && !roomForANewScreen() {
                Log.info(.pairing, "'\(label(peer))' must wait: the display is shown on '\(occupantNames())' (busy)")
                reject(peer, .busy)
                return
            }
            // One pairing at a time, in order of arrival: the others hear "busy" and come back
            let slotFree = pairingPeerId.map { peers[$0] == nil } ?? true
            switch pairingQueue.arrive(deviceId: hello.deviceId, address: peer.address, now: now, slotFree: slotFree) {
            case .proceed:
                pairingPeerId = peer.id   // the pairing slot: this PC's until it pairs, fails or goes
            case .wait(let position):
                Log.every(10, key: "pairing-wait-\(peer.address)", .info, .pairing,
                          "'\(label(peer))' waits its turn to pair (\(position) in line)")
                reject(peer, .busy)
                return
            case .full:
                Log.every(10, key: "pairing-full-\(peer.address)", .info, .pairing,
                          "'\(label(peer))' must wait: \(PairingQueue.maxWaiting) PCs already wait to pair")
                reject(peer, .busy)
                return
            }
        }
        let ephemeral = P256.KeyAgreement.PrivateKey()
        var keyExchange = KeyExchangePayload()
        keyExchange.mode = mode
        keyExchange.publicKey = ephemeral.publicKey.x963Representation
        if wantsIdentity {
            keyExchange.extensionData = HandshakeExtension.encode(identity)
        }
        let keyExchangeBytes = keyExchange.serialize()

        // The whole HELLO is hashed: a receiver's extension cannot be removed unnoticed
        peer.handshake = Handshake(hello: hello, helloBytes: Data(payload), mode: mode, ephemeral: ephemeral,
                                   keyExchangeBytes: keyExchangeBytes)
        send(peer, .keyExchange, keyExchangeBytes)
        Log.info(.pairing, "HELLO from '\(label(peer))' at \(peer.address) (UDP port \(hello.udpPort), app \(receiverApp)) — "
                 + (mode == .paired ? "paired receiver, authenticating"
                    : mode == .password ? "new receiver: it needs the password" : "new receiver, pairing"))

        if showing.isEmpty { publishState(.pairing(label(peer))) }   // never over a PC that shows the display
    }

    /// This Mac, as KEY_EXCHANGE and I_AM say it
    private var identity: HandshakeExtension.Mac {
        HandshakeExtension.Mac(id: macId, name: macName, appVersion: AppInstance.appVersion,
                               features: (multiScreen ? HandshakeExtension.macFeatureSecondMonitor : 0)
                                   | (accessPassword?.verifier != nil ? HandshakeExtension.macFeaturePassword : 0))
    }

    /// WHO: a PC looking for Macs where discovery does not reach (another
    /// network) asks which Mac this is: what the Bonjour announcement says,
    /// nothing more. It hangs up then; nothing shows here.
    private func tellWho(_ peer: Peer) {
        guard !peer.sawHello, !peer.authenticated else { return }
        send(peer, .iAm, HandshakeExtension.encode(identity))
    }

    /// A new PC is asked for this Mac's password: there is one, and the Mac's
    /// user did not just click "Pair a new PC…" (which shows a code instead)
    private func asksForPassword(now: Double) -> Bool {
        accessPassword?.verifier != nil && pairingWindow.secondsLeft(now: now) == nil
    }

    /// PASSWORD_SHARE, after KEY_REVEAL: this Mac's share, and the keys both
    /// sides have if the PC knows the password (PasswordPairing). Nothing it
    /// is sent tells whether it does: its PAIR_CONFIRM shows it to this Mac.
    private func handlePasswordShare(_ payload: Data, from peer: Peer) {
        guard var hs = peer.handshake, hs.mode == .password, hs.keys == nil, payload.count == PasswordPairing.shareSize,
              let shared = hs.sharedSecret, let transcript = hs.transcript,
              let verifier = accessPassword?.verifier else {
            reject(peer, .badHandshake)
            return
        }
        do {
            let secret = P256.KeyAgreement.PrivateKey()
            let share = try PasswordPairing.share(secret, generator: PasswordPairing.generator(verifier: verifier,
                                                                                              transcriptHash: transcript))
            let agreed = try PasswordPairing.agree(secret, peerShare: payload)
            hs.keys = PasswordPairing.keys(sharedSecret: shared, agreed: agreed, transcript: transcript,
                                           pcShare: payload, macShare: share)
            peer.handshake = hs
            send(peer, .passwordShare, share)
        } catch {
            Log.warning(.pairing, "Invalid password share from '\(label(peer))' — rejecting")
            reject(peer, .badHandshake)
        }
    }

    /// Its PAIR_CONFIRM does not match: a wrong password, counted
    private func wrongPassword(_ peer: Peer) {
        let closed = passwordGate.failed(now: CACurrentMediaTime())
        let wait = Int(passwordGate.wait(now: CACurrentMediaTime()).rounded(.up))
        Log.warning(.pairing, "'\(label(peer))' at \(peer.address) gave a wrong password"
                    + (closed ? ": none is taken for \(wait) s" : ""))
        SecurityLog.record("Refused: ‘\(label(peer))’ at \(peer.address) gave a wrong password"
                           + (closed ? ". Too many: none is taken for \(wait) s" : ""))
        if closed {
            postDeviceNotice("Too many wrong passwords (the last from ‘\(label(peer))’ at \(peer.address)): no new PC "
                             + "can use the password for \(wait < 120 ? "\(wait) seconds" : "\(wait / 60) minutes").")
        }
        reject(peer, .wrongPassword, failure: true)
    }

    private func handleKeyReveal(_ payload: Data, from peer: Peer) {
        guard var hs = peer.handshake, hs.keys == nil, hs.transcript == nil,
              let reveal = KeyRevealPayload.deserialize(from: payload) else {
            reject(peer, .badHandshake)
            return
        }
        // The key must be the one committed to in HELLO (prevents code searching)
        guard KeySchedule.commitment(publicKey: reveal.publicKey) == hs.hello.commitment else {
            Log.warning(.pairing, "Receiver's key does not match its commitment — rejecting")
            reject(peer, .badHandshake)
            return
        }
        do {
            let shared = try KeySchedule.sharedSecret(privateKey: hs.ephemeral, peerPublicKey: reveal.publicKey)
            let transcript = KeySchedule.transcriptHash(hello: hs.helloBytes, keyExchange: hs.keyExchangeBytes,
                                                        keyReveal: reveal.publicKey)
            if hs.mode == .password {   // the keys come with its PASSWORD_SHARE, which follows
                hs.sharedSecret = shared
                hs.transcript = transcript
                peer.handshake = hs
                return
            }
            let pairingKey = hs.mode == .paired ? pairingManager?.pairingKey(for: hs.hello.deviceId) : nil
            let keys = KeySchedule.derive(sharedSecret: shared, pairingKey: pairingKey, transcriptHash: transcript)
            hs.keys = keys
            peer.handshake = hs
            if hs.mode == .newPairing {
                pairingManager?.beginRequest(deviceId: hs.hello.deviceId, deviceName: peer.name,
                                             address: peer.address, verificationCode: keys.verificationCode)
            }
        } catch {
            Log.warning(.pairing, "Invalid public key from receiver — rejecting")
            reject(peer, .badHandshake)
        }
    }

    private func handlePairConfirm(_ payload: Data, from peer: Peer) {
        guard var hs = peer.handshake, let keys = hs.keys,
              let confirm = PairConfirmPayload.deserialize(from: payload) else {
            reject(peer, .badHandshake)
            return
        }
        guard KeySchedule.verify(confirm.mac, key: keys.confirmWin, transcriptHash: keys.transcriptHash) else {
            if hs.mode == .password {
                wrongPassword(peer)
            } else if hs.mode == .paired {
                // Its key differs from ours (it reset, or it is not who it claims): pair again
                Log.warning(.pairing, "'\(label(peer))' failed authentication — it has to pair again")
                SecurityLog.record(every: 60, key: "proof-\(peer.address)",
                                   "Refused: ‘\(label(peer))’ at \(peer.address) did not prove its key "
                                   + "(it lost its pairing, or it is not that PC)")
                reject(peer, .unknownDevice)
            } else {
                Log.warning(.pairing, "Invalid pairing confirmation from '\(label(peer))'")
                SecurityLog.record(every: 60, key: "proof-\(peer.address)",
                                   "Refused: ‘\(label(peer))’ at \(peer.address) sent a pairing confirmation that does not match")
                reject(peer, .badHandshake)
            }
            return
        }

        if hs.mode == .paired {
            accept(peer, newlyPaired: false)
        } else if hs.mode == .password {
            // It knows the password: paired, as if its code had been approved here
            passwordGate.reset()
            guard accept(peer, newlyPaired: true, how: " with the password") else { return }
            pairingManager?.savePairing(deviceId: hs.hello.deviceId, deviceName: peer.name, pairingKey: keys.pairingKey)
            DispatchQueue.main.async { [weak self] in self?.unknownAttempt = nil }
        } else {
            hs.windowsConfirmed = true
            peer.handshake = hs
            pairingManager?.markWindowsConfirmed(deviceId: hs.hello.deviceId)
        }
    }

    /// The user approved or rejected a new pairing (called from the main thread)
    func resolvePairing(deviceId: String, approved: Bool) {
        networkQueue.async { [weak self] in
            guard let self, let id = self.pairingPeerId, let peer = self.peers[id],
                  let hs = peer.handshake, hs.hello.deviceId == deviceId, hs.mode == .newPairing else { return }
            if approved, hs.windowsConfirmed, let keys = hs.keys {
                self.pairingPeerId = nil
                guard self.accept(peer, newlyPaired: true) else { return }   // turned away: nothing stored
                self.pairingManager?.savePairing(deviceId: deviceId, deviceName: peer.name,
                                                 pairingKey: keys.pairingKey)
                // D5: one PC paired; the next one needs "Pair a new PC…" again
                self.pairingWindow.paired(name: peer.name)
                self.pairingClosed()
            } else {
                Log.info(.pairing, "Pairing with '\(self.label(peer))' rejected on the Mac")
                SecurityLog.record("Pairing turned down on the Mac (Not my PC): ‘\(self.label(peer))’ at \(peer.address)")
                self.reject(peer, .userRejected)
            }
        }
    }

    /// The receiver proved who it is: ConnectionPolicy decides what it gets (D4).
    /// False when it was turned away ("busy").
    @discardableResult
    private func accept(_ peer: Peer, newlyPaired: Bool, how: String = "") -> Bool {
        guard let hs = peer.handshake, let keys = hs.keys else { return false }
        let now = CACurrentMediaTime()
        // D6: what it may do, and whether the Mac's user wants to be asked first
        let rights = pairingManager?.permissions(for: peer.deviceId) ?? DevicePermissions()
        let mustAsk = !peer.goodbye && !newlyPaired && !rights.connectsOnItsOwn && !allowedRecently(peer.deviceId, now: now)
        if !mustAsk && !peer.goodbye {
            if screenDecision(for: peer) == .busy {
                // A PC before D4 cannot wait: turned away in a way it understands, it retries quietly
                Log.info(.net, "'\(label(peer))' must wait: the display is shown on '\(occupantNames())' (busy)")
                reject(peer, .busy)
                return false
            }
        }

        // Prove the transcript to the receiver and switch to encryption
        var acceptPayload = PairAcceptPayload()
        acceptPayload.newlyPaired = newlyPaired
        acceptPayload.mac = KeySchedule.confirmation(keys.confirmMac, transcriptHash: keys.transcriptHash)
        send(peer, .pairAccept, acceptPayload.serialize())   // last plaintext message

        peer.session = SecureSession(keys: keys)
        peer.handshake = nil
        if pairingPeerId == peer.id { pairingPeerId = nil }
        if newlyPaired { SecurityLog.record("Paired\(how): ‘\(label(peer))’ at \(peer.address)") }
        // Authenticated: a paired PC that was renamed is listed under its new name (written to
        // disk off this queue: it carries every PC's video, SCREENS.md S7)
        if !newlyPaired {
            let manager = pairingManager, device = hs.hello.deviceId, name = peer.name
            pairingSaves.async { manager?.updateName(deviceId: device, name: name) }
        }
        send(peer, .welcome, Data())
        Log.info(.pairing, "'\(label(peer))' authenticated — session encrypted")
        peer.rights = rights

        if peer.goodbye {
            // D6: it proved its key and asks to be forgotten: done, and said so
            let shown = label(peer)
            Log.info(.pairing, "'\(shown)' removed its pairing with this Mac")
            pairingManager?.unpair(deviceId: peer.deviceId, why: "at its own request (it proved its key)")
            postDeviceNotice("‘\(shown)’ removed its pairing with this Mac.")
            forget(peer)
            return true
        }
        if mustAsk {
            // D6: "ask me each time": authenticated, held until the Mac's user answers
            if !peer.managesRights, let refused = refusedLately[peer.deviceId], now - refused < refusalMemory {
                // A PC before D6 retries by itself: not asked again right after a "Not now"
                close(peer, "'Not now' on the Mac \(Int(now - refused)) s ago")
                return true
            }
            peer.askedSince = now
            if peer.managesRights { send(peer, .access, AccessPayload(state: .waiting).serialize()) }
            Log.info(.net, "'\(label(peer))' wants to connect: asking on the Mac")
            SecurityLog.record("Asking on the Mac: ‘\(label(peer))’ at \(peer.address) wants to connect")
            publishQuestion()
            publishConnected()
            return true
        }
        // S6: a second monitor's screen only with a screen for each PC (the PC was told in KEY_EXCHANGE;
        // this one connected as the Mac changed over). DISCONNECT: it does not come back by itself
        if peer.monitor != 0 && !multiScreen {
            dismiss(peer, "a second monitor needs a screen for each PC")
            return true
        }
        // S5: its screen was stopped on this Mac; a PC before D6 cannot be told and comes back by itself
        if !peer.managesRights, let stopped = stoppedLately[peer.deviceId], now - stopped < refusalMemory {
            close(peer, "its screen was stopped on this Mac \(Int(now - stopped)) s ago")
            return true
        }
        admitToDisplay(peer)
        return true
    }

    /// Allowed (D6): what D4 decides — show, replace itself, wait — and what it may do
    private func admitToDisplay(_ peer: Peer) {
        // Before it counts as allowed itself: a reconnect after a drop is not news
        let wasRecent = allowedRecently(peer.deviceId, now: CACurrentMediaTime(), besides: peer)
        peer.allowed = true
        peer.askedSince = nil
        if peer.managesRights { send(peer, .permissions, PermissionsPayload(peer.rights).serialize()) }
        switch screenDecision(for: peer) {
        case .show:
            activate(peer)
        case .replaceActive:
            // The same PC again (a network drop): the new connection takes over at once
            if let old = showing.compactMap({ peers[$0] }).first(where: { $0.screenKey == peer.screenKey && $0 !== peer }) {
                Log.info(.net, "'\(label(peer))' connected again: connection #\(peer.id) replaces #\(old.id)")
                activate(peer, replacing: old)
            } else {
                activate(peer)
            }
        case .standby:
            if multiScreen {
                tellWaiting(peer)
                Log.info(.net, "'\(label(peer))' waits: this Mac shows all the screens it can (\(occupantNames()))")
            } else if let showing = active {
                send(peer, .displayState, DisplayStatePayload(state: .inUse, otherName: label(showing)).serialize())
                Log.info(.net, "'\(label(peer))' waits: the display is shown on '\(label(showing))'")
            } else if let kept = kept.values.first {
                sendKept(to: peer)   // D8
                Log.info(.net, "'\(label(peer))' waits: the display is kept for '\(kept.name)' (it lost its connection)")
            }
        case .busy:
            // Allowed after a question, but it cannot wait (before D4) and the display is in use
            close(peer, "the display is in use and it cannot wait")
            return
        }
        let manager = pairingManager, device = peer.deviceId
        pairingSaves.async { manager?.markConnected(deviceId: device) }   // S7: the disk off the video's queue
        if !wasRecent {   // a reconnect after a network drop is not news
            Log.info(.net, "'\(label(peer))' connected: \(peer.rights.summary)")
            SecurityLog.record("Connected: ‘\(label(peer))’ at \(peer.address): \(peer.rights.summary)")
            postDeviceNotice("‘\(label(peer))’ connected: "
                             + "\(peer.rights.summary).")
        }
        publishConnected()
    }

    /// This PC shows a screen now; the engine makes (or resumes) it once the PC
    /// said its size (announceScreen). Every other PC learns what changed
    /// (`movedFrom` was told already). `replacing`: its own older connection (a
    /// network drop), whose place it takes.
    private func activate(_ peer: Peer, movedFrom: Peer? = nil, replacing old: Peer? = nil) {
        if kept[peer.screenKey] != nil {
            Log.info(.net, "'\(label(peer))' is back: it shows " + (multiScreen ? "its screen" : "the display") + " again")
            SecurityLog.record("Display back on ‘\(label(peer))’ (it had lost its connection)")
        }
        if multiScreen {
            kept[peer.screenKey] = nil
            publishKept()
        } else {
            setKept([:])   // D4: whoever shows the display now, it is not kept any more
        }
        var position = showing.count
        if let old {
            position = showing.firstIndex(of: old.id) ?? showing.count
            closeQuietly(old)
        }
        showing.insert(peer.id, at: min(position, showing.count))
        peer.screenAnnounced = false
        screenNames[peer.screenKey] = screenLabel(peer)   // S4: still known once it has gone
        defer { publishConnected() }   // D6: who shows the display
        // S3: who has control (one at a time: the PC that shows the display);
        // every PC that shows hears it (the newcomer too)
        let before = controlDevice
        ensureController(why: "")
        if controlDevice == before { tellControl() }
        controlScreenChanged(for: peer)   // S4: back with control, it shows its own screen
        viewersChanged(peer.screenKey)
        if multiScreen {
            tellWaiting()   // and to the PCs that wait, who shows now
        } else {
            for other in peers.values where other.authenticated && other.allowed && other.canWait && other.id != peer.id
                && other.id != movedFrom?.id {   // D6: a PC still asked about hears nothing yet
                send(other, .displayState, DisplayStatePayload(state: .inUse, otherName: label(peer)).serialize())
            }
        }
        announceScreen(peer)
        publishShowingState()
        tellScreens()     // S4: a screen more to watch; its own list
        tellWatchers()
    }

    // ── A screen for each PC (SCREENS.md S2; network queue) ─────────────────

    /// 1 = one PC at a time (D4), more = a screen for each PC. fallbackSize: a
    /// PC that says no size gets it; macScreenSize: this Mac's own screen, for
    /// a PC that shows it. Any thread. From more screens to fewer, the PCs that
    /// got theirs last wait again.
    func setScreens(max: Int, fallbackSize: (width: Int, height: Int), macScreenSize: (width: Int, height: Int)) {
        networkQueue.async { [weak self] in
            guard let self else { return }
            let wasMulti = self.multiScreen
            self.maxScreens = Swift.max(1, max)
            self.fallbackSize = fallbackSize
            self.macScreenSize = macScreenSize
            if !self.multiScreen {
                // S6: a PC's second monitor has no place with one PC at a time. Its
                // screen goes first (quietly: nobody else is told it is free), then
                // DISCONNECT: it does not come back by itself (its first monitor stays)
                for peer in self.peers.values where peer.monitor != 0 && peer.authenticated {
                    if let index = self.showing.firstIndex(of: peer.id) {
                        self.stopVideo(peer)
                        self.showing.remove(at: index)
                        self.removeScreen(peer.screenKey)
                    }
                    self.dismiss(peer, "this Mac shows one PC at a time now")
                }
            }
            while self.showing.count > self.maxScreens, let last = self.showing.last.flatMap({ self.peers[$0] }) {
                Log.info(.net, "'\(self.label(last))' waits: this Mac shows fewer screens now")
                self.stopVideo(last)
                self.showing.removeLast()
                self.removeScreen(last.screenKey)   // S6: its second monitor's screen is a screen of its own
                if self.multiScreen { self.tellWaiting(last) }
                else if last.canWait, let first = self.active {
                    self.send(last, .displayState, DisplayStatePayload(state: .inUse, otherName: self.label(first)).serialize())
                }
            }
            if !self.multiScreen && self.kept.count > 1 {
                self.setKept(self.kept.values.min(by: { $0.until < $1.until }).map { [$0.deviceId: $0] } ?? [:])
            }
            if !self.multiScreen {   // S4: one PC at a time: nobody watches another screen
                for peer in self.peers.values where peer.watching != nil {
                    self.endWatching(peer, .unavailable, why: "this Mac shows one PC at a time now")
                }
            }
            if self.multiScreen { self.admitWaiting() }
            let before = self.controlDevice
            self.ensureController(why: "")
            if wasMulti != self.multiScreen && self.controlDevice == before { self.tellControl() }
            self.publishConnected()
            self.publishShowingState()
            self.tellScreens()
        }
    }

    /// This PC shows this Mac's own screen: Mirror, or its own setting (Paired PCs)
    private func showsMac(_ peer: Peer) -> Bool { mirrorsMac || peer.rights.showsMacScreen }

    /// Its own screen or this Mac's (SCREENS.md S2): the engine makes the other
    private func showOtherScreen(_ peer: Peer) {
        guard peer.screenAnnounced else { return }   // asked for soon anyway
        peer.screenAnnounced = false
        stopVideo(peer)
        announceScreen(peer)
    }

    /// Mirror: every PC shows this Mac's own screen; off (Extend): a screen of
    /// its own, unless its setting says this Mac's. The PCs change over at
    /// once, connected. Any thread.
    func setMirrorsMac(_ on: Bool) {
        networkQueue.async { [weak self] in
            guard let self, self.mirrorsMac != on else { return }
            let shown = self.showing.compactMap { self.peers[$0] }
            let before = Set(shown.filter { self.showsMac($0) }.map(\.id))
            self.mirrorsMac = on
            for peer in shown where self.showsMac(peer) != before.contains(peer.id) { self.showOtherScreen(peer) }
            self.tellScreens()   // S4: whose screen others may watch
        }
    }

    /// Show, replace itself, wait or busy: with the screens there are, those
    /// kept (D8), and what the encoder can still carry
    private func screenDecision(for peer: Peer) -> ConnectionPolicy.AfterProof {
        let devices = showing.compactMap { peers[$0]?.screenKey }   // S6: a PC's second monitor is a screen of its own
        return ConnectionPolicy.afterProof(newcomerDevice: peer.deviceId, newcomerCanWait: peer.canWait,
                                           showing: devices, kept: keptDevices, maxScreens: maxScreens,
                                           fits: ScreenPlan.fits(screenSize(of: peer), besides: occupiedSizes()))
    }

    /// Could one more PC (size not said yet) get a screen now?
    private func roomForANewScreen() -> Bool {
        showing.count + keptDevices.count < maxScreens && ScreenPlan.fits(fallbackSize, besides: occupiedSizes())
    }

    /// The size its screen gets (ScreenPlan.size): this Mac's own screen's for a
    /// PC that shows it
    private func screenSize(of peer: Peer) -> (width: Int, height: Int) {
        // What it streams now (its resolution may be another one), else what it will get
        if peer.channel != nil, let now = screenParams[peer.screenKey] { return (Int(now.width), Int(now.height)) }
        if showsMac(peer) { return macScreenSize }
        return ScreenPlan.size(pixelsWide: Int(peer.caps?.pixelsWide ?? 0), pixelsHigh: Int(peer.caps?.pixelsHigh ?? 0),
                               scalePercent: Int(peer.caps?.scalePercent ?? 0), fallback: fallbackSize)
    }

    /// The screens shown and kept now
    private func occupiedSizes() -> [(width: Int, height: Int)] {
        showing.compactMap { peers[$0] }.map { screenSize(of: $0) } + kept.values.map(\.size)
    }

    /// The PCs that show a screen or have one kept: "PC A, PC B"
    private func occupantNames() -> String {
        (showing.compactMap { peers[$0] }.map { label($0) } + kept.values.sorted { $0.until < $1.until }.map(\.name))
            .joined(separator: ", ")
    }

    /// Asks the engine for this PC's screen. Its size comes in RECEIVER_CAPS
    /// right after PAIR_ACCEPT: a PC that has not said it yet gets a second (an
    /// app before step 1 never says it).
    private func announceScreen(_ peer: Peer) {
        guard showing.contains(peer.id), !peer.screenAnnounced else { return }
        if peer.caps == nil && !peer.screenWaited {
            peer.screenWaited = true
            networkQueue.asyncAfter(deadline: .now() + 1) { [weak self, weak peer] in
                guard let self, let peer, self.peers[peer.id] === peer else { return }
                self.announceScreen(peer)
            }
            return
        }
        peer.screenAnnounced = true
        onScreenShow?(ScreenRequest(deviceId: peer.screenKey, name: screenLabel(peer), caps: peer.caps,
                                    showsMacScreen: showsMac(peer), ownScreenAware: peer.ownScreenAware))
    }

    /// Who has the mouse and keyboard, to every PC that shows a screen:
    /// CONTROL_STATE to a PC that reads it (S3), and with a screen for each PC
    /// DISPLAY_STATE 7 (S2: the name of the PC that has control, also while it
    /// is away; "" = this one or nobody). A PC before S2 that reads
    /// PERMISSIONS (D6) hears "view only" while another one controls.
    private func tellControl() {
        for peer in showing.compactMap({ peers[$0] }) where peer.authenticated {
            if multiScreen && peer.ownScreenAware {
                let other = controlDevice == nil || controlDevice == peer.deviceId ? "" : controlName
                send(peer, .displayState, DisplayStatePayload(state: .ownScreen, otherName: other).serialize())
            } else if multiScreen && peer.managesRights && peer.allowed {
                send(peer, .permissions, PermissionsPayload(effectiveRights(peer)).serialize())
            }
            if peer.controlAware { send(peer, .controlState, controlState(for: peer).serialize()) }
        }
    }

    /// The rights a PC is told: with a screen for each PC, a PC before S2 that
    /// does not control the Mac hears "view only" (it has no other way to know)
    private func effectiveRights(_ peer: Peer) -> DevicePermissions {
        var rights = peer.rights
        if multiScreen && !peer.ownScreenAware && showing.contains(peer.id) && controlDevice != peer.deviceId {
            rights.control = false
        }
        return rights
    }

    // ── One PC controls, the others watch (SCREENS.md S3; network queue) ────

    /// What a PC that shows a screen hears about control now
    private func controlState(for peer: Peer) -> ControlStatePayload {
        guard let device = controlDevice else { return ControlStatePayload(state: .nobody) }
        if device == peer.deviceId { return ControlStatePayload(state: .here) }
        if peer.askedForControlSince != nil { return ControlStatePayload(state: .asking, otherName: controlName) }
        return ControlStatePayload(state: controller == nil ? .away : .other, otherName: controlName)
    }

    /// After the screens changed: who has control (ControlPolicy.next)
    private func ensureController(why: String) {
        let shown = showing.compactMap { peers[$0] }.filter(\.authenticated)
            .map { ControlPolicy.Shown(device: $0.deviceId, mayControl: $0.allowed && $0.rights.control) }
        let next = ControlPolicy.next(current: controlDevice, showing: shown, kept: keptDevices)
        if next != controlDevice { moveControl(to: next, why: why, byRequest: false) }
    }

    /// Control moves. byRequest: F9 on that PC or the Mac's user (a notice
    /// with "Give back"); otherwise it follows the screens (a PC left).
    private func moveControl(to device: String?, why: String, byRequest: Bool) {
        let old = controlDevice
        let oldName = controlName
        guard device != old else { return }
        let peer = device.flatMap { d -> Peer? in   // its first monitor's connection (S6)
            let shown = showing.compactMap { peers[$0] }.filter { $0.deviceId == d }
            return shown.first { $0.monitor == 0 } ?? shown.first
        }
        let fromScreen = controlScreen
        controlScreen = peer.map { viewKey($0) } ?? device   // S4: the screen it shows
        controlDevice = device
        controlName = peer.map { label($0) } ?? ""
        controlSince = CACurrentMediaTime()
        lastControlInput = controlSince
        if let peer, peer.askedForControlSince != nil { peer.askedForControlSince = nil }   // answered by this
        if device == nil {
            if old != nil { Log.info(.input, "Nobody has the mouse and keyboard now" + (why.isEmpty ? "" : " (\(why))")) }
        } else if old == nil && !byRequest {
            Log.info(.input, "'\(controlName)' has the mouse and keyboard")
        } else {
            Log.info(.input, "'\(controlName)' has the mouse and keyboard now"
                     + (old != nil ? " (from '\(oldName)'" + (why.isEmpty ? ")" : "; \(why))") : ""))
            // One PC at a time, control follows the display: D4 records that move
            if multiScreen {
                SecurityLog.record("Mouse and keyboard moved to ‘\(controlName)’"
                                   + (old != nil ? " from ‘\(oldName)’" : "") + (why.isEmpty ? "" : " (\(why))"))
            }
        }
        tellControl()
        publishQuestion()
        publishConnected()
        onControlMoved?(ControlMove(to: device, from: old, toScreen: controlScreen, fromScreen: fromScreen))
        tellScreens()   // S4: the lists say whose PC has control
        // The Mac's notice: between two PCs only (not the first PC, not "nobody");
        // one PC at a time, the display's notice says it
        guard let old, device != nil, multiScreen else {
            lastControlMove = nil
            return
        }
        let canGiveBack = byRequest && showing.compactMap({ peers[$0] }).contains {
            $0.deviceId == old && $0.allowed && $0.rights.control
        }
        let notice = ControlNotice(from: oldName, to: controlName, why: why, canGiveBack: canGiveBack, id: nextControlNoticeId)
        nextControlNoticeId += 1
        lastControlMove = canGiveBack ? (fromDevice: old, notice: notice) : nil
        DispatchQueue.main.async { [weak self] in
            self?.controlNotice = notice
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
                if self?.controlNotice == notice { self?.controlNotice = nil }
            }
        }
    }

    /// CONTROL_REQUEST: F9 on that PC
    private func requestedControl(by peer: Peer) {
        let now = CACurrentMediaTime()
        let idle = now - max(lastControlInput, controlSince)
        let answer = ControlPolicy.request(requester: peer.deviceId, mayControl: peer.allowed && peer.rights.control,
                                           asksFirst: peer.rights.askBeforeTakingControl,
                                           showsScreen: showing.contains(peer.id),
                                           controller: controlDevice, controllerConnected: controller != nil,
                                           idleSeconds: idle, freeAfter: controlFreeAfter)
        switch answer {
        case .already:
            if peer.controlAware { send(peer, .controlState, controlState(for: peer).serialize()) }
        case .noScreen:
            Log.every(10, key: "control-noscreen-\(peer.id)", .info, .input,
                      "'\(label(peer))' asked for the mouse and keyboard but shows no screen: ignored")
        case .notAllowed:
            Log.every(10, key: "control-refused-\(peer.id)", .info, .input,
                      "'\(label(peer))' asked for the mouse and keyboard: " + (peer.allowed ? "view only" : "not allowed yet"))
            SecurityLog.record(every: 60, key: "control-refused-\(peer.deviceId)",
                               "Refused: ‘\(label(peer))’ asked for the mouse and keyboard (view only)")
            if peer.controlAware { send(peer, .controlState, controlState(for: peer).serialize()) }
        case .takeNow:
            let free = ControlPolicy.isFree(controller: controlDevice, controllerConnected: controller != nil,
                                            idleSeconds: idle, freeAfter: controlFreeAfter)
            let why = controlDevice == nil ? "F9 on that PC"
                : controller == nil ? "F9 on that PC; ‘\(controlName)’ had lost its connection"
                : free && peer.rights.askBeforeTakingControl ? "F9 on that PC; ‘\(controlName)’ had not used them for \(Int(idle)) s"
                : "F9 on that PC"
            moveControl(to: peer.deviceId, why: why, byRequest: true)
        case .ask:
            guard peer.askedForControlSince == nil else { return }   // asked already
            peer.askedForControlSince = now
            if peer.controlAware { send(peer, .controlState, controlState(for: peer).serialize()) }
            Log.info(.input, "'\(label(peer))' wants the mouse and keyboard ('\(controlName)' has them): asking on the Mac")
            publishQuestion()
        }
    }

    /// The Mac's user answered "may this PC have the mouse and keyboard?" (main thread)
    func answerControl(peerId: Int, allow: Bool) {
        networkQueue.async { [weak self] in
            guard let self, let peer = self.peers[peerId], peer.askedForControlSince != nil else { return }
            if allow && self.showing.contains(peer.id) && peer.allowed && peer.rights.control {
                self.moveControl(to: peer.deviceId, why: "allowed on this Mac", byRequest: true)
            } else {
                self.keepControl(from: peer, why: allow ? "it no longer shows a screen" : "kept on this Mac")
            }
        }
    }

    /// Its question was answered no (or not at all): control stays where it is
    private func keepControl(from peer: Peer, why: String) {
        peer.askedForControlSince = nil
        Log.info(.input, "The mouse and keyboard stay" + (controlName.isEmpty ? "" : " with '\(controlName)'")
                 + ": '\(label(peer))' asked, \(why)")
        SecurityLog.record("Mouse and keyboard kept" + (controlName.isEmpty ? "" : " with ‘\(controlName)’")
                           + " (‘\(label(peer))’ asked; \(why))")
        if peer.controlAware && peers[peer.id] === peer {
            send(peer, .controlState, ControlStatePayload(state: .refused, otherName: controlName).serialize())
        }
        publishQuestion()
    }

    /// The Mac's "Give back" on the notice (main thread)
    func giveControlBack() {
        controlNotice = nil
        networkQueue.async { [weak self] in
            guard let self, let back = self.lastControlMove else { return }
            self.lastControlMove = nil
            guard let peer = self.showing.compactMap({ self.peers[$0] }).first(where: { $0.deviceId == back.fromDevice }),
                  peer.allowed, peer.rights.control else { return }
            self.moveControl(to: peer.deviceId, why: "Give back on this Mac", byRequest: false)
        }
    }

    /// Hides the notice (main thread)
    func dismissControlNotice() {
        controlNotice = nil
    }

    /// Free after this many seconds without input from the PC that has
    /// control (0: never by time). Any thread.
    func setControlFreeAfter(_ seconds: Double) {
        networkQueue.async { [weak self] in self?.controlFreeAfter = seconds }
    }

    /// Every session ended: nobody has control
    private func resetControl() {
        let old = controlDevice
        let oldScreen = controlScreen
        controlDevice = nil
        controlScreen = nil
        controlName = ""
        lastControlMove = nil
        if old != nil { onControlMoved?(ControlMove(to: nil, from: old, toScreen: nil, fromScreen: oldScreen)) }
        screenParams = [:]   // S4: every screen goes with the sessions
        publishConnected()
        DispatchQueue.main.async { [weak self] in self?.controlNotice = nil }
    }

    // ── The Mac as a hub (SCREENS.md S5) ────────────────────────────────────

    /// "Stop this screen" in the Mac's list (main thread): the PC's screen goes
    /// (its windows come to this Mac's screen), the PC is told and disconnected,
    /// and it connects again only when its user asks (Enter). A PC before D6
    /// cannot be told: it is turned away for 2 minutes. A screen kept for a PC
    /// that lost its connection goes at once.
    func stopScreen(deviceId: String) {
        networkQueue.async { [weak self] in
            guard let self else { return }
            var name: String?
            for peer in Array(self.peers.values) where peer.deviceId == deviceId && peer.authenticated {
                name = self.label(peer)
                self.stoppedLately[deviceId] = CACurrentMediaTime()
                let state: AccessPayload.State? = peer.hubAware ? .stopped : peer.managesRights ? .refused : nil
                if let state {
                    peer.rejected = true   // nothing more is read from it
                    self.send(peer, .access, AccessPayload(state: state).serialize())
                    self.networkQueue.asyncAfter(deadline: .now() + 0.2) { [weak self, weak peer] in
                        guard let self, let peer else { return }
                        self.close(peer, "its screen stopped on this Mac", deliberate: true)
                    }
                } else {
                    self.close(peer, "its screen stopped on this Mac", deliberate: true)
                }
            }
            for key in [deviceId, ScreenKey.of(device: deviceId, monitor: 1)] {   // S6: both of its screens
                guard let kept = self.kept[key] else { continue }   // away: its kept screen goes now
                name = name ?? kept.name
                self.kept[key] = nil
                self.publishKept()
                self.removeScreen(key)
                if self.multiScreen { self.admitWaiting() } else if self.showing.isEmpty { self.tellDisplayFree() }
                self.ensureController(why: "its screen stopped on this Mac")
            }
            guard let name else { return }
            Log.info(.net, "'\(name)': its screen stopped on this Mac")
            SecurityLog.record("Screen of ‘\(name)’ stopped on this Mac: disconnected until its user connects again")
        }
    }

    /// "Give the mouse and keyboard to …" in the Mac's list (main thread)
    func giveControl(to deviceId: String) {
        networkQueue.async { [weak self] in
            guard let self, let peer = self.showing.compactMap({ self.peers[$0] }).first(where: { $0.deviceId == deviceId }),
                  peer.authenticated, peer.allowed, peer.rights.control,
                  self.controlDevice != deviceId else { return }
            self.moveControl(to: deviceId, why: "given on this Mac", byRequest: false)
        }
    }

    /// "Stop" on this Mac's own screen in the list: every PC that watches it
    /// shows its own screen again (main thread)
    func stopWatchers(of screen: String) {
        networkQueue.async { [weak self] in
            guard let self else { return }
            for peer in self.peers.values where peer.watching == screen {
                self.endWatching(peer, .gone, why: "stopped on this Mac")
            }
        }
    }

    // ── Watching another screen (SCREENS.md S4; network queue) ──────────────

    /// The screen a PC shows: its own (its device ID), or the one it watches
    private func viewKey(_ peer: Peer) -> String { peer.watching ?? peer.screenKey }

    /// "PC A", or "PC A · 2" for its second monitor's screen (S6)
    private func screenLabel(_ peer: Peer) -> String { ScreenKey.label(label(peer), key: peer.screenKey) }

    /// The PCs that show this screen now, each with its channel
    private func viewers(of screen: String) -> [Peer] {
        showing.compactMap { peers[$0] }.filter { $0.authenticated && $0.channel != nil && viewKey($0) == screen }
    }

    /// Its number in SCREEN_LIST, given out once per screen in this run
    private func screenNumber(_ screen: String) -> UInt32 {
        if let number = screenNumbers[screen] { return number }
        let number = nextScreenNumber
        nextScreenNumber += 1
        screenNumbers[screen] = number
        return number
    }

    /// The name of the screen's PC, or this Mac's
    private func screenName(_ screen: String) -> String {
        if screen == WatchPolicy.macScreenKey { return macName }
        if let owner = showingPeer(screen) { return screenLabel(owner) }
        return kept[screen]?.name ?? screenNames[screen] ?? "another PC"
    }

    /// "‘PC A’'s screen" / "this Mac's screen", for the log and the security record
    private func screenText(_ screen: String) -> String {
        screen == WatchPolicy.macScreenKey ? "this Mac's screen" : "‘\(screenName(screen))’'s screen"
    }

    private func screenKind(_ screen: String) -> ScreenListPayload.Screen.Kind {
        screen == WatchPolicy.macScreenKey ? .mac : .pc
    }

    /// Its size: as it streams, else as it will be made
    private func screenSize(ofScreen screen: String) -> (width: Int, height: Int) {
        if let params = screenParams[screen] { return (Int(params.width), Int(params.height)) }
        if screen == WatchPolicy.macScreenKey { return macScreenSize }
        if let owner = showingPeer(screen) { return screenSize(of: owner) }
        return kept[screen]?.size ?? fallbackSize
    }

    /// The other PCs' screens this PC may choose, in the order they came (WatchPolicy)
    private func watchableScreens(for peer: Peer) -> [String] {
        let shown = showing.compactMap { peers[$0] }.filter(\.authenticated).map {
            WatchPolicy.Shown(device: $0.screenKey, owner: $0.deviceId, watchAware: $0.watchAware,
                              showsMacScreen: showsMac($0))
        }
        return WatchPolicy.watchable(by: peer.deviceId, shown: shown)   // S6: neither of its own screens
    }

    /// WATCH_REQUEST: another screen, or its own again
    private func requestedWatch(by peer: Peer, _ request: WatchRequestPayload) {
        let wanted: String? = request.screenId == 0 ? nil
            : screenNumbers.first(where: { $0.value == request.screenId })?.key ?? ""
        let answer = WatchPolicy.request(wanted: wanted, viewer: peer.screenKey,
                                         mayWatch: peer.allowed && peer.rights.watchesOthers, multiScreen: multiScreen,
                                         showsScreen: showing.contains(peer.id) && peer.channel != nil,
                                         watchable: watchableScreens(for: peer))
        let what = wanted.flatMap { $0.isEmpty ? nil : screenText($0) } ?? "screen #\(request.screenId)"
        switch answer {
        case .own:
            if peer.watching != nil { endWatching(peer, .own, why: "back to its own on that PC") } else { sendWatchState(peer) }
        case .watch(let screen):
            startWatching(peer, screen)
        case .refused:
            Log.info(.net, "'\(label(peer))' asked to watch \(what): not allowed on this Mac")
            SecurityLog.record(every: 30, key: "watch-refused-\(peer.deviceId)",
                               "Refused: ‘\(label(peer))’ asked to watch \(what) (not allowed to watch other screens)")
            if peer.watching != nil {
                endWatching(peer, .refused, why: "not allowed on this Mac")
            } else {
                send(peer, .watchState, WatchStatePayload(state: .refused).serialize())
            }
        case .unavailable:
            Log.info(.net, "'\(label(peer))' asked to watch \(what): "
                     + (!multiScreen ? "this Mac shows one PC at a time" : !showing.contains(peer.id) ? "it shows no screen"
                        : "no such screen now"))
            send(peer, .watchState, WatchStatePayload(state: .unavailable).serialize())   // what it shows stays
        }
    }

    /// This PC shows `screen` now, from that screen's next keyframe
    private func startWatching(_ peer: Peer, _ screen: String) {
        let old = peer.watching
        guard old != screen else { return sendWatchState(peer) }
        peer.watching = screen
        screenNames[screen] = screenName(screen)
        switchChannel(peer, to: screen)
        sendWatchState(peer)
        Log.info(.net, "'\(label(peer))' watches \(screenText(screen))" + (old.map { " (before: \(screenText($0)))" } ?? ""))
        SecurityLog.record("‘\(label(peer))’ watches \(screenText(screen))")
        watchChanged(peer, from: old ?? peer.screenKey, to: screen)
    }

    /// It shows its own screen again: `state` says why (own, refused, gone,
    /// too slow, unavailable). quiet: its video stops anyway (it no longer
    /// shows a screen, or it left): no START_STREAM for its own
    private func endWatching(_ peer: Peer, _ state: WatchStatePayload.State, why: String, quiet: Bool = false) {
        guard let old = peer.watching else { return }
        peer.watching = nil
        let connected = peers[peer.id] === peer && peer.authenticated
        if connected && !quiet { switchChannel(peer, to: peer.screenKey) }
        if connected {
            send(peer, .watchState, WatchStatePayload(state: state, kind: screenKind(old), screenId: screenNumber(old),
                                                      name: screenName(old)).serialize())
        }
        Log.info(.net, "'\(label(peer))' stopped watching \(screenText(old)) (\(why))")
        SecurityLog.record("‘\(label(peer))’ stopped watching \(screenText(old)) (\(why))")
        watchChanged(peer, from: old, to: peer.screenKey, controlFollows: connected && !quiet)
    }

    /// After a PC changed the screen it shows: who shows what, the lists, the owners
    private func watchChanged(_ peer: Peer, from old: String, to new: String, controlFollows: Bool = true) {
        if controlFollows { controlScreenChanged(for: peer) }
        viewersChanged(old)
        viewersChanged(new)
        updateMacScreen()
        tellScreens()
        tellWatchers()
        publishConnected()
    }

    /// Its channel shows `screen` now: that screen's size (START_STREAM), then
    /// its frames from its next keyframe (asked for at once, merged with the
    /// other PCs' requests). A screen still being made sends START_STREAM to it
    /// when it starts (startVideo).
    private func switchChannel(_ peer: Peer, to screen: String) {
        guard let channel = peer.channel else { return }
        channel.needsKeyframe = true
        guard let params = screenParams[screen] else { return }
        channel.width = params.width
        channel.height = params.height
        channel.fps = params.fps
        channel.bitrate = params.bitrate
        send(peer, .startStream, channel.startPayload.serialize())
        onKeyframeRequest?(screen)
    }

    /// WATCH_STATE: what it shows now
    private func sendWatchState(_ peer: Peer) {
        guard let screen = peer.watching else {
            return send(peer, .watchState, WatchStatePayload(state: .own).serialize())
        }
        send(peer, .watchState, WatchStatePayload(state: .watching, kind: screenKind(screen), screenId: screenNumber(screen),
                                                  name: screenName(screen)).serialize())
    }

    /// The PC that has control shows another screen: what it held is let go
    /// on the old one; the pointer and the keyboard focus go to the new one
    private func controlScreenChanged(for peer: Peer) {
        guard controlDevice == peer.deviceId, peer.monitor == 0, showing.contains(peer.id) else { return }   // S6: its first
        let screen = viewKey(peer)
        guard screen != controlScreen else { return }
        let old = controlScreen
        controlScreen = screen
        Log.info(.input, "The mouse and keyboard of '\(label(peer))' work on \(screenText(screen)) now")
        onControlMoved?(ControlMove(to: peer.deviceId, from: peer.deviceId, toScreen: screen, fromScreen: old))
    }

    /// The engine: who shows this screen now (its bitrate, its keyframes)
    private func viewersChanged(_ screen: String) {
        let shown = showing.compactMap { peers[$0] }.filter(\.authenticated)
        let ownerShows = shown.contains { $0.screenKey == screen && $0.watching == nil }
        let watchers = shown.filter { $0.watching == screen }.map(\.screenKey)
        onViewers?(screen, ownerShows, watchers)
    }

    /// This Mac's own screen streams while a PC watches it
    private func updateMacScreen() {
        let wanted = peers.values.contains { $0.watching == WatchPolicy.macScreenKey }
        guard wanted != macScreenWanted else { return }
        macScreenWanted = wanted
        if !wanted { screenParams[WatchPolicy.macScreenKey] = nil }
        Log.info(.net, wanted ? "This Mac's screen is watched: it streams" : "Nobody watches this Mac's screen: it stops")
        onMacScreen?(wanted)
    }

    /// A screen went (its PC left for good, was forgotten, did not come back):
    /// the engine removes it; the PCs that watched it show their own again
    private func removeScreen(_ screen: String) {
        onScreenRemove?(screen)
        screenParams[screen] = nil
        for peer in peers.values where peer.watching == screen {
            endWatching(peer, .gone, why: "that screen went: its PC left")
        }
        tellScreens()
    }

    /// SCREEN_LIST to every PC that shows a screen and reads it, when its
    /// list changed: the screens it may watch (none if it may not)
    private func tellScreens() {
        let shown = showing.compactMap { peers[$0] }.filter(\.authenticated)
        for peer in shown where peer.watchAware {
            var list = ScreenListPayload(mayWatch: multiScreen && peer.allowed && peer.rights.watchesOthers)
            if list.mayWatch {
                for screen in watchableScreens(for: peer) + [WatchPolicy.macScreenKey] {
                    let size = screenSize(ofScreen: screen)
                    var state: UInt8 = 0
                    if controlDevice == ScreenKey.device(of: screen) { state |= ScreenListPayload.Screen.controls }
                    if peer.watching == screen { state |= ScreenListPayload.Screen.watching }
                    let watchers = shown.filter { $0.watching == screen }.count
                    list.screens.append(ScreenListPayload.Screen(
                        id: screenNumber(screen), kind: screenKind(screen), state: state, watchers: UInt8(min(watchers, 255)),
                        width: UInt16(clamping: size.width), height: UInt16(clamping: size.height), name: screenName(screen)))
                }
            }
            let data = list.serialize()
            guard data != peer.lastScreenList else { continue }
            peer.lastScreenList = data
            send(peer, .screenList, data)
        }
    }

    /// SCREEN_WATCHERS to every PC whose watchers changed; the Mac's window too
    private func tellWatchers() {
        let shown = showing.compactMap { peers[$0] }.filter(\.authenticated)
        for owner in shown where owner.watchAware {
            let names = shown.filter { $0.watching == owner.screenKey }.map { screenLabel($0) }.sorted()
            if owner.lastWatchers == names || (owner.lastWatchers == nil && names.isEmpty) { continue }
            owner.lastWatchers = names
            send(owner, .screenWatchers, ScreenWatchersPayload(names: names).serialize())
        }
        var map: [String: [String]] = [:]
        for peer in shown { if let screen = peer.watching { map[screen, default: []].append(screenLabel(peer)) } }
        for key in map.keys { map[key]?.sort() }
        DispatchQueue.main.async { [weak self] in
            if self?.watchers != map { self?.watchers = map }
        }
    }

    /// The engine: this PC's link is far slower than the others' for the
    /// screen it watches (ViewerRates): its own screen again. Any thread.
    func watcherTooSlow(deviceId: String, screen: String) {
        networkQueue.async { [weak self] in
            guard let self else { return }
            for peer in self.peers.values where peer.screenKey == deviceId && peer.watching == screen {
                self.endWatching(peer, .tooSlow, why: "its connection is too slow for that screen")
            }
        }
    }

    /// The PCs waiting for a screen (or only `peer`): the Mac is full, and who
    /// has the screens (a PC before S2 that can wait hears "in use by")
    private func tellWaiting(_ only: Peer? = nil) {
        guard multiScreen else { return }
        let names = occupantNames()
        for peer in only.map({ [$0] }) ?? waitingPeers() {
            if peer.ownScreenAware {
                send(peer, .displayState, DisplayStatePayload(state: .full, otherName: names).serialize())
            } else if peer.canWait {
                send(peer, .displayState, DisplayStatePayload(state: .inUse, otherName: names).serialize())
            }
        }
    }

    /// Authenticated and allowed, without a screen: in order of arrival
    private func waitingPeers() -> [Peer] {
        peers.values.filter { $0.authenticated && $0.allowed && !$0.goodbye && !showing.contains($0.id) }
            .sorted { $0.id < $1.id }
    }

    /// A screen came free: the PCs that wait get one, oldest first, while there is room
    private func admitWaiting() {
        guard multiScreen else { return }
        for peer in waitingPeers() where screenDecision(for: peer) == .show {
            Log.info(.net, "'\(label(peer))' gets a screen now")
            activate(peer)
        }
        tellWaiting()
    }

    /// Moves the display to another authenticated PC (its user pressed Enter,
    /// or the Mac's "Move back"). The PC that had it keeps its connection.
    private func moveDisplay(to peer: Peer, askedOnTheMac: Bool) {
        guard peers[peer.id] === peer, peer.authenticated, !showing.contains(peer.id) else { return }
        let old = active
        if let old {
            stopVideo(old)
            showing.removeAll { $0 == old.id }
            if old.canWait {
                send(old, .displayState, DisplayStatePayload(state: .movedTo, otherName: label(peer)).serialize())
            } else {
                // A PC before D4 cannot wait: it reconnects, and is turned away while the other shows
                closeQuietly(old)
            }
        }
        Log.info(.net, "The display moves to '\(label(peer))'" + (old.map { " from '\(label($0))'" } ?? "")
                 + (askedOnTheMac ? " (Move back on the Mac)" : " (asked on that PC)"))
        SecurityLog.record("Display moved to ‘\(label(peer))’" + (old.map { " from ‘\(label($0))’" } ?? "")
                           + (askedOnTheMac ? " (Move back on the Mac)" : " (Enter on that PC)"))
        activate(peer, movedFrom: old)
        // A short notice on the Mac, with "Move back" while the other PC waits
        guard let old, !askedOnTheMac else { return }
        let notice = HandoffNotice(from: label(old), to: label(peer), canMoveBack: peers[old.id] != nil, id: nextNoticeId)
        nextNoticeId += 1
        lastHandoff = notice.canMoveBack ? (fromPeer: old.id, notice: notice) : nil
        DispatchQueue.main.async { [weak self] in
            self?.handoff = notice
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
                if self?.handoff == notice { self?.handoff = nil }
            }
        }
    }

    /// The Mac's "Move back" on the notice (main thread)
    func moveDisplayBack() {
        handoff = nil
        networkQueue.async { [weak self] in
            guard let self, let back = self.lastHandoff else { return }
            self.lastHandoff = nil
            guard let peer = self.peers[back.fromPeer] else { return }
            self.moveDisplay(to: peer, askedOnTheMac: true)
        }
    }

    /// Hides the notice (main thread)
    func dismissHandoff() {
        handoff = nil
    }

    /// The PC the display could move back to has gone: the notice goes too
    private func dropHandoff(ifFrom peer: Peer) {
        guard let back = lastHandoff, back.fromPeer == peer.id else { return }
        lastHandoff = nil
        DispatchQueue.main.async { [weak self] in
            if self?.handoff == back.notice { self?.handoff = nil }
        }
    }

    /// Refuse the handshake and close the connection once the reason is out
    private func reject(_ peer: Peer, _ reason: PairRejectReason, failure: Bool? = nil) {
        guard !peer.rejected else { return }
        peer.rejected = true
        send(peer, .pairReject, PairRejectPayload(reason: reason).serialize())
        if pairingPeerId == peer.id { pairingAttemptFailed(by: peer) }
        // Only a handshake that went wrong counts against the address: at once,
        // since a peer that hangs up on PAIR_REJECT is gone before the close below
        if failure ?? (reason == .badHandshake || reason == .unknownDevice) {
            noteFailure(peer)
        }
        networkQueue.asyncAfter(deadline: .now() + 0.2) { [weak self, weak peer] in
            guard let self, let peer else { return }
            self.close(peer, "rejected (\(reason))")
        }
    }

    /// D9: a connection that broke the protocol before proving who it is (a
    /// message that is not part of the handshake, an unknown type, bytes of
    /// another protocol, a message too large): closed at once and counted
    /// against its address, with one line a minute in the security record
    private func refuseUnproven(_ peer: Peer, _ why: String) {
        Log.every(10, key: "unproven-\(peer.address)", .warning, .net,
                  "Connection #\(peer.id) from \(peer.address) \(why): closed")
        SecurityLog.record(every: 60, key: "unproven-\(peer.address)", "Refused: a connection from \(peer.address) \(why)")
        peer.rejected = true   // its close is a line every 10 s too, however often it comes back
        close(peer, why, failure: true)
    }

    /// A failed handshake counts against the address; the fifth in a minute makes it wait
    private func noteFailure(_ peer: Peer) {
        if policy.recordFailure(address: peer.address, now: CACurrentMediaTime()) {
            SecurityLog.record("Refused: \(peer.address) failed \(ConnectionPolicy.failuresBeforePause) times "
                               + "in a minute and waits \(Int(policy.pauseFor)) s", mirror: true)
        }
    }

    /// How long an address that failed too often waits (the loopback test shortens it). Any thread.
    func setFailurePause(_ seconds: Double) {
        networkQueue.async { [weak self] in self?.policy.pauseFor = seconds }
    }

    // ── Pairing only when the user asks for it (DEVICES.md D5) ───────────────

    /// "Pair a new PC…": unknown PCs may pair for `seconds`, until one is paired. Any thread.
    func openPairing(for seconds: Double = PairingWindow.duration) {
        networkQueue.async { [weak self] in
            guard let self else { return }
            self.pairingWindow.open(now: CACurrentMediaTime(), for: seconds)
            self.pairingOpenUntil = Date().addingTimeInterval(seconds)
            Log.info(.pairing, "Pairing open for \(Int(seconds)) s, until a PC is paired")
            SecurityLog.record("Pairing opened for \(Int(seconds)) s (Pair a new PC…)")
            self.publishPairingStatus()
        }
        DispatchQueue.main.async { [weak self] in self?.unknownAttempt = nil }   // the user acted on it
    }

    /// No PC paired yet (the first start): open until one is. Any thread.
    func openPairingUntilPaired() {
        networkQueue.async { [weak self] in
            guard let self else { return }
            self.pairingWindow.openUntilPaired()
            self.pairingOpenUntil = nil
            Log.info(.pairing, "No PC paired yet: pairing is open until one is")
            SecurityLog.record("Pairing open until the first PC pairs (no PC is paired yet)")
            self.publishPairingStatus()
        }
    }

    /// Close pairing now (any thread). A pairing on screen may still finish.
    func closePairing() {
        networkQueue.async { [weak self] in
            guard let self, self.pairingWindow.isOpen(now: CACurrentMediaTime()) else { return }
            self.pairingWindow.close()
            self.pairingClosed()
        }
    }

    /// Hides the "unknown PC" line (main thread)
    func dismissUnknownAttempt() {
        unknownAttempt = nil
    }

    /// The pairing on screen ended without a pairing (wrong code, cancelled,
    /// timed out, "Not my PC"): five of them close pairing
    private func pairingAttemptFailed(by peer: Peer) {
        pairingPeerId = nil
        pairingManager?.cancelRequest()
        let closes = pairingWindow.attemptFailed()
        SecurityLog.record("A pairing did not finish: ‘\(label(peer))’ at \(peer.address) "
                           + "(\(pairingWindow.failures) of \(PairingWindow.maxFailures) failed attempts)")
        if closes {
            pairingClosed()
        } else if pairingWindow.isOpen(now: CACurrentMediaTime()) {
            Log.info(.pairing, "Pairing with '\(label(peer))' did not finish (\(pairingWindow.failures) of "
                     + "\(PairingWindow.maxFailures) failed attempts)")
            publishPairingStatus()
        }
    }

    /// The window just closed: whoever waits hears so when it comes back
    private func pairingClosed() {
        pairingQueue.clear()
        pairingClosedAt = Date()
        switch pairingWindow.lastClosed {
        case .paired(let name):
            Log.info(.pairing, "Pairing closed: '\(name)' is paired")
            SecurityLog.record("Pairing closed: ‘\(name)’ is paired")
        case .failures:
            Log.warning(.pairing, "Pairing closed after \(PairingWindow.maxFailures) failed attempts")
            SecurityLog.record("Pairing closed after \(PairingWindow.maxFailures) failed attempts")
        case .timeUp:
            Log.info(.pairing, "Pairing closed: its time is up")
            SecurityLog.record("Pairing closed: its time is up")
        case .byUser:
            Log.info(.pairing, "Pairing closed on the Mac")
            SecurityLog.record("Pairing closed on the Mac")
        case .never: break
        }
        publishPairingStatus()
    }

    private func publishPairingStatus() {
        let now = CACurrentMediaTime()
        let open = pairingWindow.isOpen(now: now)
        let status = PairingStatus(open: open,
                                   until: open ? pairingOpenUntil : nil,
                                   closed: pairingWindow.lastClosed,
                                   closedAt: open ? nil : pairingClosedAt)
        DispatchQueue.main.async { [weak self] in self?.pairingStatus = status }
    }

    /// An unknown PC while pairing is closed: a quiet line on the Mac, no dialog
    private func noteUnknownAttempt(_ peer: Peer) {
        Log.every(30, key: "unknown-\(peer.address)", .info, .pairing,
                  "An unknown PC ('\(label(peer))' at \(peer.address)) tried to connect: pairing is closed")
        SecurityLog.record(every: 60, key: "unknown-\(peer.address)",
                           "Refused: an unknown PC (‘\(label(peer))’ at \(peer.address)): pairing is closed")
        let name = peer.name, address = peer.address
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if var last = self.unknownAttempt, last.name == name, last.address == address {
                last.count += 1
                last.at = Date()
                self.unknownAttempt = last
            } else {
                self.unknownAttempt = UnknownAttempt(name: name, address: address, at: Date(), count: 1)
            }
        }
    }

    // ── What each PC may do (DEVICES.md D6) ─────────────────────────────────

    enum DroppedKind { case input, clipboard }

    /// A message this PC may not send now: dropped and counted
    private func dropped(_ kind: DroppedKind, from peer: Peer) {
        countersLock.lock()
        switch kind {
        case .input: counters.inputDropped += 1
        case .clipboard: counters.clipboardDropped += 1
        }
        countersLock.unlock()
        let why = !peer.allowed ? "not allowed yet" : !showing.contains(peer.id) ? "it does not show the display"
            : controlDevice != peer.deviceId ? "another PC has the mouse and keyboard"
            : kind == .input ? "view only" : "no clipboard"
        Log.every(10, key: "dropped-\(kind)-\(peer.id)", .info, .input,
                  "Dropped \(kind == .input ? "input" : "clipboard") from '\(label(peer))': \(why)")
    }

    /// Its permissions changed on the Mac: applied at once (any thread)
    func permissionsChanged(deviceId: String) {
        networkQueue.async { [weak self] in
            guard let self, let rights = self.pairingManager?.permissions(for: deviceId) else { return }
            for peer in self.peers.values where peer.deviceId == deviceId && peer.authenticated {
                let before = self.showsMac(peer)
                peer.rights = rights
                let screenChanged = self.showsMac(peer) != before
                if !rights.watchesOthers && peer.watching != nil {   // S4
                    self.endWatching(peer, .refused, why: "not allowed any more on this Mac")
                }
                if peer.managesRights && peer.allowed {
                    self.send(peer, .permissions, PermissionsPayload(self.effectiveRights(peer)).serialize())
                }
                if screenChanged && self.showing.contains(peer.id) { self.showOtherScreen(peer) }
            }
            // S3: view only now: control goes to the next PC; allowed now and nobody has it: to this one
            let before = self.controlDevice
            self.ensureController(why: "its settings changed on this Mac")
            if self.controlDevice == before { self.tellControl() }
            self.tellScreens()   // S4: may it watch now; its screen listed for others or not
            self.tellWatchers()
        }
    }

    /// A PC got another name on this Mac: what the window says about it (any thread)
    func namesChanged() {
        networkQueue.async { [weak self] in
            guard let self else { return }
            for peer in self.showing.compactMap({ self.peers[$0] }) { self.screenNames[peer.screenKey] = self.screenLabel(peer) }
            if let controller = self.controller { self.controlName = self.label(controller) }
            self.publishShowingState()
            self.publishConnected()
            self.tellControl()
            self.tellScreens()
        }
    }

    /// Forgotten on the Mac (after PairingManager.unpair): every connection
    /// of that PC is told and closed at once (any thread)
    func forget(deviceId: String) {
        networkQueue.async { [weak self] in
            guard let self else { return }
            for peer in Array(self.peers.values) where peer.deviceId == deviceId { self.forget(peer) }
            for key in [deviceId, ScreenKey.of(device: deviceId, monitor: 1)] where self.kept[key] != nil {   // D8, S6
                self.kept[key] = nil   // it will not come back
                self.publishKept()
                self.removeScreen(key)
                if self.multiScreen { self.admitWaiting() } else if self.showing.isEmpty { self.tellDisplayFree() }
                self.ensureController(why: "forgotten on this Mac")   // S3: control was kept for it
            }
            self.allowedLately[deviceId] = nil
            self.refusedLately[deviceId] = nil
        }
    }

    /// S6: DISCONNECT: a PC's second monitor that has no place on this Mac does
    /// not come back by itself. The PC hangs up on it; closed here after a
    /// second otherwise. Not at once: closing with its messages unread would
    /// reset the connection, and the PC would lose the DISCONNECT still in its
    /// buffer (it may be busy with the handshake's keys)
    private func dismiss(_ peer: Peer, _ why: String) {
        guard peers[peer.id] === peer else { return }
        peer.rejected = true   // nothing more is read from it
        Log.info(.net, "Connection #\(peer.id) ('\(screenLabel(peer))'): \(why) — DISCONNECT")
        send(peer, .disconnect, Data())
        networkQueue.asyncAfter(deadline: .now() + 1.0) { [weak self, weak peer] in
            guard let self, let peer else { return }
            self.close(peer, why, deliberate: true)
        }
    }

    /// FORGOTTEN to a PC that understands it, then closed (within a second: once sent)
    private func forget(_ peer: Peer) {
        guard peers[peer.id] === peer else { return }
        if peer.authenticated && (peer.managesRights || peer.goodbye) {
            peer.rejected = true   // nothing more is read from it
            send(peer, .forgotten, Data()) { [weak self, weak peer] in
                guard let self, let peer else { return }
                self.close(peer, "forgotten on the Mac", deliberate: true)
            }
            // Should the send never complete, it is closed anyway
            networkQueue.asyncAfter(deadline: .now() + 0.5) { [weak self, weak peer] in
                guard let self, let peer else { return }
                self.close(peer, "forgotten on the Mac", deliberate: true)
            }
        } else {
            close(peer, "forgotten on the Mac", deliberate: true)
        }
    }

    /// The Mac's user answered "may this PC connect?" (main thread)
    func answerConnection(peerId: Int, allow: Bool) {
        networkQueue.async { [weak self] in
            guard let self, let peer = self.peers[peerId], peer.askedSince != nil else { return }
            if allow {
                Log.info(.net, "'\(self.label(peer))' allowed on the Mac")
                SecurityLog.record("Allowed on the Mac: ‘\(self.label(peer))’")
                self.admitToDisplay(peer)
                self.publishQuestion()
            } else {
                self.refuseConnection(peer, why: "'Not now' on the Mac")
            }
        }
    }

    /// The Mac's user answered "may this PC take the display?" (main thread)
    func answerDisplay(peerId: Int, allow: Bool) {
        networkQueue.async { [weak self] in
            guard let self, let peer = self.peers[peerId], peer.askedForDisplaySince != nil else { return }
            if allow {
                peer.askedForDisplaySince = nil
                Log.info(.net, "The display may move to '\(self.label(peer))' (allowed on the Mac)")
                self.moveDisplay(to: peer, askedOnTheMac: false)
                self.publishQuestion()
            } else {
                self.keepDisplay(from: peer, why: "kept on the Mac")
            }
        }
    }

    private func refuseConnection(_ peer: Peer, why: String) {
        peer.askedSince = nil
        refusedLately[peer.deviceId] = CACurrentMediaTime()
        Log.info(.net, "'\(label(peer))' may not connect now: \(why)")
        SecurityLog.record("Not allowed: ‘\(label(peer))’ (\(why))")
        if peer.managesRights {
            peer.rejected = true
            send(peer, .access, AccessPayload(state: .refused).serialize())
            networkQueue.asyncAfter(deadline: .now() + 0.2) { [weak self, weak peer] in
                guard let self, let peer else { return }
                self.close(peer, "not allowed: \(why)")
            }
        } else {
            close(peer, "not allowed: \(why)")
        }
        publishQuestion()
        publishConnected()
    }

    /// TAKE_DISPLAY from an allowed PC: at once, or the Mac's user is asked first
    private func takeDisplay(for peer: Peer) {
        if multiScreen {
            // S2: every PC gets a screen while there is room; when the Mac is full it waits
            if screenDecision(for: peer) == .show { activate(peer) } else { tellWaiting(peer) }
            return
        }
        guard peer.rights.askBeforeTakingDisplay else {
            moveDisplay(to: peer, askedOnTheMac: false)
            return
        }
        guard peer.askedForDisplaySince == nil else { return }   // asked already
        peer.askedForDisplaySince = CACurrentMediaTime()
        if peer.managesRights {
            send(peer, .displayState, DisplayStatePayload(state: .asking, otherName: active.map { label($0) } ?? "").serialize())
        }
        Log.info(.net, "'\(label(peer))' wants the display: asking on the Mac")
        publishQuestion()
    }

    private func keepDisplay(from peer: Peer, why: String) {
        peer.askedForDisplaySince = nil
        Log.info(.net, "The display stays" + (active.map { " on '\(label($0))'" } ?? "") + ": \(why)")
        SecurityLog.record("Display kept" + (active.map { " on ‘\(label($0))’" } ?? "") + " (\(why))")
        if peer.managesRights && peers[peer.id] === peer {
            send(peer, .displayState, DisplayStatePayload(state: .kept, otherName: active.map { label($0) } ?? "").serialize())
        }
        publishQuestion()
    }

    /// Allowed in a session that is still on (another connection than `besides`),
    /// or that ended less than `askGraceSeconds` ago
    private func allowedRecently(_ deviceId: String, now: Double, besides: Peer? = nil) -> Bool {
        if peers.values.contains(where: { $0.deviceId == deviceId && $0.allowed && $0 !== besides }) { return true }
        if let ended = allowedLately[deviceId], now - ended < askGraceSeconds { return true }
        return false
    }

    /// The oldest question waiting for the Mac's user
    private func publishQuestion() {
        let waiting = peers.values.compactMap { peer -> (Double, DeviceQuestion)? in
            let name = label(peer)
            if let since = peer.askedSince {
                return (since, DeviceQuestion(peerId: peer.id, deviceId: peer.deviceId, name: name,
                                              address: peer.address, kind: .connect))
            }
            if let since = peer.askedForDisplaySince {
                return (since, DeviceQuestion(peerId: peer.id, deviceId: peer.deviceId, name: name,
                                              address: peer.address, kind: .takeDisplay(from: active.map { label($0) } ?? "")))
            }
            if let since = peer.askedForControlSince {   // S3
                return (since, DeviceQuestion(peerId: peer.id, deviceId: peer.deviceId, name: name,
                                              address: peer.address, kind: .takeControl(from: controlName)))
            }
            return nil
        }
        let first = waiting.min(by: { $0.0 < $1.0 })?.1
        DispatchQueue.main.async { [weak self] in
            if self?.question != first { self?.question = first }
        }
    }

    private func publishConnected() {
        var connected: [String: ConnectedDevice] = [:]
        for peer in peers.values where peer.authenticated && !peer.goodbye && !peer.deviceId.isEmpty {
            var entry = connected[peer.deviceId] ?? ConnectedDevice()
            entry.showsDisplay = entry.showsDisplay || showing.contains(peer.id)
            entry.waitingForApproval = entry.waitingForApproval || peer.askedSince != nil
            if let screen = peer.watching {   // S4
                entry.watching = screen == WatchPolicy.macScreenKey ? "this Mac's" : "‘\(screenName(screen))’'s"
            }
            connected[peer.deviceId] = entry
        }
        let controlling = controlDevice
        let away = controlDevice != nil && controller == nil
        DispatchQueue.main.async { [weak self] in
            if self?.connectedDevices != connected { self?.connectedDevices = connected }
            if self?.controllerDeviceId != controlling { self?.controllerDeviceId = controlling }
            if self?.controllerAway != away { self?.controllerAway = away }
        }
    }

    private func postDeviceNotice(_ text: String) {
        let notice = DeviceNotice(text: text, at: Date(), id: nextDeviceNoticeId)
        nextDeviceNoticeId += 1
        DispatchQueue.main.async { [weak self] in self?.deviceNotice = notice }
    }

    /// Hides the connection notice (main thread)
    func dismissDeviceNotice() {
        deviceNotice = nil
    }

    // ── Heartbeat (Phase 15) and deadlines (D4) ─────────────────────────────

    /// Once a second: pings for authenticated PCs, deadlines for the others
    private func startHousekeeping() {
        guard housekeepingTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: networkQueue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in self?.housekeeping() }
        timer.resume()
        housekeepingTimer = timer
    }

    private func housekeeping() {
        let now = CACurrentMediaTime()
        if pairingWindow.expire(now: now) { pairingClosed() }   // D5: its two minutes are up
        expireKept(now: now)                                     // D8
        // D6: questions nobody answered
        for peer in Array(peers.values) {
            if let since = peer.askedSince, now - since > askWithin { refuseConnection(peer, why: "no answer on the Mac") }
            if let since = peer.askedForDisplaySince, now - since > 60 { keepDisplay(from: peer, why: "no answer on the Mac") }
            if let since = peer.askedForControlSince, now - since > ControlPolicy.askWithinSeconds {
                keepControl(from: peer, why: "no answer on this Mac")   // S3
            }
        }
        for peer in Array(peers.values) {
            if peer.authenticated {
                if now - peer.lastHeard > heartbeatTimeout {
                    Log.warning(.net, "Heartbeat timeout — '\(label(peer))' not responding (\(Int(now - peer.lastHeard))s)")
                    close(peer, "no answer")
                } else if now - peer.lastPing >= heartbeatInterval {
                    peer.lastPing = now
                    send(peer, .ping, Data())
                }
            } else if case .expired(let why) = ConnectionPolicy.deadline(openedAt: peer.openedAt, sawHello: peer.sawHello,
                                                                         waitingForUser: peer.waitingForUser, now: now) {
                close(peer, why, failure: peer.sawHello)
            }
        }
        tellScreens()   // S4: sent only when a PC's list changed
    }

    // ── Streaming (SCREENS.md S2: a video channel for each PC that shows a screen) ──

    /// The engine made (or resumed) this PC's screen: its video begins with
    /// START_STREAM. Again for a channel that runs: the new parameters (a
    /// capture restarted, maybe at another size); the receiver rebuilds its
    /// decoder and asks for a keyframe. Any thread.
    func startStreaming(deviceId: String, width: Int, height: Int, fps: Int, bitrate: Int) {
        networkQueue.async { [weak self] in
            self?.startVideo(deviceId: deviceId, width: width, height: height, fps: fps, bitrate: bitrate)
        }
    }

    /// The PC with this device ID that shows a screen now
    private func showingPeer(_ deviceId: String) -> Peer? {
        showing.compactMap { peers[$0] }.first { $0.screenKey == deviceId }   // S6: by screen key
    }

    private func startVideo(deviceId: String, width: Int, height: Int, fps: Int, bitrate: Int) {
        // S4: the screen's stream; the PCs that watch it get its size, and its frames from the next keyframe
        var params = StartStreamPayload()
        params.width = UInt32(width)
        params.height = UInt32(height)
        params.fps = UInt32(fps)
        params.bitrate = UInt32(bitrate)
        screenParams[deviceId] = params
        for watcher in showing.compactMap({ peers[$0] }) where watcher.authenticated && watcher.watching == deviceId {
            // Only when it waits for this stream or its size changed: its PC coming back is no news to a watcher
            guard let channel = watcher.channel,
                  channel.needsKeyframe || channel.width != params.width || channel.height != params.height else { continue }
            switchChannel(watcher, to: deviceId)
        }
        viewersChanged(deviceId)   // a screen made again learns who shows it
        if deviceId == WatchPolicy.macScreenKey { return }   // only watched
        guard let peer = showingPeer(deviceId), let host = peer.host, peer.authenticated else {
            Log.info(.net, "Not streaming: that PC no longer shows a screen")
            return
        }
        if peer.watching != nil { return }   // S4: it watches another screen; its own waits for it
        if let channel = peer.channel {
            channel.width = UInt32(width)
            channel.height = UInt32(height)
            channel.fps = UInt32(fps)
            channel.bitrate = UInt32(bitrate)
            send(peer, .startStream, channel.startPayload.serialize())
            Log.info(.net, "Stream parameters re-sent to '\(label(peer))': \(width)×\(height)")
            return
        }
        // Open the UDP channel to the receiver
        let udpParams = NWParameters.udp
        udpParams.allowLocalEndpointReuse = true
        let port = peer.udpPort
        let udp = NWConnection(host: host, port: NWEndpoint.Port(rawValue: port)!, using: udpParams)
        udp.stateUpdateHandler = { state in
            if case .ready = state {
                Log.info(.net, "UDP channel ready → \(host):\(port)")
            }
        }
        udp.start(queue: networkQueue)
        let channel = VideoChannel(udp: udp, width: width, height: height, fps: fps, bitrate: bitrate,
                                   startTime: CACurrentMediaTime())
        if let caps = peer.caps { channel.apply(caps) }
        peer.channel = channel
        countersLock.lock()
        pacers[deviceId] = channel.pacer
        countersLock.unlock()
        send(peer, .startStream, channel.startPayload.serialize())
        publishShowingState()
        Log.info(.net, "Streaming started: \(width)×\(height) @ \(fps) FPS to '\(label(peer))'")
    }

    /// Video to this PC stops (it stays connected); STOP_STREAM unless it is gone
    private func stopVideo(_ peer: Peer, sendStop: Bool = true) {
        if peer.watching != nil { endWatching(peer, .own, why: "it no longer shows a screen", quiet: true) }   // S4
        guard let channel = peer.channel else { return }
        if sendStop && peer.authenticated && peers[peer.id] === peer { send(peer, .stopStream, Data()) }
        channel.udp.cancel()
        peer.channel = nil
        countersLock.lock()
        if pacers[peer.screenKey] === channel.pacer {
            pacers[peer.screenKey] = nil
            channelRates[peer.screenKey] = nil
        }
        countersLock.unlock()
    }

    // ── Send Video Frame ────────────────────────────────────────────────────

    /// Send an H.264 Annex B frame of a screen (its key: the device ID of its
    /// PC, or WatchPolicy.macScreenKey) to every PC that shows it, over each
    /// one's UDP channel (fragmented if needed), encrypted for each on its own
    /// (S4). `frameData` must start with FrameTimingPrefix.size reserved bytes
    /// (H264Converter reservedPrefix) — they are filled in here. Called on
    /// VideoToolbox's callback thread; the work runs on the network queue,
    /// which owns the channels and their sequence counters.
    func sendVideoFrame(deviceId screen: String, frameData: Data, isKeyframe: Bool, timing: FrameTiming) {
        networkQueue.async { [weak self] in
            guard let self else { return }
            for peer in self.viewers(of: screen) {
                guard let channel = peer.channel, let session = peer.session else { continue }
                if channel.needsKeyframe {   // it switched to this screen: from its keyframe on
                    guard isKeyframe else { continue }
                    channel.needsKeyframe = false
                }
                self.sendVideoFrame(frameData, isKeyframe: isKeyframe, timing: timing, channel: channel, session: session,
                                    deviceId: peer.screenKey)
            }
        }
    }

    private func sendVideoFrame(_ frameData: Data, isKeyframe: Bool, timing: FrameTiming,
                                channel: VideoChannel, session: SecureSession, deviceId: String) {
        guard frameData.count > FrameTimingPrefix.size else { return }

        let frameSeq = channel.frameSequence
        channel.frameSequence &+= 1

        // ── Phase 16: per-frame timestamps for the receiver's latency breakdown
        var prefix = FrameTimingPrefix()
        prefix.frameSequence = frameSeq
        prefix.flags = timing.captureIsReal ? FrameTimingPrefix.flagCaptureTimeValid : 0
        prefix.captureUs = timing.captureUs
        prefix.encodeStartUs = timing.encodeStartUs
        prefix.encodeEndUs = timing.encodeEndUs
        prefix.sendUs = HostClock.nowUs()

        var frame = frameData
        frame.replaceSubrange(frame.startIndex..<frame.startIndex + FrameTimingPrefix.size,
                              with: prefix.serialize())

        let timestamp = UInt64((CACurrentMediaTime() - channel.startTime) * 1_000_000)
        var flags = MessageFlags.timing
        if isKeyframe { flags.insert(.keyframe) }

        // Datagrams are built (numbered, encrypted) here in order, then sent
        // at once or paced
        var datagrams: [Data] = []
        var parityPackets = 0

        if frame.count <= ProtocolConstants.maxFragmentPayload && !channel.sendParity {
            // ── Single packet ───────────────────────────────────────────
            datagrams.append(encryptedPacket(type: .videoFrame, flags: flags, timestamp: timestamp,
                                             payload: frame, session: session, channel: channel))
        } else {
            // ── Fragmented (also one fragment of one: parity refers to fragments)
            let maxDataPerFragment = ProtocolConstants.maxFragmentPayload
            let fragmentCount = (frame.count + maxDataPerFragment - 1) / maxDataPerFragment

            for i in 0..<fragmentCount {
                let offset = frame.startIndex + i * maxDataPerFragment
                let end = min(offset + maxDataPerFragment, frame.endIndex)

                var fragHeader = FragmentHeader()
                fragHeader.frameSequence = frameSeq
                fragHeader.fragmentIndex = UInt16(i)
                fragHeader.fragmentTotal = UInt16(fragmentCount)

                var payload = Data(capacity: 8 + end - offset)
                payload.append(fragHeader.serialize())
                payload.append(frame[offset..<end])
                datagrams.append(encryptedPacket(type: .videoFragment, flags: flags, timestamp: timestamp,
                                                 payload: payload, session: session, channel: channel))
            }

            // ── Parity after the data: rebuilds a lost fragment per group ──
            if channel.sendParity {
                let groups = FrameParity.groupCount(fragments: fragmentCount)
                for group in 0..<groups {
                    var header = ParityHeader()
                    header.frameSequence = frameSeq
                    header.fragmentTotal = UInt16(fragmentCount)
                    header.groupIndex = UInt16(group)
                    header.groupCount = UInt16(groups)
                    header.frameBytes = UInt32(frame.count)
                    var payload = header.serialize()
                    payload.append(FrameParity.parity(of: frame, fragmentSize: maxDataPerFragment,
                                                      group: group, groups: groups))
                    datagrams.append(encryptedPacket(type: .videoParity, flags: flags, timestamp: timestamp,
                                                     payload: payload, session: session, channel: channel))
                }
                parityPackets = groups
            }
        }

        if channel.pacePackets && datagrams.count > PacingPlan.burst {
            channel.pacer.send(datagrams, over: channel.udp)
        } else {
            for packet in datagrams { channel.udp.send(content: packet, completion: .contentProcessed { _ in }) }
        }
        let packets = datagrams.count
        let bytes = datagrams.reduce(0) { $0 + $1.count }

        let sendLatencyMs = prefix.sendUs >= timing.encodeEndUs
            ? Double(prefix.sendUs - timing.encodeEndUs) / 1000 : 0
        countersLock.lock()
        counters.packetsSent += UInt64(packets)
        counters.parityPacketsSent += UInt64(parityPackets)
        counters.bytesSent += UInt64(bytes)
        counters.framesSent += 1
        let now = CACurrentMediaTime()
        sendRate.record(at: now, bytes: bytes)
        channelRates[deviceId, default: RateMeter()].record(at: now, bytes: bytes)
        sendLatencies.add(sendLatencyMs)
        countersLock.unlock()
    }

    /// header ‖ counter(8, big-endian) ‖ AES-GCM(payload) ‖ tag.
    /// Header and counter are authenticated as associated data.
    private func encryptedPacket(type: MessageType, flags: MessageFlags, timestamp: UInt64,
                                 payload: Data, session: SecureSession, channel: VideoChannel) -> Data {
        var header = ProtocolHeader()
        header.type = type.rawValue
        header.flags = flags.union(.encrypted).rawValue
        header.sequence = channel.nextPacketSequence()
        header.timestamp = timestamp
        header.payloadLength = UInt32(ProtocolConstants.udpCounterSize + payload.count + PacketCipher.tagSize)

        let counter = session.nextVideoCounter()
        var packet = header.serialize()
        withUnsafeBytes(of: counter.bigEndian) { packet.append(contentsOf: $0) }
        packet.append(session.sealVideo(payload, counter: counter, aad: packet))
        return packet
    }

    // ── Stats ───────────────────────────────────────────────────────────────

    /// Thread-safe copy of the counters, with rates over the last second
    func statsSnapshot() -> NetworkStats {
        countersLock.lock()
        defer { countersLock.unlock() }
        var snapshot = counters
        snapshot.sendMbps = sendRate.megabitsPerSecond(now: CACurrentMediaTime())
        snapshot.sendLatency = sendLatencies.summary()
        snapshot.pacingSpreadUs = pacers.values.map { $0.averageSpreadUs() }.max() ?? 0
        return snapshot
    }

    /// SCREENS.md S5: what each connected PC reported in the last 6 s, by device ID. Any thread.
    func receiverNumbers() -> [String: ReceiverNumbers] {
        countersLock.lock()
        defer { countersLock.unlock() }
        let now = CACurrentMediaTime()
        return numbersByDevice.filter { now - $0.value.at < 6 }
    }

    private func resetCounters() {
        countersLock.lock()
        counters = NetworkStats()
        numbersByDevice = [:]
        sendRate.reset()
        channelRates = [:]
        sendLatencies.reset()
        countersLock.unlock()
    }

    /// What this PC's channel sent in the last second (headers and parity included),
    /// for its screen's bitrate governor (step 6)
    func sendMbps(deviceId: String) -> Double {
        countersLock.lock()
        defer { countersLock.unlock() }
        return channelRates[deviceId]?.megabitsPerSecond(now: CACurrentMediaTime()) ?? 0
    }

    /// How long this PC's paced frames take to leave, for its SENDER_STATS (µs; 0: none paced)
    func pacingSpreadUs(deviceId: String) -> Double {
        countersLock.lock()
        defer { countersLock.unlock() }
        return pacers[deviceId]?.averageSpreadUs() ?? 0
    }

    /// Phase 16: sender-side performance of a screen, for the diagnostics
    /// overlay of every PC that shows it (S4)
    func sendSenderStats(deviceId screen: String, _ stats: SenderStatsPayload) {
        let payload = stats.serialize()
        networkQueue.async { [weak self] in
            guard let self else { return }
            for peer in self.viewers(of: screen) { self.send(peer, .senderStats, payload) }
        }
    }

    /// Diagnostics: runs `probe` on the network queue (tests: is it responsive?)
    func probeNetworkQueue(_ probe: @escaping () -> Void) {
        networkQueue.async(execute: probe)
    }

    // ── Pointer (docs/SMOOTHNESS.md, step 1) ────────────────────────────────

    /// Pointer image on a screen, for every PC that shows it and draws the
    /// pointer itself (S4: its watchers too). Any thread.
    func sendCursorShape(deviceId screen: String, _ shape: CursorShapePayload) {
        let payload = shape.serialize()
        networkQueue.async { [weak self] in
            guard let self else { return }
            for peer in self.viewers(of: screen) { self.send(peer, .cursorShape, payload) }
        }
    }

    /// Pointer moved on the Mac, as seen on a screen, for every PC that shows it. Any thread.
    func sendCursorPosition(deviceId screen: String, _ position: CursorPositionPayload) {
        let payload = position.serialize()
        networkQueue.async { [weak self] in
            guard let self else { return }
            for peer in self.viewers(of: screen) { self.send(peer, .cursorPosition, payload) }
        }
    }

    // ── Control Messages ────────────────────────────────────────────────────

    /// Send on a PC's TCP control channel (network queue only: the encryption
    /// counter must advance in send order). Encrypted once authenticated;
    /// handshake messages are plaintext with a CRC.
    private func send(_ peer: Peer, _ type: MessageType, _ payload: Data, sequence: UInt32? = nil,
                      then: (() -> Void)? = nil) {
        var header = ProtocolHeader()
        header.type = type.rawValue
        if let sequence {
            header.sequence = sequence
        } else {
            peer.sequence += 1
            header.sequence = peer.sequence
        }
        header.timestamp = HostClock.nowUs()

        var data: Data
        if let session = peer.session {
            header.flags = MessageFlags.encrypted.rawValue
            header.payloadLength = UInt32(payload.count + PacketCipher.tagSize)
            data = header.serialize()   // CRC 0: the tag authenticates header + payload
            data.append(session.sealControl(payload, aad: data))
        } else {
            // Before PAIR_ACCEPT only the handshake and keepalives (D9): a mistake
            // elsewhere must never put input, clipboard or names on the wire in plaintext
            guard MessageRules.plaintextAllowed(type) else {
                Log.every(10, key: "plaintext-\(type)", .error, .net, "Not sending \(type) before the session is encrypted")
                return
            }
            header.payloadLength = UInt32(payload.count)
            data = header.serialize()
            data.append(payload)
            let crc = CRC32.compute(data)
            data.replaceSubrange(24..<28, with: withUnsafeBytes(of: crc.littleEndian) { Data($0) })
        }

        peer.connection.send(content: data, completion: .contentProcessed { error in
            if let error = error {
                Log.every(5, key: "tcp-send-error", .warning, .net, "TCP send error: \(error)")
            }
            then?()   // on the network queue: the connection runs there
        })
    }

    /// PONG carries our clock in the header and echoes the PING's timestamp
    /// in the payload — the receiver derives RTT and the Mac↔PC clock offset.
    private func sendPong(to peer: Peer, sequence: UInt32, echoTimestamp: UInt64) {
        var payload = Data()
        payload.appendLE(echoTimestamp)
        send(peer, .pong, payload, sequence: sequence)
    }

    // ── Clipboard ───────────────────────────────────────────────────────────

    /// Send clipboard text to the PC that controls the Mac (S2; D4: the one that shows the display)
    func sendClipboardData(_ data: Data) {
        // Called from the main thread; connection state lives on networkQueue
        networkQueue.async { [weak self] in
            guard let self = self, let peer = self.controller, peer.authenticated, peer.channel != nil,
                  peer.rights.clipboard else { return }   // D6
            self.send(peer, .clipboardData, data)
        }
    }
}
