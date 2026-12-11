// =============================================================================
// PasswordTests.swift — Pairing with this Mac's password
// =============================================================================
// RFC 9380's own vectors, an independent reference's values (the PC's
// SecureChannelTests.cpp has the same), both sides against each other, the
// limit on wrong passwords, and how the password is kept.
// =============================================================================

import XCTest
import CryptoKit
@testable import ExternalDisplay

final class PasswordTests: XCTestCase {

    private func hex(_ text: String) -> Data {
        var data = Data()
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            data.append(UInt8(text[index..<next], radix: 16)!)
            index = next
        }
        return data
    }

    private func text(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
    private func text(_ key: SymmetricKey) -> String { key.withUnsafeBytes { text(Data($0)) } }

    private let macId = Data(0..<16)

    // ── The point made from a hash ──────────────────────────────────────────

    func testAHashBecomesAPointAsInRfc9380() {
        let dst = Data("QUUX-V01-CS02-with-P256_XMD:SHA-256_SSWU_NU_".utf8)   // appendix J.1.2
        XCTAssertEqual(text(P256Map.point(Data(), dst: dst)),
                       "04f871caad25ea3b59c16cf87c1894902f7e7b2c822c3d3f73596c5ace8ddd14d1"
                       + "87b9ae23335bee057b99bac1e68588b18b5691af476234b8971bc4f011ddc99b")
        XCTAssertEqual(text(P256Map.point(Data("abc".utf8), dst: dst)),
                       "04fc3f5d734e8dce41ddac49f47dd2b8a57257522a865c124ed02b92b5237befa4"
                       + "fe4d197ecf5a62645b9690599e1d80e82c500b22ac705a0b421fac7b47157866")
        for i in 0..<40 {   // always a point of the curve (CryptoKit checks it)
            XCTAssertNoThrow(try P256.KeyAgreement.PublicKey(x963Representation: P256Map.point(Data([UInt8(i)]), dst: dst)))
        }
    }

    // ── The exchange ────────────────────────────────────────────────────────

    func testTheExchangeMatchesTheReference() throws {
        let verifier = PasswordPairing.verifier(password: "correct horse", macId: macId)
        XCTAssertEqual(text(verifier), "4849ce26beecbc6e62f9b07e04cf8fb44f198143c1028d76232348cf9e5d3811")
        XCTAssertEqual(PasswordPairing.verifier(password: "  correct horse\n", macId: macId), verifier, "spaces around it")
        XCTAssertNotEqual(PasswordPairing.verifier(password: "correct Horse", macId: macId), verifier)
        XCTAssertNotEqual(PasswordPairing.verifier(password: "correct horse", macId: Data(1..<17)), verifier, "per Mac")
        let transcript = hex("c8fe36d115ba12685b4d6c3447888b47caa7d7928b0fa0620c39465719ac9a8a")
        let ecdh = hex("7efcbdc95c17bb8ba537425395c51dc046f840222bd5de96739f307160fa900d")
        let generator = PasswordPairing.generator(verifier: verifier, transcriptHash: transcript)
        XCTAssertEqual(text(generator), "04738c856c2503cbc177c3db362287920e51098c56c75a2237e55bd8a653b50f07"
                       + "36ceb0760ea58fb419e9f13dc92dd582eaa38a84e6589da429473b34089b710c")
        let pc = try P256.KeyAgreement.PrivateKey(rawRepresentation: hex("a7a3ba7c7221677ce4694b717a51a2af770fca68b0c2ac21148ebd20da86b538"))
        let mac = try P256.KeyAgreement.PrivateKey(rawRepresentation: hex("fca426b47044140c70798092b05f57edc0b8234c507351bb541c73e073db77bb"))
        let pcShare = try PasswordPairing.share(pc, generator: generator), macShare = try PasswordPairing.share(mac, generator: generator)
        XCTAssertEqual(text(pcShare), "77184f18339e22db97d5c37087202431709deae950b9cde70f7de1732af98c2c")
        XCTAssertEqual(text(macShare), "e37a942a2c364abf323da09c59021d4610ffdd8874924815f7f3c17e196e38fa")
        let agreed = try PasswordPairing.agree(mac, peerShare: pcShare)
        XCTAssertEqual(agreed, try PasswordPairing.agree(pc, peerShare: macShare), "both sides have the same")
        XCTAssertEqual(text(agreed), "440ef4b4a45e249cdb8912d0239455d4bf8757ca9c22e95063c1798895dbc9dd")
        let keys = PasswordPairing.keys(sharedSecret: ecdh, agreed: agreed, transcript: transcript, pcShare: pcShare, macShare: macShare)
        XCTAssertEqual(text(keys.transcriptHash), "ea81e1d35db05f957246631188d48d893b73f4beba3f4b98d8764465d88eb717")
        XCTAssertEqual(text(keys.confirmWin), "b3ffc0082a5ea02eaaa04931dfc1054d5ba58545a464c14f0b55b08dc4edb598")
        XCTAssertEqual(text(keys.confirmMac), "58e0da1d0cca4fd176868cdf9614595cdcc135df2218b338accdf37900599b5a")
        XCTAssertEqual(text(keys.pairingKey), "720248a9dcf20b56bcd6b09e48812a07cea81feebb2db0d8380f9a469cff831a")
        XCTAssertEqual(text(KeySchedule.confirmation(keys.confirmWin, transcriptHash: keys.transcriptHash)),
                       "ccd5e294c369036f9a1800a28405157469e543ad85765f1b1eaf63bc57949749")
    }

    func testOnlyTheRightPasswordGivesTheSameKeys() throws {
        let transcript = Data(SHA256.hash(data: Data("a handshake".utf8))), ecdh = Data(repeating: 7, count: 32)
        func side(_ password: String) throws -> (secret: P256.KeyAgreement.PrivateKey, share: Data) {
            let secret = P256.KeyAgreement.PrivateKey()
            let generator = PasswordPairing.generator(verifier: PasswordPairing.verifier(password: password, macId: macId),
                                                      transcriptHash: transcript)
            return (secret, try PasswordPairing.share(secret, generator: generator))
        }
        let mac = try side("open sesame"), right = try side("open sesame"), wrong = try side("open sesam")
        func keys(_ pc: (secret: P256.KeyAgreement.PrivateKey, share: Data), asMac: Bool) throws -> String {
            let agreed = try asMac ? PasswordPairing.agree(mac.secret, peerShare: pc.share)
                : PasswordPairing.agree(pc.secret, peerShare: mac.share)
            return text(PasswordPairing.keys(sharedSecret: ecdh, agreed: agreed, transcript: transcript,
                                             pcShare: pc.share, macShare: mac.share).confirmWin)
        }
        XCTAssertEqual(try keys(right, asMac: true), try keys(right, asMac: false))
        XCTAssertNotEqual(try keys(wrong, asMac: true), try keys(wrong, asMac: false))
        XCTAssertNotEqual(mac.share, try side("open sesame").share, "new numbers every time: nothing to compare")
        // What is no point of the curve, or no share at all
        XCTAssertThrowsError(try PasswordPairing.agree(mac.secret, peerShare: Data(repeating: 0xFF, count: 32)))
        XCTAssertThrowsError(try PasswordPairing.agree(mac.secret, peerShare: right.share.dropLast()))
    }

    // ── Wrong passwords ─────────────────────────────────────────────────────

    func testFiveWrongPasswordsThenAPauseThatGrows() {
        var gate = PasswordGate()
        var now = 1000.0
        for pause in [60.0, 300, 900, 3600, 3600] {
            XCTAssertEqual(gate.wait(now: now), 0)
            for i in 1...5 { XCTAssertEqual(gate.failed(now: now), i == 5, "the fifth closes it") }
            XCTAssertEqual(gate.wait(now: now), pause, accuracy: 0.001)
            XCTAssertGreaterThan(gate.wait(now: now + pause - 1), 0)
            now += pause
        }
        gate.reset()   // a right one
        XCTAssertEqual(gate.wait(now: now), 0)
        for _ in 1...4 { XCTAssertFalse(gate.failed(now: now)) }
        XCTAssertFalse(gate.failed(now: now + 90_000), "a day later it starts afresh")
        XCTAssertEqual(gate.wrong, 1)
    }

    // ── How it is kept ──────────────────────────────────────────────────────

    func testThePasswordIsKeptAsAVerifierForThisUserOnly() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("password-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let password = AccessPassword(directory: dir, macId: macId)
        XCTAssertNil(password.verifier)
        XCTAssertFalse(password.set("12345"), "too short")
        XCTAssertNil(password.setAt)
        XCTAssertTrue(password.set("parola sécrète"))
        XCTAssertNotNil(password.setAt)
        let file = dir.appendingPathComponent("access-password.json")
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("parola"))
        // After a restart the same; e + accent typed as two characters is the same letter
        let again = AccessPassword(directory: dir, macId: macId)
        XCTAssertEqual(again.verifier, PasswordPairing.verifier(password: "parola se\u{301}cre\u{300}te", macId: macId))
        again.remove()
        XCTAssertNil(again.verifier)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertNil(AccessPassword(directory: dir, macId: macId).verifier)
    }

    func testWhatMakesAPassword() {
        XCTAssertNotNil(PasswordPairing.problem(with: "  abc  "))
        XCTAssertNil(PasswordPairing.problem(with: "abcdef"))
        XCTAssertNotNil(PasswordPairing.problem(with: String(repeating: "a", count: 65)))
    }

    // ── On the wire ─────────────────────────────────────────────────────────

    func testTheNumbersOnTheWire() {   // NetworkTests.cpp, IdentityTests.cpp: the same
        XCTAssertEqual(MessageType.who.rawValue, 0x03)
        XCTAssertEqual(MessageType.iAm.rawValue, 0x04)
        XCTAssertEqual(MessageType.passwordShare.rawValue, 0x85)
        XCTAssertEqual(HandshakeMode.password.rawValue, 2)
        XCTAssertEqual(PairRejectReason.wrongPassword.rawValue, 8)
        XCTAssertEqual(PairRejectReason.passwordPaused.rawValue, 9)
        XCTAssertEqual(HandshakeExtension.featurePassword, 512)
        XCTAssertEqual(HandshakeExtension.macFeaturePassword, 2)
    }
}
