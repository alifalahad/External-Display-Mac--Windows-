// =============================================================================
// TwoMonitorTests.swift — Two monitors on one PC (SCREENS.md S6): the screen
// keys, the place of a PC's second screen, the bytes, who replaces whom
// =============================================================================

import XCTest
import CoreGraphics
@testable import ExternalDisplay

final class TwoMonitorTests: XCTestCase {

    func testAPCsSecondScreenHasAKeyOfItsOwn() {
        XCTAssertEqual(ScreenKey.of(device: "abc", monitor: 0), "abc", "its first monitor: as before S6")
        XCTAssertEqual(ScreenKey.of(device: "abc", monitor: 1), "abc#2")
        XCTAssertEqual(ScreenKey.device(of: "abc#2"), "abc")
        XCTAssertEqual(ScreenKey.device(of: "abc"), "abc")
        XCTAssertEqual(ScreenKey.device(of: WatchPolicy.macScreenKey), WatchPolicy.macScreenKey)
        XCTAssertEqual(ScreenKey.monitor(of: "abc#2"), 1)
        XCTAssertEqual(ScreenKey.monitor(of: "abc"), 0)
        XCTAssertEqual(ScreenKey.label("Office PC", key: "abc#2"), "Office PC · 2")
        XCTAssertEqual(ScreenKey.label("Office PC", key: "abc"), "Office PC")
        // Its two screens share what it holds down (a drag from one to the other)
        XCTAssertEqual(ScreenKey.sibling(of: "abc"), "abc#2")
        XCTAssertEqual(ScreenKey.sibling(of: "abc#2"), "abc")
    }

    func testTheSecondConnectionOfAPCDoesNotReplaceItsFirst() {
        // Its second monitor: a screen more, counted against the limit
        XCTAssertEqual(ConnectionPolicy.afterProof(newcomerDevice: "A#2", newcomerCanWait: true, showing: ["A", "B"],
                                                   kept: [], maxScreens: 4, fits: true), .show)
        XCTAssertEqual(ConnectionPolicy.afterProof(newcomerDevice: "A#2", newcomerCanWait: true, showing: ["A", "B"],
                                                   kept: [], maxScreens: 2, fits: true), .standby, "the Mac is full")
        // The same monitor again (a network drop): it replaces itself only
        XCTAssertEqual(ConnectionPolicy.afterProof(newcomerDevice: "A#2", newcomerCanWait: true, showing: ["A", "A#2"],
                                                   kept: [], maxScreens: 4, fits: true), .replaceActive)
        XCTAssertEqual(ConnectionPolicy.afterProof(newcomerDevice: "A", newcomerCanWait: true, showing: ["A", "A#2"],
                                                   kept: [], maxScreens: 4, fits: true), .replaceActive)
        // Its second screen kept while it reconnects (D8)
        XCTAssertEqual(ConnectionPolicy.afterProof(newcomerDevice: "A#2", newcomerCanWait: true, showing: ["A"],
                                                   kept: ["A#2"], maxScreens: 2, fits: false), .show)
    }

    func testAPCsSecondScreenGoesBesideItsFirst() {
        let first = CGRect(x: 1440, y: 0, width: 1280, height: 720)
        let second = CGSize(width: 1920, height: 1080)
        XCTAssertEqual(ScreenPlan.secondOrigin(first: first, second: second, side: 1, offset: 0), CGPoint(x: 2720, y: 0))
        XCTAssertEqual(ScreenPlan.secondOrigin(first: first, second: second, side: 2, offset: -100), CGPoint(x: -480, y: -100))
        XCTAssertEqual(ScreenPlan.secondOrigin(first: first, second: second, side: 3, offset: 320), CGPoint(x: 1760, y: -1080))
        XCTAssertEqual(ScreenPlan.secondOrigin(first: first, second: second, side: 4, offset: 0), CGPoint(x: 1440, y: 720))
        // An offset past the edge: kept so that the two still touch
        XCTAssertEqual(ScreenPlan.secondOrigin(first: first, second: second, side: 1, offset: 5000), CGPoint(x: 2720, y: 719))
        XCTAssertEqual(ScreenPlan.secondOrigin(first: first, second: second, side: 1, offset: -5000), CGPoint(x: 2720, y: -1079))
        XCTAssertNil(ScreenPlan.secondOrigin(first: first, second: second, side: 0, offset: 0), "no side said")
        XCTAssertNil(ScreenPlan.secondOrigin(first: first, second: second, side: 7, offset: 0))
    }

