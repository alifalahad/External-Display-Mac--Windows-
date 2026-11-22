// DEVICES.md D6: what each paired PC may do, stored with its pairing, and the
// messages that tell the PC. The message bytes are checked on Windows too
// (tests/NetworkTests.cpp, the same constants).

import XCTest
@testable import ExternalDisplay

final class DeviceRightsTests: XCTestCase {
    private var dir: URL!
    private let key = Data(repeating: 9, count: 32)

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("rights-tests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    private var storeURL: URL { dir.appendingPathComponent("pairings-v2.json") }

    private func drainMain() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }

    // ── Storage: the update keeps every pairing (rule 4) ────────────────────

    /// A file written before D6: name, key and date only
    func testPairingsFromBeforeD6GetTodaysBehaviour() throws {
        let old = #"{"dev-1":{"name":"Office PC","pairingKey":"\#(key.base64EncodedString())","pairedAt":700000000}}"#
        try Data(old.utf8).write(to: storeURL)
        let pm = PairingManager(directory: dir)
        XCTAssertEqual(pm.pairingKey(for: "dev-1"), key, "the key survives")
        XCTAssertEqual(pm.permissions(for: "dev-1"), DevicePermissions(), "everything allowed, as before")
        let defaults = DevicePermissions()
        XCTAssertTrue(defaults.control && defaults.clipboard && defaults.connectsOnItsOwn && !defaults.askBeforeTakingDisplay)
        XCTAssertEqual(pm.shownName(for: "dev-1"), "Office PC")
        drainMain()
        XCTAssertNil(pm.pairedDevices.first?.lastConnected)
    }

    /// The app of D5 reads the D6 file: unknown keys are ignored
    func testAnOlderAppStillReadsTheFile() throws {
        let pm = PairingManager(directory: dir)
        pm.savePairing(deviceId: "dev-1", deviceName: "Office PC", pairingKey: key)
        pm.setPermissions(DevicePermissions(control: false), for: "dev-1")
        pm.rename(deviceId: "dev-1", to: "Desk")

        struct OldStoredDevice: Codable {   // StoredDevice as it was before D6
            let name: String
            let pairingKey: Data
            let pairedAt: Date
        }
        let decoded = try JSONDecoder().decode([String: OldStoredDevice].self, from: Data(contentsOf: storeURL))
        XCTAssertEqual(decoded["dev-1"]?.pairingKey, key)
        XCTAssertEqual(decoded["dev-1"]?.name, "Office PC", "the PC's own name stays where the old app reads it")
    }

    func testPermissionsNamesAndLastConnectionSurviveARestart() {
        let pm = PairingManager(directory: dir)
        pm.savePairing(deviceId: "dev-1", deviceName: "Office PC", pairingKey: key)
        let viewOnly = DevicePermissions(control: false, clipboard: false, connectsOnItsOwn: false,
                                         askBeforeTakingDisplay: true)
        pm.setPermissions(viewOnly, for: "dev-1")
        pm.rename(deviceId: "dev-1", to: "Living room")
        pm.markConnected(deviceId: "dev-1")

        let reloaded = PairingManager(directory: dir)
        XCTAssertEqual(reloaded.permissions(for: "dev-1"), viewOnly)
        XCTAssertEqual(reloaded.shownName(for: "dev-1"), "Living room")
        drainMain()
        let device = reloaded.pairedDevices.first
        XCTAssertEqual(device?.name, "Living room")
        XCTAssertEqual(device?.pcName, "Office PC")
        XCTAssertNotNil(device?.lastConnected)
        XCTAssertEqual(device?.permissions, viewOnly)
    }

