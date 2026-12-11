// =============================================================================
// Protocol.swift — External Display streaming protocol definitions
// =============================================================================
// Shared protocol constants, message types, header format, and
// serialization used by both control (TCP) and data (UDP) channels.
//
// Wire format (28 bytes header):
//   Magic(4) | Version(1) | Type(1) | Flags(2) |
//   Sequence(4) | Timestamp(8) | PayloadLen(4) | CRC32(4)
//
// All multi-byte integers are little-endian on the wire.
//
// Version 2 (Phase 14 rework): every message after the handshake is encrypted
// (MessageFlags.encrypted, AES-256-GCM, header = associated data):
//   TCP: header ‖ ciphertext ‖ tag(16)               nonce counter implicit
//   UDP: header ‖ counter(8, BE) ‖ ciphertext ‖ tag   counter explicit
// The CRC field is 0 on encrypted messages: the GCM tag protects them.
// See SecureChannel.swift and docs/PROTOCOL.md.
// =============================================================================

import Foundation

// ── Constants ───────────────────────────────────────────────────────────────

enum ProtocolConstants {
    static let magic: UInt32 = 0x50445845    // "EXDP" in little-endian
    static let version: UInt8 = 0x02
    static let headerSize = 28
    static let tcpPort: UInt16 = 9876
    static let udpPort: UInt16 = 9877
    /// 1400-byte datagrams: 28 header + 8 counter + 16 tag + 8 fragment header
    static let maxFragmentPayload = 1340
    static let udpCounterSize = 8
    static let bonjourType = "_externaldisplay._tcp"
}

// ── Message Types ───────────────────────────────────────────────────────────

enum MessageType: UInt8 {
    // Control (TCP)
    case hello          = 0x01   // Win → Mac: announce with UDP port
    case welcome        = 0x02   // Mac → Win: ack with display info
    case who            = 0x03   // Win → Mac: which Mac is this? (a list of Macs where discovery does not reach)
    case iAm            = 0x04   // Mac → Win: its ID, name and version (the records of KEY_EXCHANGE)
    case startStream    = 0x10   // Mac → Win: begin streaming
    case stopStream     = 0x11   // Mac → Win: stop streaming
    case ping           = 0x20   // Both: latency probe
    case pong           = 0x21   // Both: latency reply
    case keyframeReq    = 0x30   // Win → Mac: request I-frame
    case qualityReport  = 0x50   // Win → Mac: network health report
    case senderStats    = 0x51   // Mac → Win: sender-side performance (1 Hz)
    case rateFeedback   = 0x52   // Win → Mac: queuing delay and received rate, every 100 ms (step 6)
    case inputEvent     = 0x60   // Win → Mac: mouse/keyboard input
    case clipboardData  = 0x70   // Both: clipboard text sync
    case keyExchange    = 0x80   // Mac → Win: handshake mode + Mac's ephemeral key
    case pairConfirm    = 0x81   // Win → Mac: HMAC over the handshake transcript
    case pairAccept     = 0x82   // Mac → Win: Mac's HMAC; encryption starts after it
    case pairReject     = 0x83   // Mac → Win: handshake refused (reason)
    case keyReveal      = 0x84   // Win → Mac: Windows' ephemeral key (was committed in HELLO)
    case passwordShare  = 0x85   // Both: a share of the password exchange (PasswordPairing.swift)
    case receiverCaps   = 0x90   // Win → Mac: what the receiver can do (ReceiverCapsPayload)
    case cursorShape    = 0x91   // Mac → Win: pointer image, when it changes
    case cursorPosition = 0x92   // Mac → Win: pointer moved on the Mac
    case displayState   = 0x93   // Mac → Win: the display is shown elsewhere / moved / free (D4)
    case takeDisplay    = 0x94   // Win → Mac: move the display here (D4)
    case permissions    = 0x95   // Mac → Win: what this PC may do (D6)
    case access         = 0x96   // Mac → Win: waiting for the Mac's user to allow it, or not allowed (D6)
    case forgotten      = 0x97   // Mac → Win: the Mac removed this PC (D6)
    case controlRequest = 0x98   // Win → Mac: its user pressed F9: the mouse and keyboard, please (SCREENS.md S3)
    case controlState   = 0x99   // Mac → Win: who has the mouse and keyboard; what became of F9 (S3)
    case screenList     = 0x9A   // Mac → Win: the screens this PC may watch (SCREENS.md S4)
    case watchRequest   = 0x9B   // Win → Mac: show that screen here (0: this PC's own) (S4)
    case watchState     = 0x9C   // Mac → Win: the screen this PC shows; what became of its request (S4)
    case screenWatchers = 0x9D   // Mac → Win: the PCs that watch this PC's screen (S4)
    case disconnect     = 0xFF   // Both: clean shutdown

    // Data (UDP)
    case videoFrame     = 0x40   // Complete frame in one packet
    case videoFragment  = 0x41   // Fragment of a larger frame
    case videoParity    = 0x42   // XOR of a group of fragments: rebuilds a lost one
}

/// What may cross before a connection proved who it is (DEVICES.md D9; the
/// receiver has the same rules in Protocol.h)
enum MessageRules {
    /// From a PC that has not proven who it is: the handshake and keepalives.
    /// Anything else (an unknown type too) closes the connection as a failed handshake.
    static func allowedBeforeProof(_ type: UInt8) -> Bool {
        switch MessageType(rawValue: type) {
        case .hello, .who, .keyReveal, .passwordShare, .pairConfirm, .ping, .pong, .disconnect: return true
        default: return false
        }
    }

    /// What this Mac sends unencrypted, before PAIR_ACCEPT: the handshake and
    /// keepalives, never input, clipboard, the pointer or the names of other PCs
    static func plaintextAllowed(_ type: MessageType) -> Bool {
        switch type {
        case .keyExchange, .iAm, .passwordShare, .pairAccept, .pairReject, .ping, .pong, .disconnect: return true
        default: return false
        }
    }
}

// ── Flags ───────────────────────────────────────────────────────────────────

struct MessageFlags: OptionSet {
    let rawValue: UInt16
    static let keyframe  = MessageFlags(rawValue: 1 << 0)
    /// Video: the reassembled frame starts with a FrameTimingPrefix
    static let timing    = MessageFlags(rawValue: 1 << 1)
    /// Payload is AES-GCM sealed (protocol v2, after the handshake)
    static let encrypted = MessageFlags(rawValue: 1 << 2)
}

// ── Protocol Header ────────────────────────────────────────────────────────

struct ProtocolHeader {
    var magic: UInt32 = ProtocolConstants.magic
    var version: UInt8 = ProtocolConstants.version
    var type: UInt8 = 0
    var flags: UInt16 = 0
    var sequence: UInt32 = 0
    var timestamp: UInt64 = 0       // microseconds since stream start
    var payloadLength: UInt32 = 0
    var crc32: UInt32 = 0