    func testAPCsTwoScreensMoveTogetherWhenTheSpotIsTaken() throws {
        // This Mac's own screen at 0,0; PC A's first screen right of it
        let mac = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let first = CGRect(x: 1512, y: 0, width: 1280, height: 720)
        let second = CGSize(width: 1920, height: 1080)
        // Right of the first: free, the first stays
        let right = try XCTUnwrap(ScreenPlan.pairOrigins(first: first, second: second, side: 1, offset: 0, others: [mac]))
        XCTAssertEqual(right.first, first.origin)
        XCTAssertEqual(right.second, CGPoint(x: 2792, y: 0))
        // Left of the first is this Mac's screen: both move past it, the second left of the first
        let left = try XCTUnwrap(ScreenPlan.pairOrigins(first: first, second: second, side: 2, offset: -120, others: [mac]))
        XCTAssertEqual(left.second, CGPoint(x: 1512, y: -120))
        XCTAssertEqual(left.first, CGPoint(x: 1512 + 1920, y: 0))
        // Another PC's screen right of A too: past that one as well
        let other = CGRect(x: 2792, y: 0, width: 1280, height: 720)
        let past = try XCTUnwrap(ScreenPlan.pairOrigins(first: first, second: second, side: 2, offset: 0, others: [mac, other]))
        XCTAssertEqual(past.second, CGPoint(x: 4072, y: 0))
        XCTAssertEqual(past.first, CGPoint(x: 4072 + 1920, y: 0))
        // Above: the spot is free (touching this Mac's screen's corner is no overlap): the first stays
        let above = try XCTUnwrap(ScreenPlan.pairOrigins(first: first, second: second, side: 3, offset: 0, others: [mac]))
        XCTAssertEqual(above.first, first.origin)
        XCTAssertEqual(above.second, CGPoint(x: 1512, y: -1080))
        // Below, with a display there: both go below everything
        let under = CGRect(x: 1512, y: 720, width: 1920, height: 1080)
        let below = try XCTUnwrap(ScreenPlan.pairOrigins(first: first, second: second, side: 4, offset: 0, others: [mac, under]))
        XCTAssertEqual(below.first, CGPoint(x: 1512, y: 1800))
        XCTAssertEqual(below.second, CGPoint(x: 1512, y: 2520))
        XCTAssertNil(ScreenPlan.pairOrigins(first: first, second: second, side: 0, offset: 0, others: [mac]))
    }

    func testTheMessagesOfASecondMonitor() throws {
        // HELLO: the monitor record (IdentityTests.cpp: the same bytes, also KEY_EXCHANGE's;
        // PointerTests.cpp: RECEIVER_CAPS's)
        var hello = HandshakeExtension.Hello()
        hello.appVersion = "0.2.0"
        hello.features = 0x1FF
        hello.monitor = 1
        let helloBytes = HandshakeExtension.encode(hello)
        XCTAssertEqual(Array(helloBytes.suffix(3)), [0x06, 0x01, 0x01])
        XCTAssertEqual(hex(helloBytes), "0105302e322e30" + "0204ff010000" + "060101")
        XCTAssertEqual(HandshakeExtension.parseHello(helloBytes)?.monitor, 1)
        hello.monitor = 0
        XCTAssertFalse(HandshakeExtension.encode(hello).contains(0x06), "its first monitor: no record, as before")
        XCTAssertNil(HandshakeExtension.parseHello(Data([0x06, 0x02, 0x01, 0x00])), "a wrong length: the extension is invalid")
        // KEY_EXCHANGE: the Mac takes a second monitor
        let mac = HandshakeExtension.Mac(id: Data(repeating: 7, count: 16), name: "Studio", appVersion: "0.2.0",
                                         features: HandshakeExtension.macFeatureSecondMonitor)
        let macBytes = HandshakeExtension.encode(mac)
        XCTAssertEqual(Array(macBytes.suffix(6)), [0x07, 0x04, 0x01, 0x00, 0x00, 0x00])
        XCTAssertEqual(hex(macBytes), "0105302e322e30" + "0310" + String(repeating: "07", count: 16) + "040653747564696f"
                       + "070401000000")
        XCTAssertEqual(HandshakeExtension.parseMac(macBytes)?.features, 1)
        XCTAssertEqual(HandshakeExtension.parseMac(HandshakeExtension.encode(HandshakeExtension.Mac(name: "Studio")))?.features, 0)
        // RECEIVER_CAPS: where the second monitor is (bytes 20–27)
        var caps = ReceiverCapsPayload(flags: 6, refreshHz: 60, pixelsWide: 1920, pixelsHigh: 1080, scalePercent: 100)
        XCTAssertEqual(caps.serialize().count, 20, "its first monitor: as before S6")
        caps.side = ReceiverCapsPayload.sideLeft
        caps.offset = -120
        let capsBytes = caps.serialize()
        XCTAssertEqual(capsBytes.count, 28)
        XCTAssertEqual(hex(capsBytes), "06000000" + "3c000000" + "80070000" + "38040000" + "64000000" + "02000000" + "88ffffff")
        XCTAssertEqual(Array(capsBytes[20..<28]), [2, 0, 0, 0, 0x88, 0xFF, 0xFF, 0xFF])
        let read = try XCTUnwrap(ReceiverCapsPayload.deserialize(from: capsBytes))
        XCTAssertEqual(read.side, 2)
        XCTAssertEqual(read.offset, -120)
        var strange = capsBytes
        strange[20] = 9
        XCTAssertEqual(ReceiverCapsPayload.deserialize(from: strange)?.side, 0, "a side this Mac does not know: none")
    }

    /// Lower-case hex, as IdentityTests.cpp and PointerTests.cpp write the same bytes
    private func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

    func testNeitherOfAPCsOwnScreensIsListedForIt() {
        let shown = [
            WatchPolicy.Shown(device: "A", owner: "A", watchAware: true, showsMacScreen: false),
            WatchPolicy.Shown(device: "A#2", owner: "A", watchAware: true, showsMacScreen: false),
            WatchPolicy.Shown(device: "B", owner: "B", watchAware: true, showsMacScreen: false),
        ]
        XCTAssertEqual(WatchPolicy.watchable(by: "A", shown: shown), ["B"])
        XCTAssertEqual(WatchPolicy.watchable(by: "B", shown: shown), ["A", "A#2"])
    }
}
