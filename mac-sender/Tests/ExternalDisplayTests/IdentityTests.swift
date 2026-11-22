// DEVICES.md D2: handshake extensions (the same bytes and keys
// tests/IdentityTests.cpp and tests/SecureChannelTests.cpp check on Windows,
// computed a third time independently), names, this Mac's ID, a second copy.

import XCTest
import CryptoKit
@testable import ExternalDisplay

final class IdentityTests: XCTestCase {

    private func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
    private func hex(_ key: SymmetricKey) -> String { key.withUnsafeBytes { hex(Data($0)) } }

    // The keys of SecureChannelTests
    private let macPriv = try! P256.KeyAgreement.PrivateKey(rawRepresentation:
        Data(hexString: "c9afa9d845ba75166b5c215767b1d6934e50c3db36e89b127b8a622b120f6721"))
    private let winPriv = try! P256.KeyAgreement.PrivateKey(rawRepresentation:
        Data(hexString: "519b423d715f8b581f4fa8ee59f4771a5b44c8130b4e3eacca54a56dda72b464"))

    private let helloExtensionHex = "0105302e322e30020401000000"
    private let macExtensionHex = "0105302e322e300310000102030405060708090a0b0c0d0e0f040c416c6966e2809973204d6163"

    private func testHello(withExtension: Bool) -> HelloPayload {
        var hello = HelloPayload()
        hello.receiverName = "TEST-PC"
        hello.udpPort = 9877
        hello.deviceId = "0123456789abcdef"
        hello.commitment = KeySchedule.commitment(publicKey: winPriv.publicKey.x963Representation)
        if withExtension { hello.extensionData = Data(hexString: helloExtensionHex) }
        return hello
    }

    func testExtensionBytesSharedWithWindows() {
        let hello = HandshakeExtension.encode(
            HandshakeExtension.Hello(appVersion: "0.2.0", features: HandshakeExtension.featureMacIdentity))
        XCTAssertEqual(hex(hello), helloExtensionHex)
        let mac = HandshakeExtension.encode(
            HandshakeExtension.Mac(id: Data(0..<16), name: "Alif\u{2019}s Mac", appVersion: "0.2.0"))
        XCTAssertEqual(hex(mac), macExtensionHex)
        XCTAssertEqual(HandshakeExtension.parseHello(hello), HandshakeExtension.Hello(appVersion: "0.2.0", features: 1))
        XCTAssertEqual(HandshakeExtension.parseMac(mac),
                       HandshakeExtension.Mac(id: Data(0..<16), name: "Alif\u{2019}s Mac", appVersion: "0.2.0"))
    }

    /// D8: the Mac a PC is looking for, in HELLO (tests/IdentityTests.cpp has the same bytes)
    func testWantedMacBytesSharedWithWindows() {
        let wantedHex = "0105302e322e3002041f0000000510000102030405060708090a0b0c0d0e0f"
        let hello = HandshakeExtension.Hello(appVersion: "0.2.0", features: 0x1F, wantedMac: Data(0..<16))
        XCTAssertEqual(hex(HandshakeExtension.encode(hello)), wantedHex)
        XCTAssertEqual(HandshakeExtension.parseHello(Data(hexString: wantedHex)), hello)
        XCTAssertEqual(HandshakeExtension.featureKeptDisplay, 16)
        XCTAssertNil(HandshakeExtension.parseHello(Data([0x05, 15] + [UInt8](repeating: 0, count: 15))),
                     "a wanted Mac of 15 bytes")
        XCTAssertNil(HandshakeExtension.parseHello(Data([0x05, 16] + [UInt8](repeating: 0, count: 16)
                                                        + [0x05, 16] + [UInt8](repeating: 1, count: 16))), "twice")
        // A PC that names no Mac (a typed address, the command line) sends no record
        XCTAssertEqual(hex(HandshakeExtension.encode(HandshakeExtension.Hello(appVersion: "0.2.0", features: 1))),
                       helloExtensionHex)
        XCTAssertEqual(PairRejectReason.notThisMac.rawValue, 7)
        XCTAssertEqual(DisplayStatePayload.State.reconnecting.rawValue, 6)
        let state = DisplayStatePayload(state: .reconnecting, otherName: "PC A")
        XCTAssertEqual(DisplayStatePayload.deserialize(from: state.serialize()), state)
    }