    /// Serialize header to 28-byte Data (little-endian)
    func serialize() -> Data {
        var data = Data(capacity: ProtocolConstants.headerSize)
        data.appendLE(magic)
        data.append(version)
        data.append(type)
        data.appendLE(flags)
        data.appendLE(sequence)
        data.appendLE(timestamp)
        data.appendLE(payloadLength)
        data.appendLE(crc32)
        return data
    }

    /// Deserialize from 28-byte Data
    static func deserialize(from data: Data) -> ProtocolHeader? {
        guard data.count >= ProtocolConstants.headerSize else { return nil }
        var h = ProtocolHeader()
        var offset = 0
        h.magic = data.readLE(at: &offset)
        h.version = data[offset]; offset += 1
        h.type = data[offset]; offset += 1
        h.flags = data.readLE(at: &offset)
        h.sequence = data.readLE(at: &offset)
        h.timestamp = data.readLE(at: &offset)
        h.payloadLength = data.readLE(at: &offset)
        h.crc32 = data.readLE(at: &offset)

        guard h.magic == ProtocolConstants.magic else { return nil }
        return h
    }
}

// ── Fragment Header (8 bytes, inside VIDEO_FRAGMENT payload) ────────────────

struct FragmentHeader {
    var frameSequence: UInt32 = 0   // Which frame this fragment belongs to
    var fragmentIndex: UInt16 = 0   // 0-based index of this fragment
    var fragmentTotal: UInt16 = 0   // Total fragments in this frame

    func serialize() -> Data {
        var data = Data(capacity: 8)
        data.appendLE(frameSequence)
        data.appendLE(fragmentIndex)
        data.appendLE(fragmentTotal)
        return data
    }

    static func deserialize(from data: Data) -> FragmentHeader? {
        guard data.count >= 8 else { return nil }
        var h = FragmentHeader()
        var offset = 0
        h.frameSequence = data.readLE(at: &offset)
        h.fragmentIndex = data.readLE(at: &offset)
        h.fragmentTotal = data.readLE(at: &offset)
        return h
    }
}

// ── Control Message Payloads ────────────────────────────────────────────────

/// HELLO payload (Windows → Mac): 162 bytes, then an extension from PCs of
/// DEVICES.md D2 on (HandshakeExtension)
struct HelloPayload {
    static let size = 162

    var receiverName: String = "Windows Receiver"
    var udpPort: UInt16 = ProtocolConstants.udpPort
    var deviceId: String = ""             // identifies a paired receiver
    var commitment = Data(count: 32)      // SHA256(Windows' ephemeral public key)
    var extensionData = Data()            // after the 162 bytes; empty from a 0.1.0 PC

    func serialize() -> Data {
        var data = Data()
        data.append(Self.fixedField(receiverName, size: 64))
        data.appendLE(udpPort)
        data.append(Self.fixedField(deviceId, size: 64))
        data.append(commitment.prefix(32))
        data.append(Data(count: 32 - min(commitment.count, 32)))
        data.append(extensionData)
        return data
    }

    static func deserialize(from data: Data) -> HelloPayload? {
        guard data.count >= size else { return nil }
        var h = HelloPayload()
        let base = data.startIndex
        h.receiverName = data.subdata(in: base..<base + 64).nullTerminatedUTF8String()
        var offset = base + 64
        h.udpPort = data.readLE(at: &offset)
        h.deviceId = data.subdata(in: base + 66..<base + 130).nullTerminatedUTF8String()
        h.commitment = data.subdata(in: base + 130..<base + 162)
        h.extensionData = data.subdata(in: base + 162..<data.endIndex)
        return h
    }

    /// Null-terminated, zero-padded UTF-8 (never splits a character)
    static func fixedField(_ text: String, size: Int) -> Data {
        var bytes = Data()
        for ch in text {
            let utf8 = Data(String(ch).utf8)
            if bytes.count + utf8.count > size - 1 { break }
            bytes.append(utf8)
        }
        bytes.append(Data(count: size - bytes.count))
        return bytes
    }
}

// ── Handshake Payloads (protocol v2) ────────────────────────────────────────

/// Handshake mode chosen by the Mac
enum HandshakeMode: UInt8 {
    case newPairing = 0   // unknown device: verification code + user approval
    case paired     = 1   // stored pairing key mixed into the keys
    case password   = 2   // unknown device, and this Mac has a password: it proves it knows it
                          // (PASSWORD_SHARE), then it is paired. Only to a PC with HELLO feature bit 9
}

/// KEY_EXCHANGE payload (Mac → Windows): 73 bytes, then this Mac's ID and
/// name when the PC's HELLO asked for them (DEVICES.md D2)
struct KeyExchangePayload {
    static let size = 8 + KeySchedule.publicKeySize

    var mode: HandshakeMode = .newPairing
    /// The first reserved byte. A 0.1.0 PC ignores it but hashes it, so it
    /// tells a new PC that this Mac reads HELLO extensions: a Mac that answers
    /// without an extension although asked was changed on the way.
    var flags: UInt8 = HandshakeExtension.keyExchangeFlagExtensions
    var publicKey = Data(count: KeySchedule.publicKeySize)
    var extensionData = Data()

    func serialize() -> Data {
        var data = Data([mode.rawValue, flags])
        data.append(Data(count: 6))
        data.append(publicKey)
        data.append(extensionData)
        return data
    }
}

// ── Handshake extensions (DEVICES.md D2, docs/PROTOCOL.md) ──────────────────
//
// Protocol 2 grows without a version bump. A PC from D2 on appends records to
// HELLO; this Mac then appends its ID and name to KEY_EXCHANGE, and always sets
// keyExchangeFlagExtensions. Both sides hash exactly the bytes that crossed
// the network, so a change or a removal on the way makes the handshake fail.
// A 0.1.0 Mac hashes only the first 162 bytes of HELLO and sets no flag; a
// 0.1.0 PC sends no records and gets none.
//
// A record: type (1 byte), length (1 byte), value. Unknown types are skipped
// (still hashed). Cut short, a type twice, a known type with a wrong length or
// text that is not UTF-8: the whole extension is invalid.

enum HandshakeExtension {
    static let keyExchangeFlagExtensions: UInt8 = 0x01

    enum RecordType: UInt8 {
        case appVersion = 0x01    // HELLO and KEY_EXCHANGE: UTF-8, 1–32 bytes
        case features   = 0x02    // HELLO: u32 little-endian
        case macId      = 0x03    // KEY_EXCHANGE: 16 bytes
        case name       = 0x04    // KEY_EXCHANGE: UTF-8, 1–63 bytes
        case wantedMac  = 0x05    // HELLO: 16 bytes, the Mac this PC is looking for (D8)
        case monitor    = 0x06    // HELLO: 1 byte, 1 = this connection shows the PC's second monitor (SCREENS.md S6)
        case macFeatures = 0x07   // KEY_EXCHANGE: u32 little-endian, macFeature* (S6)
    }

