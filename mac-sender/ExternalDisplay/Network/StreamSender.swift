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
    case listening
    case pairing(String)      // peer connected, waiting for PIN / HMAC verification
    case connected(String)    // peer name (authenticated)
    case streaming(String)    // peer name
    case error(String)

    var displayText: String {
        switch self {
        case .idle:             return "Idle"
        case .listening:        return "Listening on port \(AppInstance.tcpPort)…"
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

/// A handshake in progress, until it is accepted
fileprivate struct Handshake {
    var hello: HelloPayload
    var helloBytes: Data              // exactly as received, extension included: part of the transcript
    var mode: HandshakeMode
    var ephemeral: P256.KeyAgreement.PrivateKey
    var keyExchangeBytes: Data
    var keys: SessionKeys? = nil      // after KEY_REVEAL
    var windowsConfirmed = false      // new pairing: Windows entered the code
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

final class StreamSender: ObservableObject {

    // ── Published state (main thread) ───────────────────────────────────────

    @Published var state: SenderState = .idle
    /// The display just moved to another PC (D4); nil after a while
    @Published private(set) var handoff: HandoffNotice?
    /// Whether unknown PCs may pair now (D5)
    @Published private(set) var pairingStatus = PairingStatus()
    /// The last unknown PC that tried to connect while pairing was closed (D5)
    @Published private(set) var unknownAttempt: UnknownAttempt?

    /// Counters are updated per packet on the network queue and read by the UI
    /// through statsSnapshot() — never published per packet (that was ~3,600
    /// main-thread dispatches per second at 40 Mbps).
    private var counters = NetworkStats()
    private var sendRate = RateMeter()
    private var sendLatencies = RollingWindow(capacity: 120)
    private let countersLock = NSLock()

    // ── Network objects (networkQueue) ──────────────────────────────────────

    private var tcpListener: NWListener?
    private var udpConnection: NWConnection?       // to the active PC while streaming

    private let networkQueue = DispatchQueue(
        label: "com.externaldisplay.network",
        qos: .userInteractive
    )

    // ── Connections (D4; networkQueue) ──────────────────────────────────────

    private var peers: [Int: Peer] = [:]
    private var nextPeerId = 1
    private var activeId: Int?                     // the PC that shows the display
    private var active: Peer? { activeId.flatMap { peers[$0] } }
    private var pairingPeerId: Int?                // the one new PC pairing: from its HELLO (its request shows after KEY_REVEAL)
    private var pairingWindow = PairingWindow()    // D5: unknown PCs pair only while it is open
    private var pairingQueue = PairingQueue()      // D5: and one at a time, in order of arrival
    private var pairingClosedAt: Date?
    private var pairingOpenUntil: Date?            // for the UI's countdown, fixed when it opens
    private var policy = ConnectionPolicy()
    private var lastHandoff: (fromPeer: Int, notice: HandoffNotice)?
    private var nextNoticeId = 1

    // ── Heartbeat (Phase 15) and deadlines (D4) ─────────────────────────────

    private var housekeepingTimer: DispatchSourceTimer?
    private let heartbeatInterval: TimeInterval = 5.0   // Send Ping every 5s
    private let heartbeatTimeout: TimeInterval = 15.0    // Dead if nothing heard in 15s

    /// Called when the receiver needs a keyframe (stream start, packet loss,
    /// decoder reset). Invoked on the network queue.
    var onKeyframeRequest: (() -> Void)?

    /// Largest control payload accepted (clipboard text is the biggest, ≤ 1 MB).
    /// Anything larger means a corrupted or hostile stream.
    private let maxControlPayload = 4 * 1024 * 1024
    /// Before authentication only the handshake: a few hundred bytes (D4)
    private let maxHandshakePayload = 4096

    // ── Stream state (the active PC's; networkQueue) ────────────────────────

    private var udpPacketSequence: UInt32 = 0       // UDP video packets — gaps = loss
    private var frameSequenceNumber: UInt32 = 0
    private var streamStartTime: Double = 0

    // Stream config (set before startStreaming)
    var streamWidth: UInt32 = 0
    var streamHeight: UInt32 = 0
    var streamFPS: UInt32 = 60
    var streamBitrate: UInt32 = 15_000_000

    /// Called when a quality report is received from the Windows receiver
    var onQualityReport: ((QualityReportPayload) -> Void)?

    /// Called when an input event is received from the Windows receiver
    var onInputEvent: ((InputEventPayload) -> Void)?

    /// Called when clipboard data is received from the Windows receiver
    var onClipboardData: ((Data) -> Void)?

    /// Called when the active receiver announces what it can do
    /// (RECEIVER_CAPS: flags and its screen's refresh rate). Network queue.
    var onReceiverCaps: ((ReceiverCapsPayload) -> Void)?

    /// Queuing delay and received rate, every 100 ms (step 6). Network queue.
    var onRateFeedback: ((RateFeedbackPayload) -> Void)?

    /// Pairing manager for secure authentication
    var pairingManager: PairingManager?

    /// False in tests: nothing is announced on the network
    var advertise = true

    // ── This Mac as PCs see it (DEVICES.md D2; networkQueue) ────────────────
    private var macId: Data? = nil
    private var macName = DeviceName.sanitized(Host.current().localizedName ?? "Mac")

    // ── Loss repair and pacing (docs/SMOOTHNESS.md, step 5; networkQueue) ──
    /// Asked for by the active receiver in RECEIVER_CAPS
    private var sendParity = false
    private var pacePackets = false
    private let pacer = PacketPacer()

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

    /// Start listening for incoming connections
    func startListening() {
        guard case .idle = state else { return }
        networkQueue.async { [weak self] in
            self?.createListener()
        }
    }

    /// Phase 15: a listener fails when the network interface goes away
    /// (Wi-Fi switch, sleep). Recreate it so the receiver can find us again.
    private func scheduleListenerRestart() {
        tcpListener?.cancel()
        tcpListener = nil
        Log.warning(.net, "Restarting listener in 2s…")
        networkQueue.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            guard let self = self, self.tcpListener == nil, self.listenerWanted else { return }
            self.createListener()
        }
    }

    /// False after shutdown() — prevents a pending restart from resurrecting the listener
    private var listenerWanted = false

    private func createListener() {
        listenerWanted = true
        do {
            // TCP_NODELAY: control messages are tiny (PONG, clipboard, START);
            // Nagle would hold them back behind unacknowledged data.
            let tcpOptions = NWProtocolTCP.Options()
            tcpOptions.noDelay = true
            let params = NWParameters(tls: nil, tcp: tcpOptions)
            params.acceptLocalOnly = false
            params.allowLocalEndpointReuse = true

            let listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: AppInstance.tcpPort)!)

            // Publish via Bonjour: the name, and in the TXT record the ID and versions (D2)
            listener.service = makeService()

            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    Log.info(.net, "TCP listener ready on port \(AppInstance.tcpPort)")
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
    /// and a TXT record a PC from D2 on reads: id, name, app, proto
    private func makeService() -> NWListener.Service? {
        guard advertise else { return nil }
        var txt = NWTXTRecord()
        txt["proto"] = String(ProtocolConstants.version)
        txt["app"] = AppInstance.appVersion
        if let macId { txt["id"] = macId.map { String(format: "%02x", $0) }.joined() }
        txt["name"] = macName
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
        stopStreamingOnNetworkQueue()
        for peer in Array(peers.values) { closeQuietly(peer) }
        activeId = nil
        frameSequenceNumber = 0
        publishState(tcpListener != nil ? .listening : .idle)
        resetCounters()
    }

    /// Full shutdown — stop everything including the listener
    func shutdown() {
        networkQueue.sync { self.shutdownOnNetworkQueue() }
    }

    private func shutdownOnNetworkQueue() {
        listenerWanted = false
        stopStreamingOnNetworkQueue()
        for peer in Array(peers.values) { closeQuietly(peer) }
        activeId = nil
        tcpListener?.cancel()
        tcpListener = nil
        housekeepingTimer?.cancel()
        housekeepingTimer = nil
        frameSequenceNumber = 0
        publishState(.idle)
        resetCounters()
    }

    /// The app's state follows the active PC; with none, a handshake in progress.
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
        guard activeId == nil else { return }
        if let pairing = peers.values.first(where: { $0.sawHello && !$0.authenticated }) {
            publishState(.pairing(pairing.name))
        } else {
            publishState(tcpListener != nil ? .listening : .idle)
        }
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
        Log.info(.net, "New TCP connection #\(peer.id) from \(connection.endpoint)")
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

    /// Ends a connection. failure: a handshake that went wrong (counts against its address).
    private func close(_ peer: Peer, _ reason: String, failure: Bool = false) {
        guard peers[peer.id] === peer else { return }
        let wasActive = activeId == peer.id
        closeQuietly(peer)
        if failure { policy.recordFailure(address: peer.address, now: CACurrentMediaTime()) }
        if peer.authenticated || peer.sawHello {
            Log.info(.net, "Connection #\(peer.id) ('\(peer.name)') closed: \(reason)")
        } else {
            Log.debug(.net, "Connection #\(peer.id) from \(peer.address) closed: \(reason)")
        }
        guard wasActive else {
            publishIdleState()
            return
        }
        // The PC that showed the display is gone: the others may take it
        stopStreamingOnNetworkQueue(sendStop: false)
        activeId = nil
        frameSequenceNumber = 0
        for other in peers.values where other.authenticated && other.canWait {
            send(other, .displayState, DisplayStatePayload(state: .free).serialize())
        }
        Log.info(.net, "Client disconnected — waiting for reconnection...")
        publishIdleState()
    }

    /// Ends a connection without consequences for the others
    private func closeQuietly(_ peer: Peer) {
        peers.removeValue(forKey: peer.id)
        peer.connection.cancel()
        dropHandoff(ifFrom: peer)
        if pairingPeerId == peer.id { pairingAttemptFailed(by: peer) }
        if activeId == peer.id {
            stopStreamingOnNetworkQueue(sendStop: false)
            activeId = nil
        }
    }

    private func receiveTCPMessages(from peer: Peer) {
        // Step 1: Read exactly the 28-byte header
        peer.connection.receive(
            minimumIncompleteLength: ProtocolConstants.headerSize,
            maximumLength: ProtocolConstants.headerSize
        ) { [weak self, weak peer] headerData, _, isComplete, error in
            guard let self, let peer, self.peers[peer.id] === peer else { return }

            if let error = error {
                self.close(peer, "receive error: \(error)")
                return
            }
            if isComplete {
                self.close(peer, "closed by the receiver")
                return
            }
            guard let headerData = headerData, headerData.count >= ProtocolConstants.headerSize,
                  let header = ProtocolHeader.deserialize(from: headerData) else {
                // Not our protocol: whatever follows cannot be read either
                self.close(peer, "not a protocol message", failure: !peer.authenticated)
                return
            }

            let payloadLen = Int(header.payloadLength)
            let limit = peer.authenticated ? self.maxControlPayload : self.maxHandshakePayload
            guard payloadLen <= limit else {
                Log.warning(.net, "Payload too large (\(payloadLen) bytes) from #\(peer.id) — dropping connection")
                self.close(peer, "payload too large", failure: !peer.authenticated)
                return
            }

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
                Log.warning(.net, "Encrypted message before the handshake finished — dropping connection")
                close(peer, "encrypted before the handshake", failure: true)
                return
            }
            do {
                let plaintext = try session.openControl(payload, aad: Data(rawHeader.prefix(ProtocolConstants.headerSize)))
                dispatchMessage(header: header, payload: plaintext, from: peer)
            } catch {
                Log.error(.net, "Control message failed authentication — dropping connection")
                close(peer, "a message failed authentication")
            }
            return
        }

        if peer.authenticated {
            // Only a PONG the receiver sent before it saw PAIR_ACCEPT may still be plaintext
            if header.type == MessageType.pong.rawValue { return }
            Log.warning(.net, "Unencrypted message type \(header.type) after authentication — dropping connection")
            close(peer, "unencrypted after authentication")
            return
        }
        dispatchMessage(header: header, payload: payload, from: peer)
    }

    /// Dispatch a fully-received TCP message to the appropriate handler
    private func dispatchMessage(header: ProtocolHeader, payload: Data, from peer: Peer) {
        guard let msgType = MessageType(rawValue: header.type) else {
            Log.warning(.net, "Unknown message type: \(header.type)")
            return
        }

        // Before authentication only the handshake and keepalives are allowed —
        // never inject input or clipboard data from an unverified peer.
        if !peer.authenticated {
            switch msgType {
            case .hello, .keyReveal, .pairConfirm, .ping, .pong, .disconnect:
                break
            default:
                Log.warning(.net, "Dropping \(msgType) from unauthenticated peer #\(peer.id)")
                return
            }
        }

        // D4: only the PC that shows the display controls the Mac and steers the stream
        let isActive = activeId == peer.id
        switch msgType {
        case .hello:
            handleHello(payload, from: peer)
        case .ping:
            sendPong(to: peer, sequence: header.sequence, echoTimestamp: header.timestamp)
        case .pong:
            break   // lastHeard is updated for every message
        case .keyframeReq:
            if isActive { onKeyframeRequest?() }
        case .qualityReport:
            if isActive { handleQualityReport(payload) }
        case .rateFeedback:
            if isActive, let feedback = RateFeedbackPayload.deserialize(from: payload) { onRateFeedback?(feedback) }
        case .inputEvent:
            if isActive { handleInputEvent(payload) }
        case .clipboardData:
            if isActive { handleClipboardData(payload) }
        case .receiverCaps:
            if let caps = ReceiverCapsPayload.deserialize(from: payload) {
                peer.caps = caps
                if isActive { applyCaps(caps) }
            }
        case .takeDisplay:
            if !isActive { moveDisplay(to: peer, askedOnTheMac: false) }
        case .keyReveal:
            handleKeyReveal(payload, from: peer)
        case .pairConfirm:
            handlePairConfirm(payload, from: peer)
        case .disconnect:
            close(peer, "it said goodbye")
        default:
            Log.warning(.net, "Unhandled message type: \(msgType)")
        }
    }

    private func applyCaps(_ caps: ReceiverCapsPayload) {
        sendParity = caps.flags & ReceiverCapsPayload.parity != 0
        pacePackets = caps.flags & ReceiverCapsPayload.pacing != 0
        Log.info(.net, "Receiver capabilities: 0x\(String(caps.flags, radix: 16)) — parity "
                 + (sendParity ? "on" : "off") + ", pacing " + (pacePackets ? "on" : "off")
                 + ", screen \(caps.refreshHz) Hz")
        onReceiverCaps?(caps)
    }

    private func handleInputEvent(_ payload: Data) {
        guard let event = InputEventPayload.deserialize(from: payload) else {
            return  // Silent fail — input events are high frequency
        }
        onInputEvent?(event)
    }

    private func handleQualityReport(_ payload: Data) {
        guard let report = QualityReportPayload.deserialize(from: payload) else {
            Log.error(.net, "Invalid QualityReport payload")
            return
        }
        countersLock.lock()
        counters.receiverRttMs = report.rttMs > 0 ? Double(report.rttMs) : nil
        counters.receiverLatencyMs = report.latencyUs > 0 ? Double(report.latencyUs) / 1000 : nil
        counters.receiverLossPercent = Double(report.packetLossPercent) / 100
        countersLock.unlock()
        onQualityReport?(report)
    }

    private func handleClipboardData(_ payload: Data) {
        guard !payload.isEmpty else { return }
        onClipboardData?(payload)
    }

    // ── Handshake (protocol v2, see SecureChannel.swift) ────────────────────

    private func handleHello(_ payload: Data, from peer: Peer) {
        guard peer.handshake == nil, !peer.authenticated, !peer.sawHello else {
            Log.warning(.net, "Ignoring repeated HELLO")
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
        var receiverApp = "0.1.0 or older"
        if !hello.extensionData.isEmpty {
            guard let ext = HandshakeExtension.parseHello(hello.extensionData) else {
                Log.warning(.pairing, "Malformed HELLO extension — rejecting")
                reject(peer, .badHandshake)
                return
            }
            wantsIdentity = ext.features & HandshakeExtension.featureMacIdentity != 0
            peer.canWait = ext.features & HandshakeExtension.featureDisplayHandoff != 0   // D4
            receiverApp = ext.appVersion.isEmpty ? "unknown" : ext.appVersion
        }
        peer.sawHello = true
        peer.udpPort = hello.udpPort
        peer.deviceId = hello.deviceId
        let name = DeviceName.sanitized(hello.receiverName)
        peer.name = name.isEmpty ? "Windows PC" : name

        let mode: HandshakeMode = pairingManager?.pairingKey(for: hello.deviceId) != nil ? .paired : .newPairing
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
            // another PC shows the display (it retries quietly)
            if let showing = active, !peer.canWait {
                Log.info(.pairing, "'\(peer.name)' must wait: the display is shown on '\(showing.name)' (busy)")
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
                          "'\(peer.name)' waits its turn to pair (\(position) in line)")
                reject(peer, .busy)
                return
            case .full:
                Log.every(10, key: "pairing-full-\(peer.address)", .info, .pairing,
                          "'\(peer.name)' must wait: \(PairingQueue.maxWaiting) PCs already wait to pair")
                reject(peer, .busy)
                return
            }
        }
        let ephemeral = P256.KeyAgreement.PrivateKey()
        var keyExchange = KeyExchangePayload()
        keyExchange.mode = mode
        keyExchange.publicKey = ephemeral.publicKey.x963Representation
        if wantsIdentity {
            keyExchange.extensionData = HandshakeExtension.encode(
                HandshakeExtension.Mac(id: macId, name: macName, appVersion: AppInstance.appVersion))
        }
        let keyExchangeBytes = keyExchange.serialize()

        // The whole HELLO is hashed: a receiver's extension cannot be removed unnoticed
        peer.handshake = Handshake(hello: hello, helloBytes: Data(payload), mode: mode, ephemeral: ephemeral,
                                   keyExchangeBytes: keyExchangeBytes)
        send(peer, .keyExchange, keyExchangeBytes)
        Log.info(.pairing, "HELLO from '\(peer.name)' at \(peer.address) (UDP port \(hello.udpPort), app \(receiverApp)) — "
                 + (mode == .paired ? "paired receiver, authenticating" : "new receiver, pairing"))

        if activeId == nil { publishState(.pairing(peer.name)) }   // never over a PC that shows the display
    }

    private func handleKeyReveal(_ payload: Data, from peer: Peer) {
        guard var hs = peer.handshake, hs.keys == nil,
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
            if hs.mode == .paired {
                // Its key differs from ours (it reset, or it is not who it claims): pair again
                Log.warning(.pairing, "'\(peer.name)' failed authentication — it has to pair again")
                reject(peer, .unknownDevice)
            } else {
                Log.warning(.pairing, "Invalid pairing confirmation from '\(peer.name)'")
                reject(peer, .badHandshake)
            }
            return
        }

        if hs.mode == .paired {
            accept(peer, newlyPaired: false)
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
                Log.info(.pairing, "Pairing with '\(peer.name)' rejected on the Mac")
                self.reject(peer, .userRejected)
            }
        }
    }

    /// The receiver proved who it is: ConnectionPolicy decides what it gets (D4).
    /// False when it was turned away ("busy").
    @discardableResult
    private func accept(_ peer: Peer, newlyPaired: Bool) -> Bool {
        guard let hs = peer.handshake, let keys = hs.keys else { return false }
        let decision = ConnectionPolicy.afterProof(newcomerDevice: peer.deviceId, newcomerCanWait: peer.canWait,
                                                   activeDevice: active?.deviceId)
        if decision == .busy {
            // A PC before D4 cannot wait: turned away in a way it understands, it retries quietly
            Log.info(.net, "'\(peer.name)' must wait: the display is shown on '\(active?.name ?? "?")' (busy)")
            reject(peer, .busy)
            return false
        }

        // Prove the transcript to the receiver and switch to encryption
        var acceptPayload = PairAcceptPayload()
        acceptPayload.newlyPaired = newlyPaired
        acceptPayload.mac = KeySchedule.confirmation(keys.confirmMac, transcriptHash: keys.transcriptHash)
        send(peer, .pairAccept, acceptPayload.serialize())   // last plaintext message

        peer.session = SecureSession(keys: keys)
        peer.handshake = nil
        if pairingPeerId == peer.id { pairingPeerId = nil }
        // Authenticated: a paired PC that was renamed is listed under its new name
        if !newlyPaired { pairingManager?.updateName(deviceId: hs.hello.deviceId, name: peer.name) }
        send(peer, .welcome, Data())
        Log.info(.pairing, "'\(peer.name)' authenticated — session encrypted")

        switch decision {
        case .show:
            activate(peer)
        case .replaceActive:
            // The same PC again (a network drop): the new connection takes over at once
            if let old = active {
                Log.info(.net, "'\(peer.name)' connected again: connection #\(peer.id) replaces #\(old.id)")
                closeQuietly(old)
            }
            activate(peer)
        case .standby:
            let showing = active?.name ?? "another PC"
            send(peer, .displayState, DisplayStatePayload(state: .inUse, otherName: showing).serialize())
            Log.info(.net, "'\(peer.name)' waits: the display is shown on '\(showing)'")
        case .busy:
            break
        }
        return true
    }

    /// This PC shows the display now: the engine starts streaming on .connected.
    /// Every other PC that waits learns where it is (`movedFrom` was told already).
    private func activate(_ peer: Peer, movedFrom: Peer? = nil) {
        activeId = peer.id
        frameSequenceNumber = 0
        for other in peers.values where other.authenticated && other.canWait && other.id != peer.id
            && other.id != movedFrom?.id {
            send(other, .displayState, DisplayStatePayload(state: .inUse, otherName: peer.name).serialize())
        }
        // Its own pointer mode, refresh rate, parity and pacing; nothing known
        // yet until it says (RECEIVER_CAPS follows PAIR_ACCEPT)
        if let caps = peer.caps {
            applyCaps(caps)
        } else {
            sendParity = false
            pacePackets = false
            onReceiverCaps?(ReceiverCapsPayload())
        }
        publishState(.connected(peer.name))
    }

    /// Moves the display to another authenticated PC (its user pressed Enter,
    /// or the Mac's "Move back"). The PC that had it keeps its connection.
    private func moveDisplay(to peer: Peer, askedOnTheMac: Bool) {
        guard peers[peer.id] === peer, peer.authenticated, activeId != peer.id else { return }
        let old = active
        if let old {
            stopStreamingOnNetworkQueue()
            activeId = nil
            if old.canWait {
                send(old, .displayState, DisplayStatePayload(state: .movedTo, otherName: peer.name).serialize())
            } else {
                // A PC before D4 cannot wait: it reconnects, and is turned away while the other shows
                closeQuietly(old)
            }
        }
        Log.info(.net, "The display moves to '\(peer.name)'" + (old.map { " from '\($0.name)'" } ?? "")
                 + (askedOnTheMac ? " (Move back on the Mac)" : " (asked on that PC)"))
        activate(peer, movedFrom: old)
        // A short notice on the Mac, with "Move back" while the other PC waits
        guard let old, !askedOnTheMac else { return }
        let notice = HandoffNotice(from: old.name, to: peer.name, canMoveBack: peers[old.id] != nil, id: nextNoticeId)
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
    private func reject(_ peer: Peer, _ reason: PairRejectReason) {
        guard !peer.rejected else { return }
        peer.rejected = true
        send(peer, .pairReject, PairRejectPayload(reason: reason).serialize())
        if pairingPeerId == peer.id { pairingAttemptFailed(by: peer) }
        // Only a handshake that went wrong counts against the address: at once,
        // since a peer that hangs up on PAIR_REJECT is gone before the close below
        if reason == .badHandshake || reason == .unknownDevice {
            policy.recordFailure(address: peer.address, now: CACurrentMediaTime())
        }
        networkQueue.asyncAfter(deadline: .now() + 0.2) { [weak self, weak peer] in
            guard let self, let peer else { return }
            self.close(peer, "rejected (\(reason))")
        }
    }

    // ── Pairing only when the user asks for it (DEVICES.md D5) ───────────────

    /// "Pair a new PC…": unknown PCs may pair for `seconds`, until one is paired. Any thread.
    func openPairing(for seconds: Double = PairingWindow.duration) {
        networkQueue.async { [weak self] in
            guard let self else { return }
            self.pairingWindow.open(now: CACurrentMediaTime(), for: seconds)
            self.pairingOpenUntil = Date().addingTimeInterval(seconds)
            Log.info(.pairing, "Pairing open for \(Int(seconds)) s, until a PC is paired")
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
        if pairingWindow.attemptFailed() {
            pairingClosed()
        } else if pairingWindow.isOpen(now: CACurrentMediaTime()) {
            Log.info(.pairing, "Pairing with '\(peer.name)' did not finish (\(pairingWindow.failures) of "
                     + "\(PairingWindow.maxFailures) failed attempts)")
            publishPairingStatus()
        }
    }

    /// The window just closed: whoever waits hears so when it comes back
    private func pairingClosed() {
        pairingQueue.clear()
        pairingClosedAt = Date()
        switch pairingWindow.lastClosed {
        case .paired(let name): Log.info(.pairing, "Pairing closed: '\(name)' is paired")
        case .failures: Log.warning(.pairing, "Pairing closed after \(PairingWindow.maxFailures) failed attempts")
        case .timeUp: Log.info(.pairing, "Pairing closed: its time is up")
        case .byUser: Log.info(.pairing, "Pairing closed on the Mac")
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
                  "An unknown PC ('\(peer.name)' at \(peer.address)) tried to connect: pairing is closed")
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
        for peer in Array(peers.values) {
            if peer.authenticated {
                if now - peer.lastHeard > heartbeatTimeout {
                    Log.warning(.net, "Heartbeat timeout — '\(peer.name)' not responding (\(Int(now - peer.lastHeard))s)")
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
    }

    // ── Streaming Control (the active PC) ───────────────────────────────────

    /// Begin streaming: open UDP channel and send START_STREAM.
    /// Called from the main thread; connection state lives on networkQueue.
    func startStreaming() {
        networkQueue.async { [weak self] in
            self?.startStreamingOnNetworkQueue()
        }
    }

    private func startStreamingOnNetworkQueue() {
        guard let peer = active, let host = peer.host else {
            Log.error(.net, "Cannot start streaming — not connected")
            return
        }
        guard peer.authenticated else {
            Log.error(.net, "Cannot start streaming — peer not authenticated")
            return
        }
        guard udpConnection == nil else { return }  // already streaming

        // Open UDP connection to receiver
        let udpParams = NWParameters.udp
        udpParams.allowLocalEndpointReuse = true
        let port = peer.udpPort
        let udp = NWConnection(
            host: host,
            port: NWEndpoint.Port(rawValue: port)!,
            using: udpParams
        )
        udp.stateUpdateHandler = { state in
            if case .ready = state {
                Log.info(.net, "UDP channel ready → \(host):\(port)")
            }
        }
        udp.start(queue: networkQueue)
        udpConnection = udp

        // Send START_STREAM control message
        var startPayload = StartStreamPayload()
        startPayload.width = streamWidth
        startPayload.height = streamHeight
        startPayload.fps = streamFPS
        startPayload.bitrate = streamBitrate
        send(peer, .startStream, startPayload.serialize())

        streamStartTime = CACurrentMediaTime()
        frameSequenceNumber = 0
        udpPacketSequence = 0

        publishState(.streaming(peer.name))
        Log.info(.net, "Streaming started: \(streamWidth)×\(streamHeight) @ \(streamFPS) FPS to '\(peer.name)'")
    }

    /// Phase 15: capture restarted (possibly at a new resolution) — tell the
    /// receiver so it rebuilds its decoder, then it requests a keyframe.
    func restartStreamIfActive() {
        networkQueue.async { [weak self] in
            guard let self = self, let peer = self.active, peer.authenticated, self.udpConnection != nil else { return }
            var startPayload = StartStreamPayload()
            startPayload.width = self.streamWidth
            startPayload.height = self.streamHeight
            startPayload.fps = self.streamFPS
            startPayload.bitrate = self.streamBitrate
            self.send(peer, .startStream, startPayload.serialize())
            Log.info(.net, "Stream parameters re-sent: \(self.streamWidth)×\(self.streamHeight)")
        }
    }

    /// Stops the video to the active PC (it stays connected)
    private func stopStreamingOnNetworkQueue(sendStop: Bool = true) {
        guard let udp = udpConnection else { return }
        if sendStop, let peer = active, peer.authenticated { send(peer, .stopStream, Data()) }
        udp.cancel()
        udpConnection = nil
    }

    // ── Send Video Frame ────────────────────────────────────────────────────

    /// Send an H.264 Annex B frame over UDP (fragmented if needed).
    /// `frameData` must start with FrameTimingPrefix.size reserved bytes
    /// (H264Converter reservedPrefix) — they are filled in here.
    /// Called on VideoToolbox's callback thread; the work runs on the network
    /// queue, which owns the UDP connection and the sequence counters.
    func sendVideoFrame(frameData: Data, isKeyframe: Bool, timing: FrameTiming) {
        networkQueue.async { [weak self] in
            self?.sendVideoFrameOnNetworkQueue(frameData, isKeyframe: isKeyframe, timing: timing)
        }
    }

    private func sendVideoFrameOnNetworkQueue(_ frameData: Data, isKeyframe: Bool, timing: FrameTiming) {
        guard let udp = udpConnection, let session = active?.session, frameData.count > FrameTimingPrefix.size else { return }

        let frameSeq = frameSequenceNumber
        frameSequenceNumber &+= 1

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

        let timestamp = UInt64((CACurrentMediaTime() - streamStartTime) * 1_000_000)
        var flags = MessageFlags.timing
        if isKeyframe { flags.insert(.keyframe) }

        // Datagrams are built (numbered, encrypted) here in order, then sent
        // at once or paced
        var datagrams: [Data] = []
        var parityPackets = 0

        if frame.count <= ProtocolConstants.maxFragmentPayload && !sendParity {
            // ── Single packet ───────────────────────────────────────────
            datagrams.append(encryptedPacket(type: .videoFrame, flags: flags, timestamp: timestamp,
                                             payload: frame, session: session))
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
                                                 payload: payload, session: session))
            }

            // ── Parity after the data: rebuilds a lost fragment per group ──
            if sendParity {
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
                                                     payload: payload, session: session))
                }
                parityPackets = groups
            }
        }

        if pacePackets && datagrams.count > PacingPlan.burst {
            pacer.send(datagrams, over: udp)
        } else {
            for packet in datagrams { udp.send(content: packet, completion: .contentProcessed { _ in }) }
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
        sendRate.record(at: CACurrentMediaTime(), bytes: bytes)
        sendLatencies.add(sendLatencyMs)
        countersLock.unlock()
    }

    /// header ‖ counter(8, big-endian) ‖ AES-GCM(payload) ‖ tag.
    /// Header and counter are authenticated as associated data.
    private func encryptedPacket(type: MessageType, flags: MessageFlags, timestamp: UInt64,
                                 payload: Data, session: SecureSession) -> Data {
        var header = ProtocolHeader()
        header.type = type.rawValue
        header.flags = flags.union(.encrypted).rawValue
        header.sequence = nextUDPSequence()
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
        snapshot.pacingSpreadUs = pacer.averageSpreadUs()
        return snapshot
    }

    private func resetCounters() {
        countersLock.lock()
        counters = NetworkStats()
        sendRate.reset()
        sendLatencies.reset()
        countersLock.unlock()
    }

    /// Phase 16: sender-side performance for the receiver's diagnostics overlay
    func sendSenderStats(_ stats: SenderStatsPayload) {
        networkQueue.async { [weak self] in
            guard let self = self, let peer = self.active, peer.authenticated, self.udpConnection != nil else { return }
            self.send(peer, .senderStats, stats.serialize())
        }
    }

    /// Diagnostics: runs `probe` on the network queue (tests: is it responsive?)
    func probeNetworkQueue(_ probe: @escaping () -> Void) {
        networkQueue.async(execute: probe)
    }

    // ── Pointer (docs/SMOOTHNESS.md, step 1) ────────────────────────────────

    /// Pointer image for a receiver that draws the pointer. Any thread.
    func sendCursorShape(_ shape: CursorShapePayload) {
        let payload = shape.serialize()
        networkQueue.async { [weak self] in
            guard let self = self, let peer = self.active, peer.authenticated else { return }
            self.send(peer, .cursorShape, payload)
        }
    }

    /// Pointer moved on the Mac. Any thread.
    func sendCursorPosition(_ position: CursorPositionPayload) {
        networkQueue.async { [weak self] in
            guard let self = self, let peer = self.active, peer.authenticated else { return }
            self.send(peer, .cursorPosition, position.serialize())
        }
    }

    // ── Control Messages ────────────────────────────────────────────────────

    /// Send on a PC's TCP control channel (network queue only: the encryption
    /// counter must advance in send order). Encrypted once authenticated;
    /// handshake messages are plaintext with a CRC.
    private func send(_ peer: Peer, _ type: MessageType, _ payload: Data, sequence: UInt32? = nil) {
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
        })
    }

    /// PONG carries our clock in the header and echoes the PING's timestamp
    /// in the payload — the receiver derives RTT and the Mac↔PC clock offset.
    private func sendPong(to peer: Peer, sequence: UInt32, echoTimestamp: UInt64) {
        var payload = Data()
        payload.appendLE(echoTimestamp)
        send(peer, .pong, payload, sequence: sequence)
    }

    /// Consecutive per-packet counter on the UDP channel (network queue only)
    private func nextUDPSequence() -> UInt32 {
        udpPacketSequence &+= 1
        return udpPacketSequence
    }

    // ── Clipboard ───────────────────────────────────────────────────────────

    /// Send clipboard text data to the Windows receiver that shows the display
    func sendClipboardData(_ data: Data) {
        // Called from the main thread; connection state lives on networkQueue
        networkQueue.async { [weak self] in
            guard let self = self, let peer = self.active, peer.authenticated, self.udpConnection != nil else { return }
            self.send(peer, .clipboardData, data)
        }
    }
}