    func testRenamingBackToTheOwnName() {
        let pm = PairingManager(directory: dir)
        pm.savePairing(deviceId: "dev-1", deviceName: "Office PC", pairingKey: key)
        pm.rename(deviceId: "dev-1", to: "Desk")
        XCTAssertEqual(pm.shownName(for: "dev-1"), "Desk")
        pm.rename(deviceId: "dev-1", to: "")
        XCTAssertEqual(pm.shownName(for: "dev-1"), "Office PC")
        pm.rename(deviceId: "dev-1", to: "Desk")
        pm.updateName(deviceId: "dev-1", name: "Office PC 2")      // the PC renamed itself
        XCTAssertEqual(pm.shownName(for: "dev-1"), "Desk", "the Mac's own name for it wins")
        pm.rename(deviceId: "dev-1", to: "Office PC 2")              // the same as its own: no separate name
        XCTAssertEqual(pm.shownName(for: "dev-1"), "Office PC 2")
        pm.updateName(deviceId: "dev-1", name: "Office PC 3")
        XCTAssertEqual(pm.shownName(for: "dev-1"), "Office PC 3")
    }

    func testPairingAgainKeepsNameAndPermissions() {
        let pm = PairingManager(directory: dir)
        pm.savePairing(deviceId: "dev-1", deviceName: "Office PC", pairingKey: key)
        pm.setPermissions(DevicePermissions(control: false), for: "dev-1")
        pm.rename(deviceId: "dev-1", to: "Desk")
        pm.savePairing(deviceId: "dev-1", deviceName: "Office PC", pairingKey: Data(repeating: 7, count: 32))
        XCTAssertEqual(pm.permissions(for: "dev-1")?.control, false)
        XCTAssertEqual(pm.shownName(for: "dev-1"), "Desk")
        XCTAssertEqual(pm.pairingKey(for: "dev-1"), Data(repeating: 7, count: 32))
    }

    func testForgettingRemovesEverything() {
        let pm = PairingManager(directory: dir)
        pm.savePairing(deviceId: "dev-1", deviceName: "Office PC", pairingKey: key)
        pm.unpair(deviceId: "dev-1")
        XCTAssertNil(pm.permissions(for: "dev-1"))
        XCTAssertNil(PairingManager(directory: dir).pairingKey(for: "dev-1"))
    }

    func testSummary() {
        XCTAssertEqual(DevicePermissions().summary, "mouse and keyboard, clipboard")
        XCTAssertEqual(DevicePermissions(control: false, clipboard: false).summary, "view only")
        XCTAssertEqual(DevicePermissions(control: false).summary, "view only, clipboard")
    }

    // ── On the wire (the same constants as tests/NetworkTests.cpp) ──────────

    func testMessagesSharedWithWindows() {
        XCTAssertEqual(MessageType.permissions.rawValue, 0x95)
        XCTAssertEqual(MessageType.access.rawValue, 0x96)
        XCTAssertEqual(MessageType.forgotten.rawValue, 0x97)
        XCTAssertEqual(HandshakeExtension.featureDeviceRights, 4)
        XCTAssertEqual(HandshakeExtension.featureGoodbye, 8)

        // View only, clipboard allowed: flags 2, then 4 reserved bytes
        let rights = PermissionsPayload(DevicePermissions(control: false, clipboard: true))
        XCTAssertEqual(rights.serialize(), Data([2, 0, 0, 0, 0, 0, 0, 0]))
        XCTAssertEqual(PermissionsPayload(DevicePermissions()).serialize(), Data([3, 0, 0, 0, 0, 0, 0, 0]))
        XCTAssertEqual(PermissionsPayload.deserialize(from: rights.serialize()), rights)
        XCTAssertNil(PermissionsPayload.deserialize(from: Data([1, 0, 0])))

        XCTAssertEqual(AccessPayload(state: .waiting).serialize(), Data([1, 0, 0, 0]))
        XCTAssertEqual(AccessPayload(state: .refused).serialize(), Data([2, 0, 0, 0]))
        XCTAssertNil(AccessPayload.deserialize(from: Data([9, 0, 0, 0])))

        XCTAssertEqual(DisplayStatePayload(state: .asking).serialize().first, 4)
        XCTAssertEqual(DisplayStatePayload(state: .kept, otherName: "A").serialize().prefix(5), Data([5, 0, 0, 0, 65]))
    }
}