    /// KEY_EXCHANGE macFeatures: a PC may connect a second time as its second
    /// monitor (HELLO monitor = 1): its own screen, beside the first (SCREENS.md S6).
    /// A Mac before S6 takes such a connection for the same PC again and lets it
    /// replace the first: a PC opens it only to a Mac that says this.
    static let macFeatureSecondMonitor: UInt32 = 1 << 0
    /// I_AM and KEY_EXCHANGE macFeatures: a new PC may pair with this Mac's password
    static let macFeaturePassword: UInt32 = 1 << 1

    /// HELLO features: send the Mac's ID and name
    static let featureMacIdentity: UInt32 = 1 << 0
    /// HELLO features: this PC can wait authenticated while another shows the
    /// display, and take it over (DISPLAY_STATE, TAKE_DISPLAY; D4)
    static let featureDisplayHandoff: UInt32 = 1 << 1
    /// HELLO: this PC reads PERMISSIONS, ACCESS, FORGOTTEN and DISPLAY_STATE 4–5 (D6)
    static let featureDeviceRights: UInt32 = 1 << 2
    /// HELLO: this connection only asks the Mac to forget this PC (D6). It is
    /// in the transcript, so the Mac acts on it only after the PC's proof.
    static let featureGoodbye: UInt32 = 1 << 3
    /// HELLO: this PC reads DISPLAY_STATE 6, "kept for a PC that lost its
    /// connection" (D8), and sends DISCONNECT when its user ends the session
    static let featureKeptDisplay: UInt32 = 1 << 4
    /// HELLO: this PC shows a screen of its own on a Mac that makes one for
    /// each PC: it says its screen's size in RECEIVER_CAPS and reads
    /// DISPLAY_STATE 7 and 8 (SCREENS.md S2)
    static let featureOwnScreen: UInt32 = 1 << 5
    /// HELLO: this PC asks for the Mac's mouse and keyboard with F9
    /// (CONTROL_REQUEST) and reads CONTROL_STATE (SCREENS.md S3)
    static let featureControl: UInt32 = 1 << 6
    /// HELLO: this PC may watch other screens (SCREEN_LIST, WATCH_REQUEST,
    /// WATCH_STATE) and shows who watches its own (SCREEN_WATCHERS; SCREENS.md S4).
    /// Only a PC that says so has its screen listed for others: its user is told.
    static let featureWatch: UInt32 = 1 << 7
    /// HELLO: this PC reads ACCESS 3, "the Mac's user stopped this PC's
    /// screen", and connects again only when its user asks (SCREENS.md S5)
    static let featureHub: UInt32 = 1 << 8
    /// HELLO: this PC can pair with the Mac's password (KEY_EXCHANGE mode 2, PASSWORD_SHARE)
    static let featurePassword: UInt32 = 1 << 9

    static let macIdSize = 16
    static let maxNameBytes = 63
    static let maxVersionBytes = 32

    struct Hello: Equatable {
        var appVersion = ""
        var features: UInt32 = 0
        /// D8: the ID of the Mac this PC wants (from its list or its records).
        /// Another Mac answers PAIR_REJECT "not this Mac", quietly.
        var wantedMac: Data? = nil
        /// S6: 1 = this connection shows the PC's second monitor (0: its first, as before)
        var monitor: UInt8 = 0
    }

    struct Mac: Equatable {
        var id: Data? = nil       // 16 bytes
        var name = ""
        var appVersion = ""
        var features: UInt32 = 0  // S6: macFeature*
    }

    static func encode(_ hello: Hello) -> Data {
        var data = Data()
        appendText(&data, .appVersion, hello.appVersion, maxBytes: maxVersionBytes)
        var features = Data()
        features.appendLE(hello.features)
        appendRecord(&data, .features, features)
        if let wanted = hello.wantedMac, wanted.count == macIdSize { appendRecord(&data, .wantedMac, wanted) }
        if hello.monitor != 0 { appendRecord(&data, .monitor, Data([hello.monitor])) }
        return data
    }

    static func encode(_ mac: Mac) -> Data {
        var data = Data()
        appendText(&data, .appVersion, mac.appVersion, maxBytes: maxVersionBytes)
        if let id = mac.id, id.count == macIdSize { appendRecord(&data, .macId, id) }
        appendText(&data, .name, mac.name, maxBytes: maxNameBytes)
        if mac.features != 0 {
            var features = Data()
            features.appendLE(mac.features)
            appendRecord(&data, .macFeatures, features)
        }
        return data
    }

    static func parseHello(_ data: Data) -> Hello? {
        var hello = Hello()
        let ok = forEachRecord(data) { type, value in
            switch RecordType(rawValue: type) {
            case .appVersion:
                guard let text = text(value, maxBytes: maxVersionBytes) else { return false }
                hello.appVersion = text
            case .features:
                guard value.count == 4 else { return false }
                var offset = value.startIndex
                hello.features = value.readLE(at: &offset)
            case .wantedMac:
                guard value.count == macIdSize else { return false }
                hello.wantedMac = Data(value)
            case .monitor:
                guard value.count == 1 else { return false }
                hello.monitor = value[value.startIndex]
            default:
                break   // a later version's record
            }
            return true
        }
        return ok ? hello : nil
    }

    static func parseMac(_ data: Data) -> Mac? {
        var mac = Mac()
        let ok = forEachRecord(data) { type, value in
            switch RecordType(rawValue: type) {
            case .appVersion:
                guard let text = text(value, maxBytes: maxVersionBytes) else { return false }
                mac.appVersion = text
            case .macId:
                guard value.count == macIdSize else { return false }
                mac.id = Data(value)
            case .name:
                guard let text = text(value, maxBytes: maxNameBytes) else { return false }
                mac.name = text
            case .macFeatures:
                guard value.count == 4 else { return false }
                var offset = value.startIndex
                mac.features = value.readLE(at: &offset)
            default:
                break
            }
            return true
        }
        return ok ? mac : nil
    }

    // ── Records ──

    private static func appendRecord(_ data: inout Data, _ type: RecordType, _ value: Data) {
        data.append(type.rawValue)
        data.append(UInt8(value.count))
        data.append(value)
    }

    private static func appendText(_ data: inout Data, _ type: RecordType, _ text: String, maxBytes: Int) {
        let bytes = Data(text.utf8)
        guard !bytes.isEmpty, bytes.count <= maxBytes else { return }   // callers keep to the limits
        appendRecord(&data, type, bytes)
    }

