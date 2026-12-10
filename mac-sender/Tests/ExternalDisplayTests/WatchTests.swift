// =============================================================================
// WatchTests.swift — Watching another screen (SCREENS.md S4): who may watch
// what, the slowest watcher within limits, merged keyframes, the messages
// =============================================================================

import XCTest
@testable import ExternalDisplay

final class WatchTests: XCTestCase {

    // ── Who may watch what ──────────────────────────────────────────────────

    private let shown = [
        WatchPolicy.Shown(device: "A", watchAware: true, showsMacScreen: false),
        WatchPolicy.Shown(device: "B", watchAware: true, showsMacScreen: false),
        WatchPolicy.Shown(device: "OLD", watchAware: false, showsMacScreen: false),   // its user cannot be told
        WatchPolicy.Shown(device: "MIRROR", watchAware: true, showsMacScreen: true),  // shows this Mac's screen
    ]

    func testTheListHoldsTheOtherPCsWhoseUsersAreTold() {
        XCTAssertEqual(WatchPolicy.watchable(by: "B", shown: shown), ["A"])
        XCTAssertEqual(WatchPolicy.watchable(by: "C", shown: shown), ["A", "B"])
        XCTAssertEqual(WatchPolicy.watchable(by: "A", shown: []), [])
    }

    private func ask(_ wanted: String?, mayWatch: Bool = true, multiScreen: Bool = true,
                     showsScreen: Bool = true) -> WatchPolicy.Answer {
        WatchPolicy.request(wanted: wanted, viewer: "B", mayWatch: mayWatch, multiScreen: multiScreen,
                            showsScreen: showsScreen, watchable: WatchPolicy.watchable(by: "B", shown: shown))
    }

    func testAWatchRequestIsAnsweredByTheMacsSetting() {
        XCTAssertEqual(ask("A"), .watch("A"))
        XCTAssertEqual(ask(WatchPolicy.macScreenKey), .watch(WatchPolicy.macScreenKey))
        XCTAssertEqual(ask(nil), .own)                                   // back to its own: always
        XCTAssertEqual(ask(nil, mayWatch: false), .own)
        XCTAssertEqual(ask("B"), .own)                                   // its own screen by number
        XCTAssertEqual(ask("A", mayWatch: false), .refused)              // the security record says so
        XCTAssertEqual(ask(WatchPolicy.macScreenKey, mayWatch: false), .refused)
        XCTAssertEqual(ask(""), .unavailable)                            // a number never given out
        XCTAssertEqual(ask("OLD"), .unavailable)                         // its user could not be told
        XCTAssertEqual(ask("MIRROR"), .unavailable)
        XCTAssertEqual(ask("A", multiScreen: false), .unavailable)       // one PC at a time
        XCTAssertEqual(ask("A", showsScreen: false), .unavailable)       // waiting for a screen of its own
        XCTAssertEqual(ask("", mayWatch: false), .refused)               // without the right, whatever it asks for
    }

    // ── The slowest watcher, within limits (rule 2) ─────────────────────────

    func testTheBitrateFollowsTheSlowestButNeverBelowHalfTheOwners() {
        XCTAssertEqual(WatchPolicy.bitrate(owner: 20_000_000, watchers: []), 20_000_000)
        XCTAssertEqual(WatchPolicy.bitrate(owner: 20_000_000, watchers: [25_000_000, 15_000_000]), 15_000_000)
        XCTAssertEqual(WatchPolicy.bitrate(owner: 20_000_000, watchers: [4_000_000]), 10_000_000, "half the owner's")
        XCTAssertEqual(WatchPolicy.bitrate(owner: 8_000_000, watchers: [30_000_000]), 8_000_000, "never above the owner's")
        // The owner shows another screen (or this Mac's screen): the fastest watcher is the measure
        XCTAssertEqual(WatchPolicy.bitrate(owner: nil, watchers: [20_000_000, 6_000_000]), 10_000_000)
        XCTAssertEqual(WatchPolicy.bitrate(owner: nil, watchers: [8_000_000]), 8_000_000)
        XCTAssertNil(WatchPolicy.bitrate(owner: nil, watchers: []))
        XCTAssertTrue(WatchPolicy.belowFloor(9_999_999, owner: 20_000_000, watchers: [9_999_999]))
        XCTAssertFalse(WatchPolicy.belowFloor(10_000_000, owner: 20_000_000, watchers: [10_000_000]))
        XCTAssertFalse(WatchPolicy.belowFloor(8_000_000, owner: nil, watchers: [8_000_000]), "alone it is the measure")
    }