    func testTranscriptWithExtensionsMatchesWindows() throws {
        let hello = testHello(withExtension: true)
        var kx = KeyExchangePayload()
        kx.mode = .paired
        kx.publicKey = macPriv.publicKey.x963Representation
        kx.extensionData = Data(hexString: macExtensionHex)
        XCTAssertEqual(kx.flags, HandshakeExtension.keyExchangeFlagExtensions, "a new Mac always says it reads extensions")
        XCTAssertEqual(hex(kx.serialize()), "01010000000000000460fed4ba255a9d31c961eb74c6356d68c049b8923b61fa6ce669622e60f29fb67903fe1008b8bc99a41ae9e95628bc64f2f1b20c2d7e9f5177a3c294d4462299" + macExtensionHex)

        let reveal = winPriv.publicKey.x963Representation
        let th = KeySchedule.transcriptHash(hello: hello.serialize(), keyExchange: kx.serialize(), keyReveal: reveal)
        XCTAssertEqual(hex(th), "f4ae921817da9a87bb42ef33d122099d701f714e55440aa6971c9823525e20f1")
        let z = try KeySchedule.sharedSecret(privateKey: macPriv, peerPublicKey: reveal)
        let fresh = KeySchedule.derive(sharedSecret: z, pairingKey: nil, transcriptHash: th)
        XCTAssertEqual(fresh.verificationCode, "606871")
        XCTAssertEqual(hex(fresh.confirmWin), "f267222119808a0f38b57ae76f4cd8930c1f79203932b95040a4fe55c5338e67")
        XCTAssertEqual(hex(fresh.confirmMac), "3f4376676a7d1be3674254c4a8dc3c17f68f9187de3d0ff1879b0966a6dbf32f")
        XCTAssertEqual(hex(fresh.controlMacToWin), "2c3958a103214cf4f1fb4b1355f2cfdd37fc55cffcc1f36394b8f1d84a470974")
        XCTAssertEqual(hex(fresh.videoMacToWin), "5c9013336f76e12169534781e7e989fba792e96233253a80dcc4de495ce2f6ac")
        XCTAssertEqual(hex(fresh.pairingKey), "7ba49f9570a2dae686fd576ef80c86eec5574f32241e344a2ec3e765952dad47")
        XCTAssertEqual(hex(KeySchedule.confirmation(fresh.confirmWin, transcriptHash: th)),
                       "9f9016bf295e60785486997740e553b2e7206652c204ade2cb008c34a4682594")
        let paired = KeySchedule.derive(sharedSecret: z, pairingKey: Data(0..<32), transcriptHash: th)
        XCTAssertEqual(paired.verificationCode, "971929")
        XCTAssertEqual(hex(paired.confirmWin), "88ac5276974f847ca3b54b8faa141dc91a5ec2deed2dfbb520bc788f10cadc4a")
        XCTAssertEqual(hex(paired.confirmMac), "dac8b0932b1420ec43cd1f947ba8b112980d2f0bac6b828c4f899f678155f97b")

        // A new Mac answering a 0.1.0 PC: no extension either way, the flag still hashed
        var plain = kx
        plain.extensionData = Data()
        let legacy = KeySchedule.transcriptHash(hello: testHello(withExtension: false).serialize(),
                                                keyExchange: plain.serialize(), keyReveal: reveal)
        XCTAssertEqual(hex(legacy), "bde2be1bd8d930e62848e5bca4fc9619e296586b16f51e17b8fd71a3577a21b8")
        XCTAssertEqual(KeySchedule.derive(sharedSecret: z, pairingKey: nil, transcriptHash: legacy).verificationCode, "041485")

        // Any change to the identity changes the transcript
        var renamed = kx
        renamed.extensionData = HandshakeExtension.encode(
            HandshakeExtension.Mac(id: Data(0..<16), name: "Alif\u{2019}s Mac!", appVersion: "0.2.0"))
        XCTAssertNotEqual(KeySchedule.transcriptHash(hello: hello.serialize(), keyExchange: renamed.serialize(),
                                                     keyReveal: reveal), th)
    }