    /// False when a record is cut short, a type comes twice or visit refuses one
    private static func forEachRecord(_ data: Data, _ visit: (UInt8, Data) -> Bool) -> Bool {
        var seen = Set<UInt8>()
        var pos = data.startIndex
        while pos < data.endIndex {
            guard data.endIndex - pos >= 2 else { return false }
            let type = data[pos]
            let size = Int(data[pos + 1])
            pos += 2
            guard data.endIndex - pos >= size, seen.insert(type).inserted else { return false }
            guard visit(type, data.subdata(in: pos..<pos + size)) else { return false }
            pos += size
        }
        return true
    }

    /// Strict UTF-8, 1…maxBytes long
    private static func text(_ value: Data, maxBytes: Int) -> String? {
        guard !value.isEmpty, value.count <= maxBytes else { return nil }
        return String(bytes: value, encoding: .utf8)
    }
}

// ── Names on screen (DEVICES.md D2) ─────────────────────────────────────────

enum DeviceName {
    /// A name for the screen, by the same rules as the PC's SanitizeName: tabs
    /// and line breaks become spaces; control characters, writing-direction
    /// controls and invisible characters are removed; no spaces at either end
    /// and none twice; at most maxBytes of UTF-8, cut between characters.
    static func sanitized(_ text: String, maxBytes: Int = HandshakeExtension.maxNameBytes) -> String {
        var out = ""
        var bytes = 0
        for scalar in text.unicodeScalars {
            var value = scalar.value
            if value == 0x09 || value == 0x0A || value == 0x0D || value == 0x2028 || value == 0x2029 { value = 0x20 }
            if hidden(value) { continue }
            if value == 0x20 && (out.isEmpty || out.hasSuffix(" ")) { continue }
            guard let kept = Unicode.Scalar(value) else { continue }
            let size = String(kept).utf8.count
            if bytes + size > maxBytes { break }
            out.unicodeScalars.append(kept)
            bytes += size
        }
        while out.hasSuffix(" ") { out.removeLast() }
        return out
    }

    private static func hidden(_ v: UInt32) -> Bool {
        v < 0x20 || (0x7F...0x9F).contains(v) || v == 0x061C || v == 0x200B || v == 0x200E || v == 0x200F
            || (0x202A...0x202E).contains(v) || (0x2066...0x2069).contains(v) || v == 0xFEFF || v == 0xFFFE
            || v == 0xFFFF
    }
}

/// KEY_REVEAL payload (Windows → Mac, 65 bytes)
struct KeyRevealPayload {
    var publicKey = Data()

    /// Exactly the key (D9): the transcript hashes these 65 bytes, so nothing
    /// may come after them that no hash covers
    static func deserialize(from data: Data) -> KeyRevealPayload? {
        guard data.count == KeySchedule.publicKeySize else { return nil }
        return KeyRevealPayload(publicKey: Data(data))
    }
}

/// PAIR_CONFIRM payload (Windows → Mac, 32 bytes): HMAC(confirm-win, TH)
struct PairConfirmPayload {
    var mac = Data()

    static func deserialize(from data: Data) -> PairConfirmPayload? {
        guard data.count == 32 else { return nil }   // exactly the HMAC (D9)
        return PairConfirmPayload(mac: Data(data))
    }
}

/// PAIR_ACCEPT payload (Mac → Windows, 40 bytes): HMAC(confirm-mac, TH)
struct PairAcceptPayload {
    var newlyPaired: Bool = false
    var mac = Data(count: 32)

    func serialize() -> Data {
        var data = Data([newlyPaired ? 1 : 0])
        data.append(Data(count: 7))
        data.append(mac.prefix(32))
        return data
    }
}

/// PAIR_REJECT reasons
enum PairRejectReason: UInt8 {
    case generic          = 0
    case userRejected     = 1   // the Mac user clicked "Not my PC" (D5; before: Reject)
    case unknownDevice    = 2   // stored keys don't match: pair again
    case versionMismatch  = 3   // update both apps
    case badHandshake     = 4   // malformed handshake / commitment mismatch
    case busy             = 5   // another PC shows the display, or another PC pairs (D4/D5): retry later
    case pairingClosed    = 6   // an unknown PC outside the pairing time (D5): "Pair a new PC…" on the Mac first
    case notThisMac       = 7   // HELLO looked for another Mac (D8): an old address; nothing shown here
    case wrongPassword    = 8   // the password it proved is not this Mac's
    case passwordPaused   = 9   // too many wrong passwords: none is taken for a while
}

/// PAIR_REJECT payload (Mac → Windows, 4 bytes)
struct PairRejectPayload {
    var reason: PairRejectReason = .generic

    func serialize() -> Data {
        Data([reason.rawValue, 0, 0, 0])
    }
}

/// START_STREAM payload (Mac → Windows)
struct StartStreamPayload {
    var width: UInt32 = 0
    var height: UInt32 = 0
    var fps: UInt32 = 60
    var bitrate: UInt32 = 15_000_000
    var codec: UInt32 = 1  // 1 = H.264

    func serialize() -> Data {
        var data = Data(capacity: 20)
        data.appendLE(width)
        data.appendLE(height)
        data.appendLE(fps)
        data.appendLE(bitrate)
        data.appendLE(codec)
        return data
    }

    static func deserialize(from data: Data) -> StartStreamPayload? {
        guard data.count >= 20 else { return nil }
        var s = StartStreamPayload()
        var offset = 0
        s.width = data.readLE(at: &offset)
        s.height = data.readLE(at: &offset)
        s.fps = data.readLE(at: &offset)
        s.bitrate = data.readLE(at: &offset)
        s.codec = data.readLE(at: &offset)
        return s
    }
}
/// QUALITY_REPORT payload (Windows → Mac, 20 bytes)
struct QualityReportPayload {
    var packetLossPercent: UInt32 = 0   // Loss × 100 (e.g. 350 = 3.50%)
    var rttMs: UInt32 = 0               // Round-trip time in ms (PING/PONG)
    var framesDropped: UInt32 = 0       // Frames dropped since last report
    var queueDepth: UInt32 = 0          // Current decode queue depth
    var latencyUs: UInt32 = 0           // Avg capture→display latency (0 = unknown)

    static func deserialize(from data: Data) -> QualityReportPayload? {
        guard data.count >= 20 else { return nil }
        var q = QualityReportPayload()
        var offset = 0
        q.packetLossPercent = data.readLE(at: &offset)
        q.rttMs = data.readLE(at: &offset)
        q.framesDropped = data.readLE(at: &offset)
        q.queueDepth = data.readLE(at: &offset)
        q.latencyUs = data.readLE(at: &offset)
        return q
    }
}

// ── Performance Payloads (Phase 16) ─────────────────────────────────────────