    private func report(lossPercent: Double = 0, state: RateFeedbackPayload.State = .normal) -> RateFeedbackPayload {
        var f = RateFeedbackPayload()
        f.lossPercent100 = UInt16(lossPercent * 100)
        f.state = state
        f.samples = 6
        f.receivedKbps = 10_000
        return f
    }

    func testAWatcherAtTwentyPercentLossLowersTheBitrateWithinLimitsThenIsTooSlow() {
        let rates = ViewerRates(preset: .balanced)
        var applied: [Int] = []
        var tooSlow: [String] = []
        rates.onBitrate = { applied.append($0) }
        rates.onTooSlow = { tooSlow.append($0) }
        rates.setOwnerTarget(20_000_000)
        XCTAssertEqual(rates.bitrate, 20_000_000)
        rates.setViewers(ownerShows: true, watchers: ["B", "D"])
        XCTAssertEqual(rates.target(of: "B"), 20_000_000, "a watcher starts at the screen's bitrate")
        XCTAssertEqual(rates.bitrate, 20_000_000)
        // D loses a fifth of its packets, B is fine: 20 s of reports, one a second
        for second in 0..<20 {
            let now = 100 + Double(second)
            rates.feedback(from: "B", report(), encoderBps: rates.bitrate, now: now)
            rates.feedback(from: "D", report(lossPercent: 20), encoderBps: rates.bitrate, now: now)
            XCTAssertGreaterThanOrEqual(rates.bitrate, 10_000_000, "never below half the owner's (\(second) s)")
        }
        XCTAssertEqual(tooSlow, ["D"], "D is reported once; B never")
        XCTAssertEqual(rates.bitrate, 10_000_000, "meanwhile the bitrate is at the floor, not at D's")
        XCTAssertLessThan(rates.target(of: "D") ?? .max, 10_000_000)
        // D shows its own screen again: the owner's bitrate is back at once
        rates.setViewers(ownerShows: true, watchers: ["B"])
        XCTAssertEqual(rates.bitrate, 20_000_000)
        XCTAssertEqual(applied.last, 20_000_000)
        XCTAssertNil(rates.target(of: "D"))
    }

    func testABriefTroubleIsNotTooSlow() {
        let rates = ViewerRates(preset: .balanced)
        var tooSlow: [String] = []
        rates.onTooSlow = { tooSlow.append($0) }
        rates.setOwnerTarget(20_000_000)
        rates.setViewers(ownerShows: true, watchers: ["D"])
        for second in 0..<10 {   // loss for 10 s: below the floor for about 3 s
            rates.feedback(from: "D", report(lossPercent: 20), encoderBps: rates.bitrate, now: 100 + Double(second))
        }
        XCTAssertTrue(tooSlow.isEmpty)
        // Without the owner (it shows another screen), the fastest watcher is the measure
        rates.setViewers(ownerShows: false, watchers: ["D"])
        XCTAssertEqual(rates.bitrate, rates.target(of: "D"), "alone it sets the bitrate")
    }

    // ── Keyframes ───────────────────────────────────────────────────────────

    func testKeyframesAreMergedNeverDropped() {
        let pacer = KeyframePacer()
        pacer.interval = WatchPolicy.keyframeInterval(viewers: 3)
        XCTAssertEqual(pacer.interval, 0.3)
        XCTAssertEqual(pacer.request(now: 10), 0, "the first at once")
        XCTAssertEqual(pacer.request(now: 10.1) ?? -1, 0.2, accuracy: 1e-9, "the next at the end of the 300 ms")
        XCTAssertNil(pacer.request(now: 10.15), "a third watcher's: that same keyframe")
        pacer.made(now: 10.3)
        XCTAssertEqual(pacer.request(now: 10.35) ?? -1, 0.25, accuracy: 1e-9)
        pacer.made(now: 10.6)
        pacer.interval = WatchPolicy.keyframeInterval(viewers: 1)
        XCTAssertEqual(pacer.interval, 0.1, "one PC: every 100 ms, as before")
        XCTAssertEqual(pacer.request(now: 10.75), 0)
    }

    // ── On the wire ─────────────────────────────────────────────────────────

