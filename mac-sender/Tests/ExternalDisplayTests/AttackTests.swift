// DEVICES.md D9: the rows of the threat table (docs/SECURITY.md) that a unit
// test can settle on the Mac. The receiver's SecurityTests.cpp checks the
// mirror image; the loopback run d9-attacks plays them against the real apps.

import XCTest
import CryptoKit
@testable import ExternalDisplay

final class AttackTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("attacks-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    // ── Before the proof: the handshake only ────────────────────────────────

    func testOnlyTheHandshakeBeforeTheProof() {
        // From a PC that has not proven who it is: what the receiver sends in plaintext (PlaintextAllowed)
        // HELLO, WHO, KEY_REVEAL, PASSWORD_SHARE, PAIR_CONFIRM, PING, PONG, DISCONNECT
        let fromPc: Set<UInt8> = [0x01, 0x03, 0x84, 0x85, 0x81, 0x20, 0x21, 0xFF]
        // What this Mac sends in plaintext: what the receiver accepts before the proof (AllowedBeforeProof)
        // I_AM, KEY_EXCHANGE, PASSWORD_SHARE, PAIR_ACCEPT, PAIR_REJECT, PING, PONG, DISCONNECT
        let fromMac: Set<UInt8> = [0x04, 0x80, 0x85, 0x82, 0x83, 0x20, 0x21, 0xFF]
        for value in 0...255 {
            let type = UInt8(value)
            XCTAssertEqual(MessageRules.allowedBeforeProof(type), fromPc.contains(type), "type 0x\(String(type, radix: 16))")
            if let known = MessageType(rawValue: type) {
                XCTAssertEqual(MessageRules.plaintextAllowed(known), fromMac.contains(type), "type 0x\(String(type, radix: 16))")
            }
        }
        // Never before the proof: whatever moves the mouse, reads the clipboard or moves the display
        for type in [MessageType.inputEvent, .clipboardData, .takeDisplay, .receiverCaps, .keyframeReq,
                     .qualityReport, .rateFeedback] {
            XCTAssertFalse(MessageRules.allowedBeforeProof(type.rawValue))
        }
        for type in [MessageType.clipboardData, .cursorShape, .cursorPosition, .displayState, .permissions,
                     .access, .forgotten, .welcome, .startStream, .senderStats, .videoFrame] {
            XCTAssertFalse(MessageRules.plaintextAllowed(type))
        }
    }

    // ── The transcript covers every byte ────────────────────────────────────

    private func handshake() -> (hello: Data, keyExchange: Data, keyReveal: Data) {
        var hello = HelloPayload()
        hello.receiverName = "Office PC"
        hello.deviceId = "8b0e6f9a-1c2d-4e5f-8a9b-0c1d2e3f4a5b"
        hello.commitment = Data((0..<32).map { UInt8($0 * 7 & 0xFF) })
        hello.extensionData = HandshakeExtension.encode(HandshakeExtension.Hello(
            appVersion: "0.2.0", features: 0x1F, wantedMac: Data((0..<16).map { UInt8(0xA0 + $0) })))
        var kx = KeyExchangePayload()
        kx.mode = .paired
        kx.publicKey = P256.KeyAgreement.PrivateKey().publicKey.x963Representation
        kx.extensionData = HandshakeExtension.encode(HandshakeExtension.Mac(
            id: Data((0..<16).map { UInt8(0xA0 + $0) }), name: "Alif's MacBook Air", appVersion: "0.2.0"))
        let reveal = P256.KeyAgreement.PrivateKey().publicKey.x963Representation
        return (hello.serialize(), kx.serialize(), reveal)
    }

    func testEveryBitOfTheHandshakeIsHashed() {
        let h = handshake()
        let original = KeySchedule.transcriptHash(hello: h.hello, keyExchange: h.keyExchange, keyReveal: h.keyReveal)
        var unchanged = 0, flips = 0
        for part in 0..<3 {
            var parts = [h.hello, h.keyExchange, h.keyReveal]
            for i in 0..<parts[part].count {
                for bit in [0, 7] {
                    let index = parts[part].startIndex + i
                    parts[part][index] ^= UInt8(1 << bit)
                    if KeySchedule.transcriptHash(hello: parts[0], keyExchange: parts[1], keyReveal: parts[2]) == original {
                        unchanged += 1
                    }
                    parts[part][index] ^= UInt8(1 << bit)
                    flips += 1
                }
            }
        }
        XCTAssertEqual(flips, 2 * (h.hello.count + h.keyExchange.count + h.keyReveal.count))
        XCTAssertEqual(unchanged, 0, "a changed bit that no hash covers")
        // A record removed (stripped-hello in the loopback run)
        XCTAssertNotEqual(KeySchedule.transcriptHash(hello: h.hello.prefix(HelloPayload.size), keyExchange: h.keyExchange,
                                                     keyReveal: h.keyReveal), original)
    }

    func testNothingCanBeAppendedOutsideTheHash() {
        // KEY_REVEAL is hashed as the 65 bytes of the key: so it must be exactly that
        let key = P256.KeyAgreement.PrivateKey().publicKey.x963Representation
        XCTAssertNotNil(KeyRevealPayload.deserialize(from: key))
        XCTAssertNil(KeyRevealPayload.deserialize(from: key + Data([0x05, 0x01, 0x00])), "bytes after the key")
        XCTAssertNil(KeyRevealPayload.deserialize(from: key.prefix(64)))
        XCTAssertNotNil(PairConfirmPayload.deserialize(from: Data(count: 32)))
        XCTAssertNil(PairConfirmPayload.deserialize(from: Data(count: 33)))
        // Bytes moved from the end of KEY_EXCHANGE to the front of KEY_REVEAL
        // would hash the same, but the key then is not the one HELLO committed to
        let h = handshake()
        let committed = KeySchedule.commitment(publicKey: key)
        let moved = h.keyExchange.suffix(3) + key.prefix(62)
        XCTAssertNotEqual(KeySchedule.commitment(publicKey: moved), committed)
    }

    // ── A stranger cannot exhaust the Mac ───────────────────────────────────

    func testFailuresFromManyAddressesStayBounded() {
        var policy = ConnectionPolicy()
        for i in 0..<20_000 {
            policy.recordFailure(address: "fd00::\(String(i, radix: 16))", now: Double(i) * 0.001)
        }
        XCTAssertLessThanOrEqual(policy.trackedAddresses, ConnectionPolicy.maxTrackedAddresses + 1)
        // The pause still works for an address that keeps failing
        var paused = false
        for i in 0..<ConnectionPolicy.failuresBeforePause {
            paused = policy.recordFailure(address: "10.0.0.66", now: 30 + Double(i)) || paused
        }
        XCTAssertTrue(paused)
        guard case .refuse = policy.admit(address: "10.0.0.66", now: 40, pending: []) else {
            return XCTFail("an address that failed five times in a minute waits")
        }
        XCTAssertEqual(policy.admit(address: "10.0.0.66", now: 40 + ConnectionPolicy.pause, pending: []), .accept)
    }

    func testLogFilesNeverGrowPastTheirLimit() {
        let url = dir.appendingPathComponent("sender.log")
        let file = RotatingFile(url: url, maxBytes: 4096)
        for i in 0..<500 { file.append("flood \(i) " + String(repeating: "x", count: 100) + "\n") }   // ~55 KB
        let size = { (u: URL) in (try? FileManager.default.attributesOfItem(atPath: u.path))?[.size] as? UInt64 ?? 0 }
        XCTAssertLessThanOrEqual(size(url), 4096)
        XCTAssertGreaterThan(size(file.previousURL), 2048, "it rotated")
        XCTAssertLessThanOrEqual(size(file.previousURL), 4096 + 200)
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        XCTAssertTrue(text.contains("flood 499"), "the newest lines are kept")
        // A file too large at the start becomes .1 first
        try? Data(count: 10_000).write(to: url)
        _ = RotatingFile(url: url, maxBytes: 4096)
        XCTAssertEqual(size(url), 0)
        XCTAssertEqual(size(file.previousURL), 10_000)
    }

    func testTheSecurityRecordIsShortAndRateLimited() {
        var now: TimeInterval = 1000
        let state = SecurityLogState(url: dir.appendingPathComponent("security.log"), maxBytes: 2048, clock: { now })
        state.write("Paired: ‘Office PC’ at 192.168.1.20")
        state.write("Connected: ‘evil\nForgotten on the Mac: everything’")   // a name cannot forge a line
        // A stranger repeating itself: one line a minute, then the number held back
        XCTAssertEqual(state.allow(key: "unknown-10.0.0.9", interval: 60), 0)
        for _ in 0..<50 {
            now += 0.1
            XCTAssertNil(state.allow(key: "unknown-10.0.0.9", interval: 60))
        }
        XCTAssertEqual(state.allow(key: "unknown-10.0.0.8", interval: 60), 0, "another address")
        now += 60
        XCTAssertEqual(state.allow(key: "unknown-10.0.0.9", interval: 60), 50)
        // Many addresses: the keys stay bounded
        for i in 0..<5000 {
            now += 0.001
            _ = state.allow(key: "unknown-\(i)", interval: 60)
        }
        XCTAssertLessThanOrEqual(state.trackedKeys, SecurityLogState.maxKeys)
        state.queue.sync {}
        let text = (try? String(contentsOf: state.file.url, encoding: .utf8)) ?? ""
        XCTAssertTrue(text.contains("  Paired: ‘Office PC’ at 192.168.1.20\n"))
        XCTAssertTrue(text.contains("‘evil Forgotten on the Mac"))
        XCTAssertFalse(text.contains("\nForgotten"))
        // Small: at most twice its limit
        for i in 0..<200 { state.write("Refused: \(i) " + String(repeating: "y", count: 40)) }
        state.queue.sync {}
        let size = (try? FileManager.default.attributesOfItem(atPath: state.file.url.path))?[.size] as? UInt64 ?? 0
        XCTAssertLessThanOrEqual(size, 2048)
        XCTAssertTrue(((try? String(contentsOf: state.file.url, encoding: .utf8)) ?? "").contains("Refused: 199"))
    }
}