/// RATE_FEEDBACK payload (Windows → Mac, 16 bytes, every 100 ms; docs/SMOOTHNESS.md step 6)
///
///   queuingDelayUs(4) | receivedKbps(4) | lossPercent100(2) | state(1) |
///   samples(1) | linkKbps(4)
///
/// queuingDelayUs: median over the last 100 ms of (one-way delay − its minimum
/// over 10 s). receivedKbps and loss: the last 500 ms. samples = frames behind
/// the delay figure (0: nothing arrived, no information). linkKbps: what
/// arrived in the last 100 ms if no frame got through without waiting — the
/// link was full, so this is what it can carry; 0 when the queue emptied.
struct RateFeedbackPayload {
    static let size = 16

    enum State: UInt8 {
        case normal  = 0   // no queue building up: the bitrate may rise
        case hold    = 1   // in between, or a queue draining
        case overuse = 2   // a queue is building up: lower the bitrate now
    }

    var queuingDelayUs: UInt32 = 0
    var receivedKbps: UInt32 = 0
    var lossPercent100: UInt16 = 0
    var state: State = .normal
    var samples: UInt8 = 0
    var linkKbps: UInt32 = 0

    static func deserialize(from data: Data) -> RateFeedbackPayload? {
        guard data.count >= size else { return nil }
        var p = RateFeedbackPayload()
        var offset = data.startIndex
        p.queuingDelayUs = data.readLE(at: &offset)
        p.receivedKbps = data.readLE(at: &offset)
        p.lossPercent100 = data.readLE(at: &offset)
        p.state = State(rawValue: data[offset]) ?? .hold
        p.samples = data[offset + 1]
        offset += 2
        p.linkKbps = data.readLE(at: &offset)
        return p
    }
}

/// Mac-side timestamps of one video frame, all in HostClock microseconds.
/// Sent as a 40-byte prefix of the frame data when the packets carry
/// MessageFlags.timing; the receiver strips it before decoding.
///
///   frameSequence(4) | flags(4) | captureUs(8) | encodeStartUs(8) |
///   encodeEndUs(8) | sendUs(8)
struct FrameTimingPrefix {
    static let size = 40
    static let flagCaptureTimeValid: UInt32 = 1 << 0

    var frameSequence: UInt32 = 0
    var flags: UInt32 = 0
    var captureUs: UInt64 = 0       // when the frame was displayed (SCK displayTime)
    var encodeStartUs: UInt64 = 0   // handed to VideoToolbox
    var encodeEndUs: UInt64 = 0     // VideoToolbox output callback
    var sendUs: UInt64 = 0          // packetization started

    func serialize() -> Data {
        var data = Data(capacity: Self.size)
        data.appendLE(frameSequence)
        data.appendLE(flags)
        data.appendLE(captureUs)
        data.appendLE(encodeStartUs)
        data.appendLE(encodeEndUs)
        data.appendLE(sendUs)
        return data
    }

    static func deserialize(from data: Data) -> FrameTimingPrefix? {
        guard data.count >= size else { return nil }
        var p = FrameTimingPrefix()
        var offset = data.startIndex
        p.frameSequence = data.readLE(at: &offset)
        p.flags = data.readLE(at: &offset)
        p.captureUs = data.readLE(at: &offset)
        p.encodeStartUs = data.readLE(at: &offset)
        p.encodeEndUs = data.readLE(at: &offset)
        p.sendUs = data.readLE(at: &offset)
        return p
    }
}

/// SENDER_STATS payload (Mac → Windows, 32 bytes, once per second)
struct SenderStatsPayload {
    static let size = 32
    static let flagHardwareEncoder: UInt32 = 1 << 0

    var captureFps100: UInt32 = 0     // capture FPS × 100
    var encodeFps100: UInt32 = 0      // encoded FPS × 100
    var cpuPercent100: UInt32 = 0     // sender process CPU, % of all cores × 100
    var memoryMB: UInt32 = 0          // sender process physical footprint
    var encoderKbps: UInt32 = 0       // measured encoder output, last second
    var targetKbps: UInt32 = 0        // bitrate the encoder is asked for
    var flags: UInt32 = 0
    var pacingSpreadUs: UInt32 = 0    // a paced frame, first to last datagram (step 5; 0: not paced)

    func serialize() -> Data {
        var data = Data(capacity: Self.size)
        for value in [captureFps100, encodeFps100, cpuPercent100, memoryMB,
                      encoderKbps, targetKbps, flags, pacingSpreadUs] {
            data.appendLE(value)
        }
        return data
    }
}

/// INPUT_EVENT types
enum InputEventType: UInt8 {
    case mouseMove  = 1
    case mouseDown  = 2
    case mouseUp    = 3
    case scroll     = 4
    case keyDown    = 5
    case keyUp      = 6
}

/// INPUT_EVENT modifier flags
struct InputModifiers: OptionSet {
    let rawValue: UInt32
    static let shift = InputModifiers(rawValue: 1 << 0)
    static let ctrl  = InputModifiers(rawValue: 1 << 1)  // Maps to Cmd on Mac
    static let alt   = InputModifiers(rawValue: 1 << 2)  // Maps to Option on Mac
    static let win   = InputModifiers(rawValue: 1 << 3)  // Maps to Ctrl on Mac
}

/// INPUT_EVENT payload (Windows → Mac, 24 bytes)
struct InputEventPayload {
    var eventType: UInt8 = 0     // InputEventType
    var button: UInt8 = 0        // 0=Left, 1=Right, 2=Middle
    var keyCode: UInt16 = 0      // Windows virtual key code
    var modifiers: UInt32 = 0    // InputModifiers bitmask
    var x: Float = 0             // Normalized X (0.0–1.0)
    var y: Float = 0             // Normalized Y (0.0–1.0)
    var scrollDeltaX: Float = 0
    var scrollDeltaY: Float = 0

    static func deserialize(from data: Data) -> InputEventPayload? {
        guard data.count >= 24 else { return nil }
        var p = InputEventPayload()
        p.eventType = data[0]
        p.button = data[1]
        var offset = 2
        p.keyCode = data.readLE(at: &offset)
        p.modifiers = data.readLE(at: &offset)
        // Read floats as UInt32 bit patterns
        let xBits: UInt32 = data.readLE(at: &offset)
        let yBits: UInt32 = data.readLE(at: &offset)
        let sxBits: UInt32 = data.readLE(at: &offset)
        let syBits: UInt32 = data.readLE(at: &offset)
        p.x = Float(bitPattern: xBits)
        p.y = Float(bitPattern: yBits)
        p.scrollDeltaX = Float(bitPattern: sxBits)
        p.scrollDeltaY = Float(bitPattern: syBits)
        return p
    }
}

// ── Pointer (docs/SMOOTHNESS.md, step 1) ────────────────────────────────────