    func testHelloFromEitherPC() {
        // A 0.1.0 PC: exactly 162 bytes, no extension
        let old = HelloPayload.deserialize(from: testHello(withExtension: false).serialize())
        XCTAssertEqual(old?.extensionData.isEmpty, true)
        // A new one: the extension follows, and the 162 bytes read the same as before
        let new = HelloPayload.deserialize(from: testHello(withExtension: true).serialize())
        XCTAssertEqual(new?.receiverName, "TEST-PC")
        XCTAssertEqual(new?.deviceId, "0123456789abcdef")
        XCTAssertEqual(new.map { hex($0.extensionData) }, helloExtensionHex)
    }

    func testHostileExtensions() {
        XCTAssertEqual(HandshakeExtension.parseMac(Data()), HandshakeExtension.Mac(), "no records: nothing said")
        XCTAssertNil(HandshakeExtension.parseMac(Data([0x03])), "a record header cut short")
        XCTAssertNil(HandshakeExtension.parseMac(Data([0x03, 16, 1, 2])), "a value cut short")
        XCTAssertNil(HandshakeExtension.parseMac(Data([0x03, 15] + [UInt8](repeating: 0, count: 15))), "an ID of 15 bytes")
        XCTAssertNil(HandshakeExtension.parseMac(Data([0x04, 2, 0xC3, 0x28])), "a name that is not UTF-8")
        XCTAssertNil(HandshakeExtension.parseMac(Data([0x04, 2, 0xC0, 0x80])), "an overlong NUL")
        XCTAssertNil(HandshakeExtension.parseMac(Data([0x04, 3, 0xED, 0xA0, 0x80])), "a lone surrogate")
        XCTAssertNil(HandshakeExtension.parseMac(Data([0x04, 0])), "an empty name")
        XCTAssertNil(HandshakeExtension.parseMac(Data([0x04, 64] + [UInt8](repeating: 0x41, count: 64))), "64 bytes")
        XCTAssertNil(HandshakeExtension.parseMac(Data([0x04, 1, 0x41, 0x04, 1, 0x42])), "a name twice")
        XCTAssertNil(HandshakeExtension.parseMac(Data([0x01, 33] + [UInt8](repeating: 0x31, count: 33))), "version too long")
        XCTAssertEqual(HandshakeExtension.parseMac(Data([0x7F, 3, 1, 2, 3, 0x04, 1, 0x41]))?.name, "A",
                       "a later version's record is skipped")
        XCTAssertNil(HandshakeExtension.parseHello(Data([0x02, 3, 1, 0, 0])), "features must be 4 bytes")
        XCTAssertNil(HandshakeExtension.parseHello(Data([0x02, 4, 0, 0, 0, 0, 0x02, 4])), "cut after a whole record")

        // Cut anywhere: invalid, or valid with the records before the cut
        let full = Data(hexString: macExtensionHex)
        for length in 0..<full.count {
            let mac = HandshakeExtension.parseMac(full.prefix(length))
            if let mac {
                XCTAssertTrue(mac.id == nil || mac.id == Data(0..<16), "cut at \(length)")
                XCTAssertTrue(mac.name.isEmpty || mac.name == "Alif\u{2019}s Mac", "cut at \(length)")
            }
        }
        // Random bytes: never a crash, an ID is always 16 bytes
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<2000 {
            let bytes = Data((0..<Int.random(in: 0...80, using: &generator)).map { _ in UInt8.random(in: 0...255, using: &generator) })
            if let mac = HandshakeExtension.parseMac(bytes) {
                XCTAssertTrue(mac.id == nil || mac.id?.count == 16)
                XCTAssertLessThanOrEqual(mac.name.utf8.count, 63)
            }
            _ = HandshakeExtension.parseHello(bytes)
        }
    }

    func testNames() {
        XCTAssertEqual(DeviceName.sanitized("  Alif\u{2019}s\tMac  "), "Alif\u{2019}s Mac")
        XCTAssertEqual(DeviceName.sanitized("Studio\u{202E}caM"), "StudiocaM", "no direction tricks")
        XCTAssertEqual(DeviceName.sanitized("a\u{0}b\u{85}c\u{200B}d\u{FEFF}"), "abcd")
        XCTAssertEqual(DeviceName.sanitized("Two   spaces\n\nand lines"), "Two spaces and lines")
        XCTAssertEqual(DeviceName.sanitized(String(repeating: "\u{E9}", count: 40)).utf8.count, 62,
                       "cut between characters")
        XCTAssertEqual(DeviceName.sanitized("\n \t"), "")
        XCTAssertEqual(DeviceName.sanitized("👩‍💻 Studio"), "👩‍💻 Studio", "emoji and joiners stay")

        XCTAssertEqual(StreamSender.serviceName(for: "Studio"), "ExternalDisplay-Studio")
        XCTAssertLessThanOrEqual(StreamSender.serviceName(for: String(repeating: "\u{E9}", count: 63)).utf8.count, 63,
                                 "one DNS label")
    }

