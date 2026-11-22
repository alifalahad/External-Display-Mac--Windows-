// DEVICES.md D8: reliability with several devices — the display kept for a PC
// that lost its connection, names that two PCs share, the port another
// program holds, and the app started twice.

import XCTest
import Combine
import Darwin
@testable import ExternalDisplay

final class SeveralDevicesTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("several-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    // ── Kept for the PC that lost its connection ────────────────────────────

    func testTheDisplayIsKeptForThePcThatDropped() {
        typealias P = ConnectionPolicy
        // PC A showed it and dropped (its PC slept): A gets it back...
        XCTAssertEqual(P.afterProof(newcomerDevice: "a", newcomerCanWait: true, activeDevice: nil, keptFor: "a"), .show)
        // ...B, back first, waits ("kept for A"), whether or not it was there before
        XCTAssertEqual(P.afterProof(newcomerDevice: "b", newcomerCanWait: true, activeDevice: nil, keptFor: "a"), .standby)
        // A PC before D4 cannot wait: turned away as busy meanwhile
        XCTAssertEqual(P.afterProof(newcomerDevice: "c", newcomerCanWait: false, activeDevice: nil, keptFor: "a"), .busy)
        // Nothing kept: as in D4
        XCTAssertEqual(P.afterProof(newcomerDevice: "b", newcomerCanWait: true, activeDevice: nil, keptFor: nil), .show)
        // Someone shows it: the kept PC is another PC like any other
        XCTAssertEqual(P.afterProof(newcomerDevice: "a", newcomerCanWait: true, activeDevice: "b", keptFor: "a"), .standby)
        XCTAssertEqual(P.afterProof(newcomerDevice: "b", newcomerCanWait: true, activeDevice: "b", keptFor: "a"), .replaceActive)
        // Long enough for a PC or the Mac that wakes up (CACurrentMediaTime stops while the Mac sleeps)
        XCTAssertEqual(P.keepForSeconds, 30)
    }

    // ── Two PCs with one name ───────────────────────────────────────────────

    func testTwoPcsWithOneNameGetATagEverywhere() {
        let pairing = PairingManager(directory: dir)
        pairing.savePairing(deviceId: "3f2a9c00aa", deviceName: "Office PC", pairingKey: Data(repeating: 1, count: 32))
        XCTAssertEqual(pairing.label(for: "3f2a9c00aa", name: "Office PC"), "Office PC", "alone: no tag")
        pairing.savePairing(deviceId: "9c1b7700bb", deviceName: "office pc", pairingKey: Data(repeating: 2, count: 32))
        XCTAssertEqual(pairing.label(for: "3f2a9c00aa", name: "Office PC"), "Office PC · 3f2a")
        XCTAssertEqual(pairing.label(for: "9c1b7700bb", name: "office pc"), "office pc · 9c1b")
        // A new PC asking to pair with a name a paired PC has: tagged too
        XCTAssertEqual(pairing.label(for: "77aa0000cc", name: "Office PC"), "Office PC · 77aa")
        XCTAssertEqual(pairing.label(for: "77aa0000cc", name: "Studio"), "Studio")
        // Renamed on the Mac (D6): the chosen name counts, and no longer clashes
        pairing.rename(deviceId: "9c1b7700bb", to: "Living room")
        XCTAssertEqual(pairing.label(for: "3f2a9c00aa", name: "Office PC"), "Office PC")
        XCTAssertEqual(pairing.label(for: "9c1b7700bb", name: "office pc"), "Living room")
        // A long name still fits DISPLAY_STATE's 63 bytes with its tag
        let long = String(repeating: "é", count: 40)   // 80 bytes
        let tagged = PairingManager.tagged(long, deviceId: "abcdef", clash: true)
        XCTAssertLessThanOrEqual(tagged.utf8.count, HandshakeExtension.maxNameBytes)
        XCTAssertTrue(tagged.hasSuffix(" · abcd"))
        XCTAssertEqual(PairingManager.tagged("PC", deviceId: "zz", clash: true), "PC", "no hex in the ID: no tag")
        // The same rule as the Paired PCs list
        let list = PairingManager.labelled([
            .init(id: "3f2a1", name: "Office PC", pairedAt: Date()), .init(id: "9c1b2", name: "Office PC", pairedAt: Date())])
        XCTAssertEqual(Set(list.map(\.label)), ["Office PC · 3f2a", "Office PC · 9c1b"])
    }

    func testAPairingRequestSaysWhenTheNameIsTaken() {
        let pairing = PairingManager(directory: dir)
        pairing.savePairing(deviceId: "3f2a9c00aa", deviceName: "Office PC", pairingKey: Data(repeating: 1, count: 32))
        pairing.beginRequest(deviceId: "77aa0000cc", deviceName: "Office PC", address: "10.0.0.9", verificationCode: "123456")
        pairing.beginRequest(deviceId: "88bb0000dd", deviceName: "Studio", address: "10.0.0.8", verificationCode: "654321")
        let published = expectation(description: "requests published")
        var seen: [PairingRequest] = []
        let watch = pairing.$request.compactMap { $0 }.sink { request in
            seen.append(request)
            if seen.count == 2 { published.fulfill() }
        }
        wait(for: [published], timeout: 2)
        watch.cancel()
        XCTAssertEqual(seen.map(\.nameTaken), [true, false])
    }

    // ── The port another program holds ──────────────────────────────────────

    func testThePortChoice() {
        XCTAssertEqual(ListeningPort.choose(preferred: 9876) { _ in true }, 9876)
        XCTAssertEqual(ListeningPort.choose(preferred: 9876) { $0 != 9876 }, 9877)
        XCTAssertEqual(ListeningPort.choose(preferred: 9886) { $0 > 9890 }, 9891, "a second copy keeps to its own ten")
        XCTAssertNil(ListeningPort.choose(preferred: 9876) { _ in false })
        XCTAssertNil(ListeningPort.choose(preferred: 65530) { $0 > 65535 }, "never past the last port")
        XCTAssertNil(ListeningPort.note(usual: 9876, got: 9876, holder: nil))
        let moved = ListeningPort.note(usual: 9876, got: 9877, holder: "node (pid 812)") ?? ""
        XCTAssertTrue(moved.contains("Port 9876 is used by node (pid 812)") && moved.contains("port 9877 instead")
                      && moved.contains(":9877"), moved)
        let none = ListeningPort.note(usual: 9876, got: nil, holder: nil) ?? ""
        XCTAssertTrue(none.contains("another program") && none.contains("Quit that program"), none)
    }

    func testAPortHeldByAnotherProgramIsSeenAndNamed() throws {
        // Every address taken (as another program usually listens): the bind notices
        let port: UInt16 = 19961   // test ports (the app uses 9876)
        XCTAssertTrue(ListeningPort.isFree(port))
        let fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = INADDR_ANY
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        try XCTSkipIf(bound != 0, "port \(port) is in use on this Mac")
        XCTAssertEqual(listen(fd, 1), 0)
        XCTAssertFalse(ListeningPort.isFree(port))
        XCTAssertEqual(ListeningPort.choose(preferred: port, isFree: ListeningPort.isFree), port + 1)

        // Another program on one address only (127.0.0.1): seen, and named
        let other: UInt16 = 19963
        let nc = Process()
        nc.executableURL = URL(fileURLWithPath: "/usr/bin/nc")
        nc.arguments = ["-l", "127.0.0.1", String(other)]
        nc.standardOutput = FileHandle.nullDevice
        nc.standardError = FileHandle.nullDevice
        try XCTSkipIf((try? nc.run()) == nil, "no nc on this Mac")
        defer { nc.terminate() }
        var holder: String?
        for _ in 0..<40 where holder == nil {
            holder = ListeningPort.holder(of: other)
            if holder == nil { usleep(50_000) }
        }
        XCTAssertTrue(holder?.contains("nc (pid \(nc.processIdentifier))") == true, holder ?? "nobody")
        XCTAssertFalse(ListeningPort.isFree(other))
        XCTAssertNil(ListeningPort.holder(of: other, besides: nc.processIdentifier), "its own listener does not count")
    }

    // ── Started twice ───────────────────────────────────────────────────────

    func testASecondStartOfTheSameCopyIsTurnedAway() throws {
        var first: SingleInstance.Lock?
        if case .acquired(let lock) = SingleInstance.acquire(in: dir) { first = lock }
        XCTAssertNotNil(first, "the first start runs")
        // A second start (the lock works per open file, so also within one process)
        guard case .heldBy(let pid) = SingleInstance.acquire(in: dir) else { return XCTFail("a second start is told") }
        XCTAssertEqual(pid, getpid(), "it knows whom to bring to the front")
        // The test copy (instance 2) has its own folder: it runs
        let copy2 = dir.appendingPathComponent("instance-2")
        guard case .acquired(let second) = SingleInstance.acquire(in: copy2) else { return XCTFail("the copy runs") }
        _ = second
        // The first quits: the next start runs
        first = nil
        guard case .acquired = SingleInstance.acquire(in: dir) else { return XCTFail("after the first quit, a start runs") }
        XCTAssertEqual(AppInstance.dataDirectory(for: 2).lastPathComponent, "instance-2")
        XCTAssertNotEqual(SingleInstance.showWindowNotification(instance: 1), SingleInstance.showWindowNotification(instance: 2))
    }
}