/// RECEIVER_CAPS payload (Windows → Mac, 8 bytes): flags(4) | refreshHz(4).
/// Sent once the session is encrypted, and again whenever it changes.
/// refreshHz: the screen showing the picture (step 7); 0 from older receivers.
/// DISPLAY_STATE payload (Mac → Windows, 68 bytes, after authentication; D4):
/// where the display is, for a receiver that does not show it
/// PERMISSIONS payload (Mac → Windows, 8 bytes, after authentication; D6):
/// what this PC may do. The Mac enforces it; the PC only shows it.
struct PermissionsPayload: Equatable {
    static let size = 8
    static let control: UInt32 = 1 << 0     // its mouse and keyboard reach the Mac
    static let clipboard: UInt32 = 1 << 1   // clipboard text, both ways

    var flags: UInt32 = 0

    init(flags: UInt32 = 0) { self.flags = flags }

    init(_ permissions: DevicePermissions) {
        flags = (permissions.control ? Self.control : 0) | (permissions.clipboard ? Self.clipboard : 0)
    }

    func serialize() -> Data {
        var data = Data()
        data.appendLE(flags)
        data.appendLE(UInt32(0))
        return data
    }

    static func deserialize(from data: Data) -> PermissionsPayload? {
        guard data.count >= size else { return nil }
        var offset = data.startIndex
        return PermissionsPayload(flags: data.readLE(at: &offset))
    }
}

/// ACCESS payload (Mac → Windows, 4 bytes, after authentication; D6)
struct AccessPayload: Equatable {
    static let size = 4
    enum State: UInt8 {
        case waiting = 1   // the Mac's user is asked whether this PC may connect
        case refused = 2   // they said no (or did not answer): the Mac closes the connection
        case stopped = 3   // SCREENS.md S5, to a PC with HELLO feature bit 8: the Mac's user
                           // stopped its screen; the Mac closes the connection, Enter connects again
    }
    var state: State

    func serialize() -> Data { Data([state.rawValue, 0, 0, 0]) }

    static func deserialize(from data: Data) -> AccessPayload? {
        guard data.count >= size, let state = State(rawValue: data[data.startIndex]) else { return nil }
        return AccessPayload(state: state)
    }
}

struct DisplayStatePayload: Equatable {
    static let size = 68

    enum State: UInt8 {
        case inUse   = 1   // shown on another PC (name)
        case movedTo = 2   // it was here and moved to another PC (name)
        case free    = 3   // shown on no PC
        case asking  = 4   // this PC asked for it: the Mac's user decides (D6)
        case kept    = 5   // the Mac's user kept it on the other PC (D6)
        case reconnecting = 6   // kept for the PC that showed it: it lost its connection (D8)
        // SCREENS.md S2, only to a PC with HELLO feature bit 5:
        case ownScreen = 7      // this PC shows a screen of its own; name: the PC whose mouse
                                // and keyboard reach the Mac (empty: this one)
        case full = 8           // the Mac shows all the screens it can; name: the PCs that show them
    }

    var state: State = .free
    var otherName = ""

    func serialize() -> Data {
        var data = Data([state.rawValue, 0, 0, 0])
        data.append(HelloPayload.fixedField(otherName, size: 64))
        return data
    }

    static func deserialize(from data: Data) -> DisplayStatePayload? {
        guard data.count >= size, let state = State(rawValue: data[data.startIndex]) else { return nil }
        let base = data.startIndex
        return DisplayStatePayload(state: state,
                                   otherName: data.subdata(in: base + 4..<base + 68).nullTerminatedUTF8String())
    }
}

/// CONTROL_STATE payload (Mac → Windows, 68 bytes, after authentication;
/// SCREENS.md S3): who has this Mac's mouse and keyboard, and what became of
/// this PC's F9. Only to a PC with HELLO feature bit 6 that shows a screen:
/// whenever it changes, and as the answer to each CONTROL_REQUEST.
struct ControlStatePayload: Equatable {
    static let size = 68

    enum State: UInt8 {
        case here    = 1   // this PC has them
        case other   = 2   // the PC named has them: F9 asks for them
        case asking  = 3   // this PC asked: the Mac's user decides (name: who has them)
        case refused = 4   // the Mac's user kept them with the PC named, or did not answer
        case away    = 5   // the PC named has them but lost its connection: F9 takes them at once
        case nobody  = 6   // no PC has them: F9 takes them
    }

    var state: State = .nobody
    var otherName = ""

    func serialize() -> Data {
        var data = Data([state.rawValue, 0, 0, 0])
        data.append(HelloPayload.fixedField(otherName, size: 64))
        return data
    }

    static func deserialize(from data: Data) -> ControlStatePayload? {
        guard data.count >= size, let state = State(rawValue: data[data.startIndex]) else { return nil }
        let base = data.startIndex
        return ControlStatePayload(state: state,
                                   otherName: data.subdata(in: base + 4..<base + 68).nullTerminatedUTF8String())
    }
}

/// SCREEN_LIST payload (Mac → Windows, after authentication; SCREENS.md S4):
/// the screens a PC may watch, to a PC with HELLO feature bit 7 that shows a
/// screen, whenever the list changes. 4 bytes, then 76 per screen:
///
///   count(1) | flags(1: bit 0 = this PC may watch other screens) | reserved(2)
///   per screen: id(4) | kind(1) | state(1) | watchers(1) | reserved(1) |
///               width(2) | height(2) | name(64)
///
/// Not allowed: no screens. Ids are this Mac's numbers for its screens in
/// this run (1: its own screen); WATCH_REQUEST names one. A newer kind or
/// more bytes per screen are not known here: the list ends there.
struct ScreenListPayload: Equatable {
    static let headerSize = 4
    static let entrySize = 76
    static let maxEntries = 16
    static let flagMayWatch: UInt8 = 1 << 0

    struct Screen: Equatable {
        enum Kind: UInt8 {
            case pc  = 1   // the screen of the PC named
            case mac = 2   // this Mac's own screen (name: the Mac's)
        }
        static let controls: UInt8 = 1 << 0   // its PC has the mouse and keyboard
        static let watching: UInt8 = 1 << 1   // the PC this list goes to watches it now

        var id: UInt32
        var kind: Kind
        var state: UInt8 = 0
        var watchers: UInt8 = 0        // how many PCs watch it
        var width: UInt16
        var height: UInt16
        var name: String
    }

    var mayWatch = false
    var screens: [Screen] = []

    func serialize() -> Data {
        let listed = mayWatch ? Array(screens.prefix(Self.maxEntries)) : []
        var data = Data([UInt8(listed.count), mayWatch ? Self.flagMayWatch : 0, 0, 0])
        for screen in listed {
            data.appendLE(screen.id)
            data.append(contentsOf: [screen.kind.rawValue, screen.state, screen.watchers, 0])
            data.appendLE(screen.width)
            data.appendLE(screen.height)
            data.append(HelloPayload.fixedField(screen.name, size: 64))
        }
        return data
    }