    func testIdentityCreatedOnceRenamedAndKept() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("identity-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let first = MacIdentity(directory: dir, computerName: "Studio")
        XCTAssertEqual(first.id.count, 16)
        XCTAssertEqual(first.name, "Studio")
        XCTAssertEqual(first.idHex.count, 32)
        XCTAssertEqual(first.shortTag, String(first.idHex.prefix(4)))

        // The computer was renamed: same ID, the name follows the computer
        let again = MacIdentity(directory: dir, computerName: "Renamed Studio")
        XCTAssertEqual(again.id, first.id)
        XCTAssertEqual(again.name, "Renamed Studio")

        // A chosen name is kept, cleaned, and survives a restart
        XCTAssertEqual(again.setName("  Desk\nMac "), "Desk Mac")
        XCTAssertEqual(MacIdentity(directory: dir, computerName: "Renamed Studio").name, "Desk Mac")
        // Empty, or the computer's own name: follow the computer again
        XCTAssertEqual(again.setName(""), "Renamed Studio")
        XCTAssertEqual(again.chosenName, "")
        again.setName("Renamed Studio")
        XCTAssertEqual(again.chosenName, "")

        // Another Mac (another folder) has another ID
        let other = dir.appendingPathComponent("other")
        XCTAssertNotEqual(MacIdentity(directory: other, computerName: "Studio").id, first.id)
        // A damaged file: a new ID rather than a crash
        try Data("{".utf8).write(to: dir.appendingPathComponent("identity.json"))
        XCTAssertNotEqual(MacIdentity(directory: dir, computerName: "Studio").id, first.id)

        XCTAssertNil(MacIdentity.idFromHex("00112233445566778899aabbccddeef"), "31 digits")
        XCTAssertNil(MacIdentity.idFromHex("+0112233445566778899aabbccddeeff"), "a sign")
        XCTAssertEqual(MacIdentity.idFromHex("000102030405060708090A0B0C0D0E0F"), Data(0..<16))
    }

    func testPairedPCsWithTheSameName() {
        let now = Date()
        let list = PairingManager.labelled([
            .init(id: "3f2a91c0-0000-4000-8000-000000000001", name: "Office PC", pairedAt: now),
            .init(id: "9b01c3d4-0000-4000-8000-000000000002", name: "office pc", pairedAt: now),
            .init(id: "77aa", name: "Laptop", pairedAt: now),
        ])
        XCTAssertEqual(list.map(\.label), ["Office PC · 3f2a", "office pc · 9b01", "Laptop"])
    }

    func testSecondCopy() {
        XCTAssertEqual(AppInstance.number(arguments: ["app"], environment: [:]), 1)
        XCTAssertEqual(AppInstance.number(arguments: ["app", "--instance=2"], environment: [:]), 2)
        XCTAssertEqual(AppInstance.number(arguments: ["app"], environment: ["EXDP_INSTANCE": "3"]), 3)
        XCTAssertEqual(AppInstance.number(arguments: ["app", "--instance=99"], environment: [:]), 1)
        XCTAssertEqual(AppInstance.tcpPort(for: 1), ProtocolConstants.tcpPort)
        XCTAssertEqual(AppInstance.tcpPort(for: 2), ProtocolConstants.tcpPort + 10)
        XCTAssertEqual(AppInstance.logFileName(for: 2), "sender-2.log")
        XCTAssertEqual(AppInstance.dataDirectory(for: 1).lastPathComponent, "ExternalDisplay")
        XCTAssertEqual(AppInstance.dataDirectory(for: 2).lastPathComponent, "instance-2")
        XCTAssertEqual(AppInstance.computerName(base: "Studio", for: 2), "Studio (copy 2)")
        XCTAssertLessThanOrEqual(AppInstance.computerName(base: String(repeating: "x", count: 80), for: 2).utf8.count, 63)
    }
}