    func testWatchMessages() throws {
        XCTAssertEqual(MessageType.screenList.rawValue, 0x9A)
        XCTAssertEqual(MessageType.watchRequest.rawValue, 0x9B)
        XCTAssertEqual(MessageType.watchState.rawValue, 0x9C)
        XCTAssertEqual(MessageType.screenWatchers.rawValue, 0x9D)
        XCTAssertEqual(HandshakeExtension.featureWatch, 128)   // HELLO feature bit 7 (IdentityTests.cpp: the same)
        for type in [MessageType.screenList, .watchRequest, .watchState, .screenWatchers] {
            XCTAssertFalse(MessageRules.allowedBeforeProof(type.rawValue), "\(type): only after the proof")
            XCTAssertFalse(MessageRules.plaintextAllowed(type), "\(type): never in plaintext")
        }

        // SCREEN_LIST: the bytes the PC reads (NetworkTests.cpp checks the same)
        var list = ScreenListPayload(mayWatch: true)
        list.screens = [
            .init(id: 2, kind: .pc, state: ScreenListPayload.Screen.controls, watchers: 3, width: 1280, height: 720, name: "PC A"),
            .init(id: 1, kind: .mac, state: ScreenListPayload.Screen.watching, watchers: 1, width: 1440, height: 900, name: "Studio"),
        ]
        let bytes = list.serialize()
        XCTAssertEqual(bytes.count, 4 + 2 * 76)
        XCTAssertEqual(Array(bytes.prefix(16)), [2, 1, 0, 0, 2, 0, 0, 0, 1, 1, 3, 0, 0x00, 0x05, 0xD0, 0x02])
        XCTAssertEqual(Array(bytes[16..<21]), Array("PC A".utf8) + [0])
        XCTAssertEqual(ScreenListPayload.deserialize(from: bytes), list)
        XCTAssertEqual(ScreenListPayload(mayWatch: false, screens: list.screens).serialize(), Data([0, 0, 0, 0]),
                       "not allowed: no screens")
        var future = bytes
        future[4 + 76 + 4] = 9   // a newer kind: the list ends there
        XCTAssertEqual(ScreenListPayload.deserialize(from: future)?.screens.count, 1)
        XCTAssertEqual(ScreenListPayload.deserialize(from: bytes.prefix(4 + 76 + 10))?.screens.count, 1, "cut short")
        XCTAssertNil(ScreenListPayload.deserialize(from: Data([1, 1])))

        let request = WatchRequestPayload(screenId: 7).serialize()
        XCTAssertEqual(Array(request), [7, 0, 0, 0, 0, 0, 0, 0])
        XCTAssertEqual(WatchRequestPayload.deserialize(from: request)?.screenId, 7)

        let state = WatchStatePayload(state: .watching, kind: .mac, screenId: 1, name: "Studio")
        let stateBytes = state.serialize()
        XCTAssertEqual(stateBytes.count, WatchStatePayload.size)
        XCTAssertEqual(Array(stateBytes.prefix(9)), [2, 2, 0, 0, 1, 0, 0, 0, Array("S".utf8)[0]])
        XCTAssertEqual(WatchStatePayload.deserialize(from: stateBytes), state)
        let states: [WatchStatePayload.State] = [.own, .watching, .refused, .gone, .tooSlow, .unavailable]
        XCTAssertEqual(states.map(\.rawValue), [1, 2, 3, 4, 5, 6])
        var unknown = stateBytes
        unknown[unknown.startIndex] = 7
        XCTAssertNil(WatchStatePayload.deserialize(from: unknown), "a newer state: ignored")

        let watchers = ScreenWatchersPayload(names: ["PC B", "PC C", "PC D", "PC E", "PC F"])
        let watcherBytes = watchers.serialize()
        XCTAssertEqual(watcherBytes.count, 4 + 4 * 64, "five watch: the first four are named")
        XCTAssertEqual(watcherBytes.first, 5)
        let read = try XCTUnwrap(ScreenWatchersPayload.deserialize(from: watcherBytes))
        XCTAssertEqual(read.count, 5)
        XCTAssertEqual(read.names, ["PC B", "PC C", "PC D", "PC E"])
        XCTAssertEqual(ScreenWatchersPayload(names: []).serialize(), Data([0, 0, 0, 0]), "nobody watches")
    }

    func testTheSettingIsOffForOlderPairings() throws {
        let old = #"{"control":true,"clipboard":true,"connectsOnItsOwn":true,"askBeforeTakingDisplay":false}"#
        XCTAssertFalse(try JSONDecoder().decode(DevicePermissions.self, from: Data(old.utf8)).watchesOthers)
        var watches = DevicePermissions()
        watches.watchesOthers = true
        XCTAssertTrue(try JSONDecoder().decode(DevicePermissions.self, from: JSONEncoder().encode(watches)).watchesOthers)
        XCTAssertEqual(watches.summary, "mouse and keyboard, clipboard, may watch other screens")
    }
}