    static func deserialize(from data: Data) -> ScreenListPayload? {
        guard data.count >= headerSize else { return nil }
        let base = data.startIndex
        let count = Int(data[base])
        var list = ScreenListPayload(mayWatch: data[base + 1] & flagMayWatch != 0)
        for i in 0..<min(count, maxEntries) {
            let start = base + headerSize + i * entrySize
            guard start + entrySize <= data.endIndex, let kind = Screen.Kind(rawValue: data[start + 4]) else { break }
            var offset = start
            let id: UInt32 = data.readLE(at: &offset)
            offset = start + 8
            let width: UInt16 = data.readLE(at: &offset)
            let height: UInt16 = data.readLE(at: &offset)
            list.screens.append(Screen(id: id, kind: kind, state: data[start + 5], watchers: data[start + 6],
                                       width: width, height: height,
                                       name: data.subdata(in: start + 12..<start + 76).nullTerminatedUTF8String()))
        }
        return list
    }
}

/// WATCH_REQUEST payload (Windows → Mac, 8 bytes; SCREENS.md S4): show the
/// screen with this id here (SCREEN_LIST), 0 = this PC's own screen again
struct WatchRequestPayload: Equatable {
    static let size = 8
    var screenId: UInt32 = 0

    func serialize() -> Data {
        var data = Data()
        data.appendLE(screenId)
        data.appendLE(UInt32(0))
        return data
    }

    static func deserialize(from data: Data) -> WatchRequestPayload? {
        guard data.count >= size else { return nil }
        var offset = data.startIndex
        return WatchRequestPayload(screenId: data.readLE(at: &offset))
    }
}

/// WATCH_STATE payload (Mac → Windows, 72 bytes; SCREENS.md S4): the screen
/// this PC shows now, as the answer to each WATCH_REQUEST and whenever the
/// Mac changes it. Its video follows with START_STREAM (the other screen's
/// size) and a keyframe.
///
///   state(1) | kind(1) | reserved(2) | id(4) | name(64)
struct WatchStatePayload: Equatable {
    static let size = 72

    enum State: UInt8 {
        case own         = 1   // this PC shows its own screen
        case watching    = 2   // it shows the screen named (kind, id)
        case refused     = 3   // it may not watch other screens (the Mac's setting). With an id: it
                               // watched that screen and shows its own again (switched off on the Mac)
        case gone        = 4   // the screen it watched (id, name) went (its PC left): its own again
        case tooSlow     = 5   // its connection is far slower than the others' for that screen: its own again
        case unavailable = 6   // the answer: no such screen now, or one PC at a time; what it shows stays
    }

    var state: State = .own
    var kind: ScreenListPayload.Screen.Kind = .pc
    var screenId: UInt32 = 0
    var name = ""

    func serialize() -> Data {
        var data = Data([state.rawValue, kind.rawValue, 0, 0])
        data.appendLE(screenId)
        data.append(HelloPayload.fixedField(name, size: 64))
        return data
    }

    static func deserialize(from data: Data) -> WatchStatePayload? {
        guard data.count >= size, let state = State(rawValue: data[data.startIndex]) else { return nil }
        let base = data.startIndex
        var offset = base + 4
        return WatchStatePayload(state: state, kind: ScreenListPayload.Screen.Kind(rawValue: data[base + 1]) ?? .pc,
                                 screenId: data.readLE(at: &offset),
                                 name: data.subdata(in: base + 8..<base + 72).nullTerminatedUTF8String())
    }
}

/// SCREEN_WATCHERS payload (Mac → Windows; SCREENS.md S4): who watches this
/// PC's screen, whenever that changes. 4 bytes, then the first four names:
///
///   count(1: how many watch, 0 = nobody) | reserved(3) | names(64 each, at most 4)
struct ScreenWatchersPayload: Equatable {
    static let maxNames = 4
    var count = 0
    var names: [String] = []

    init(names: [String]) {
        count = min(names.count, 255)
        self.names = Array(names.prefix(Self.maxNames))
    }

    func serialize() -> Data {
        var data = Data([UInt8(count), 0, 0, 0])
        for name in names { data.append(HelloPayload.fixedField(name, size: 64)) }
        return data
    }

    static func deserialize(from data: Data) -> ScreenWatchersPayload? {
        guard data.count >= 4 else { return nil }
        let base = data.startIndex
        var names: [String] = []
        for i in 0..<min(Int(data[base]), maxNames) {
            let start = base + 4 + i * 64
            guard start + 64 <= data.endIndex else { break }
            names.append(data.subdata(in: start..<start + 64).nullTerminatedUTF8String())
        }
        var payload = ScreenWatchersPayload(names: names)
        payload.count = Int(data[base])
        return payload
    }
}

struct ReceiverCapsPayload: Equatable {
    /// The receiver draws the pointer: capture without it, send CURSOR_SHAPE
    /// and CURSOR_POSITION instead
    static let localCursor: UInt32 = 1 << 0
    /// Send VIDEO_PARITY packets: the receiver rebuilds lost fragments (step 5)
    static let parity: UInt32 = 1 << 1
    /// Spread each frame's datagrams over about a millisecond (step 5)
    static let pacing: UInt32 = 1 << 2

    var flags: UInt32 = 0
    var refreshHz: UInt32 = 0
    /// SCREENS.md S2 (bytes 8–19, from a PC with HELLO feature bit 5): the
    /// screen showing the picture in pixels, and its scale in percent (150 =
    /// 150 %). 0 = not said. A Mac before S2 reads only the first 8 bytes.
    var pixelsWide: UInt32 = 0
    var pixelsHigh: UInt32 = 0
    var scalePercent: UInt32 = 0
    /// SCREENS.md S6 (bytes 20–27, from a PC's second-monitor connection): where
    /// that monitor is next to its first — side (1 right of it, 2 left, 3 above,
    /// 4 below; 0 = not said) and the offset along the shared edge, in the first
    /// monitor's points (from its top for right and left, its left for above
    /// and below). A Mac before S6 reads only the first 20 bytes.
    var side: UInt8 = 0
    var offset: Int32 = 0

    static let sideRight: UInt8 = 1, sideLeft: UInt8 = 2, sideAbove: UInt8 = 3, sideBelow: UInt8 = 4

    func serialize() -> Data {
        var data = Data()
        data.appendLE(flags)
        data.appendLE(refreshHz)
        data.appendLE(pixelsWide)
        data.appendLE(pixelsHigh)
        data.appendLE(scalePercent)
        if side != 0 {
            data.append(contentsOf: [side, 0, 0, 0])
            data.appendLE(offset)
        }
        return data
    }

    static func deserialize(from data: Data) -> ReceiverCapsPayload? {
        guard data.count >= 4 else { return nil }
        var offset = data.startIndex
        var caps = ReceiverCapsPayload(flags: data.readLE(at: &offset))
        if data.count >= 8 { caps.refreshHz = data.readLE(at: &offset) }
        if data.count >= 20 {
            caps.pixelsWide = data.readLE(at: &offset)
            caps.pixelsHigh = data.readLE(at: &offset)
            caps.scalePercent = data.readLE(at: &offset)
        }
        if data.count >= 28 {   // S6
            let side = data[offset]
            caps.side = (1...4).contains(side) ? side : 0
            offset += 4
            caps.offset = data.readLE(at: &offset)
        }
        return caps
    }
}

/// CURSOR_SHAPE payload (Mac → Windows): 24-byte header, then the bitmap
///
///   shapeId(8) | width(2) | height(2) | hotspotX(2) | hotspotY(2) |
///   scale(4, float) | reserved(4) | pixels(width × height × 4)
///
/// Pixels are BGRA with premultiplied alpha, top row first. The hot spot is
/// in bitmap pixels from the top-left. scale = stream pixels per bitmap pixel
/// (the bitmap is drawn at 2× so the receiver can scale it down sharply).
struct CursorShapePayload: Equatable {
    static let headerSize = 24
    static let maxSide = 256

    var id: UInt64 = 0
    var width: UInt16 = 0
    var height: UInt16 = 0
    var hotspotX: UInt16 = 0
    var hotspotY: UInt16 = 0
    var scale: Float = 1
    var pixels = Data()

    func serialize() -> Data {
        var data = Data(capacity: Self.headerSize + pixels.count)
        data.appendLE(id)
        data.appendLE(width)
        data.appendLE(height)
        data.appendLE(hotspotX)
        data.appendLE(hotspotY)
        data.appendLE(scale.bitPattern)
        data.appendLE(UInt32(0))
        data.append(pixels)
        return data
    }

    /// FNV-1a over everything except the id: the same image gets the same id
    func computeId() -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        func mix(_ bytes: Data) {
            for b in bytes { hash = (hash ^ UInt64(b)) &* 0x100000001b3 }
        }
        mix(Data(serialize().dropFirst(8)))
        return hash
    }
}

/// VIDEO_PARITY payload (UDP, docs/SMOOTHNESS.md step 5): 16-byte header, then
/// the XOR of the group's fragments, each zero-padded to the longest member
///
///   frameSequence(4) | fragmentTotal(2) | groupIndex(2) | groupCount(2) |
///   reserved(2) | frameBytes(4)
///
/// Group j holds fragments j, j+P, j+2P… (P = groupCount). frameBytes gives the
/// length of the last fragment if that is the one to rebuild. With 1,340 bytes
/// of parity a datagram is 1,408 bytes (fragments: 1,400).
struct ParityHeader {
    static let size = 16

    var frameSequence: UInt32 = 0
    var fragmentTotal: UInt16 = 0
    var groupIndex: UInt16 = 0
    var groupCount: UInt16 = 0
    var frameBytes: UInt32 = 0

    func serialize() -> Data {
        var data = Data(capacity: Self.size)
        data.appendLE(frameSequence)
        data.appendLE(fragmentTotal)
        data.appendLE(groupIndex)
        data.appendLE(groupCount)
        data.appendLE(UInt16(0))
        data.appendLE(frameBytes)
        return data
    }
}

/// CURSOR_POSITION payload (Mac → Windows, 12 bytes): x(4) | y(4) | flags(4).
/// x, y are 0…1 across the streamed display, as in INPUT_EVENT. Not visible:
/// the pointer is on another display (x = y = 0).
struct CursorPositionPayload: Equatable {
    static let size = 12
    static let visible: UInt32 = 1 << 0

    var x: Float = 0
    var y: Float = 0
    var flags: UInt32 = 0

    func serialize() -> Data {
        var data = Data(capacity: Self.size)
        data.appendLE(x.bitPattern)
        data.appendLE(y.bitPattern)
        data.appendLE(flags)
        return data
    }
}

// ── CRC32 ───────────────────────────────────────────────────────────────────

enum CRC32 {
    /// Slicing-by-8 tables for the IEEE 802.3 polynomial (table k at k*256).
    /// Same result as the classic byte-at-a-time CRC-32, ~8× faster: computed
    /// for every UDP packet (~3,600 packets/s at 40 Mbps).
    private static let tables: [UInt32] = {
        var t = [UInt32](repeating: 0, count: 256 * 8)
        for i in 0..<256 {
            var crc = UInt32(i)
            for _ in 0..<8 {
                crc = (crc & 1 != 0) ? (0xEDB88320 ^ (crc >> 1)) : (crc >> 1)
            }
            t[i] = crc
        }
        for i in 0..<256 {
            for k in 1..<8 {
                let prev = t[(k - 1) * 256 + i]
                t[k * 256 + i] = (prev >> 8) ^ t[Int(prev & 0xFF)]
            }
        }
        return t
    }()

    static func compute(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { raw -> UInt32 in
            tables.withUnsafeBufferPointer { t -> UInt32 in
                var crc: UInt32 = 0xFFFFFFFF
                guard var p = raw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                var remaining = raw.count
                while remaining >= 8 {
                    let lo = (UInt32(p[0]) | UInt32(p[1]) << 8 | UInt32(p[2]) << 16
                              | UInt32(p[3]) << 24) ^ crc
                    let hi = UInt32(p[4]) | UInt32(p[5]) << 8 | UInt32(p[6]) << 16
                             | UInt32(p[7]) << 24
                    crc = t[7 * 256 + Int(lo & 0xFF)] ^ t[6 * 256 + Int((lo >> 8) & 0xFF)]
                        ^ t[5 * 256 + Int((lo >> 16) & 0xFF)] ^ t[4 * 256 + Int(lo >> 24)]
                        ^ t[3 * 256 + Int(hi & 0xFF)] ^ t[2 * 256 + Int((hi >> 8) & 0xFF)]
                        ^ t[256 + Int((hi >> 16) & 0xFF)] ^ t[Int(hi >> 24)]
                    p += 8
                    remaining -= 8
                }
                while remaining > 0 {
                    crc = (crc >> 8) ^ t[Int((crc ^ UInt32(p[0])) & 0xFF)]
                    p += 1
                    remaining -= 1
                }
                return crc ^ 0xFFFFFFFF
            }
        }
    }
}

// ── Data Helpers ────────────────────────────────────────────────────────────

extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }

    func readLE<T: FixedWidthInteger>(at offset: inout Int) -> T {
        let size = MemoryLayout<T>.size
        let value = self.subdata(in: offset..<offset+size)
            .withUnsafeBytes { $0.loadUnaligned(as: T.self) }
        offset += size
        return T(littleEndian: value)
    }

    /// Decode a fixed-size, null-padded UTF-8 field without reading past its end
    /// (String(cString:) would overrun if the peer omits the terminator).
    func nullTerminatedUTF8String() -> String {
        let bytes = prefix { $0 != 0 }
        return String(decoding: bytes, as: UTF8.self)
    }
}
