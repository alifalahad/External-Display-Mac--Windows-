// =============================================================================
// MacSenderHarness.swift — The real Mac sender with synthetic frames
// =============================================================================
// Integration test (run-loopback.sh): real StreamSender, PairingManager,
// SecureChannel and VideoToolbox encoder; frames are drawn in memory instead
// of captured (no Screen Recording permission needed). New pairings are
// approved automatically once Windows confirmed the code (rejected instead
// when EXDP_REJECT=1); the code is written to a file so the receiver test can
// "type" it. When the receiver asks to draw the pointer (RECEIVER_CAPS), the
// real PointerMonitor runs for a second, then a scripted pointer path follows
// that the receiver test checks exactly. The Mac's identity (DEVICES.md D2):
// an ID kept in the pairing folder and the name "Loopback Mac" (EXDP_MAC_NAME);
// nothing is announced on the network. D3: EXDP_INSTANCE=2 listens 10 ports
// higher ("another Mac"); EXDP_FORGET_PCS=1 forgets every PC first, as the
// Mac user can. D4: several PCs at once; EXDP_MOVE_BACK=1 clicks "Move back"
// on the first "the display moved" notice. D5, pairing only when asked for:
// EXDP_PAIRING=open opens it at the start, =closed keeps it closed, unset does
// what the app does (open until a PC is paired when none is). The window lasts
// EXDP_PAIRING_SECONDS (default 120). EXDP_OPEN_PAIRING_FILE: the test creates
// that file to "click Pair a new PC…" (the harness opens pairing and removes
// it). EXDP_PAIRING_OPEN_AFTER=<s> clicks it after that many seconds.
// EXDP_NOT_MY_PC=<name> clicks "Not my PC" 1.5 s after that PC's request
// appears (its code is written first). D6, what each PC may do: the paired
// list is printed at the start; EXDP_ASK_GRACE=<s> shortens the time in which
// a reconnect is not asked again; the test acts as the Mac's user through
// EXDP_MAC_COMMAND_FILE (one line, removed once done):
//   rights <name>|control=0|clipboard=1|own=1|askDisplay=0   the Paired PCs toggles
//   rename <name>|<new name>      forget <name>
//   allow | notnow                the question "may it connect?"
//   movedisplay | keepdisplay     the question "may it take the display?"
//   report                        writes EXDP_MAC_REPORT_FILE: input and
//                                 clipboard delivered/dropped, the paired list
// D8, several devices: EXDP_PORT_FILE gets the port the Mac really listens on
// (another one when a program holds the usual one); EXDP_KEEP_SECONDS shortens
// the time the display is kept for a PC that lost its connection; commands:
//   sleep <seconds>               the Mac sleeps: every connection fails, nothing listens
// and the report adds: labels (the Paired PCs list), otherMacLookups, requests
// (pairing requests shown), unknownAttempts, kept (who the display is kept for)
// D9, attacks: EXDP_FAILURE_PAUSE shortens the time an address that failed five
// times waits; the report adds logBytes (sender.log so far) and security (the
// security record, its lines joined by " ¦ ")
//
//   harness <seconds> <code-file> <pairing-dir>
// =============================================================================

import Foundation
import AppKit
import CoreVideo
import CoreMedia
import Combine

_ = NSApplication.shared   // NSCursor needs AppKit set up
var pairingFileWatcher: DispatchSourceTimer?   // D5: kept alive for the whole run
setvbuf(stdout, nil, _IOLBF, 0)   // lines reach the log at once (also if the run is killed)

let args = CommandLine.arguments
let duration = Double(args.count > 1 ? args[1] : "20") ?? 20
let codeFile = args.count > 2 ? args[2] : "code.txt"
let pairingDir = URL(fileURLWithPath: args.count > 3 ? args[3] : "pairings")
let width = 1280, height = 720

let rejectPairings = ProcessInfo.processInfo.environment["EXDP_REJECT"] == "1"
let sender = StreamSender()
sender.advertise = false
let governor = BitrateGovernor(preset: .balanced)
if ProcessInfo.processInfo.environment["EXDP_FORGET_PCS"] == "1" {
    try? FileManager.default.removeItem(at: pairingDir.appendingPathComponent("pairings-v2.json"))
    print("[Harness] forgot every PC")
}
let pairing = PairingManager(directory: pairingDir)
sender.pairingManager = pairing
let identity = MacIdentity(directory: pairingDir,
                           computerName: ProcessInfo.processInfo.environment["EXDP_MAC_NAME"] ?? "Loopback Mac")
sender.setIdentity(id: identity.id, name: identity.name)
print("[Harness] this Mac: '\(identity.name)', ID \(identity.idHex.prefix(8))…")
pairing.onDecision = { id, approved in sender.resolvePairing(deviceId: id, approved: approved) }

// D5: when unknown PCs may pair
let environment = ProcessInfo.processInfo.environment
let pairingSeconds = Double(environment["EXDP_PAIRING_SECONDS"] ?? "") ?? PairingWindow.duration
switch environment["EXDP_PAIRING"] {
case "open": sender.openPairing(for: pairingSeconds)
case "closed": break
default: if pairing.pairedCount == 0 { sender.openPairingUntilPaired() }   // as the app does
}
if let file = environment["EXDP_OPEN_PAIRING_FILE"] {
    let watcher = DispatchSource.makeTimerSource(queue: .main)
    watcher.schedule(deadline: .now(), repeating: .milliseconds(200))
    watcher.setEventHandler {
        guard FileManager.default.fileExists(atPath: file) else { return }
        print("[Harness] Pair a new PC… (for \(Int(pairingSeconds)) s)")
        sender.openPairing(for: pairingSeconds)
        // Removed once pairing is open, so the test knows it may go on
        sender.probeNetworkQueue { DispatchQueue.main.async { try? FileManager.default.removeItem(atPath: file) } }
    }
    watcher.resume()
    pairingFileWatcher = watcher
}
if let after = Double(environment["EXDP_PAIRING_OPEN_AFTER"] ?? "") {
    DispatchQueue.main.asyncAfter(deadline: .now() + after) {
        print("[Harness] Pair a new PC… (for \(Int(pairingSeconds)) s)")
        sender.openPairing(for: pairingSeconds)
    }
}
let notMyPc = environment["EXDP_NOT_MY_PC"]

// D6: what each PC may do, as the Paired PCs window would change it
if let grace = Double(environment["EXDP_ASK_GRACE"] ?? "") { sender.askGraceSeconds = grace }
if let keep = Double(environment["EXDP_KEEP_SECONDS"] ?? "") { sender.keepForSeconds = keep }   // D8
if let pause = Double(environment["EXDP_FAILURE_PAUSE"] ?? "") { sender.setFailurePause(pause) }   // D9
var requestsSeen = 0, unknownAttempts = 0                       // main queue (D8)
func pairedListText() -> String {
    pairing.pairedDevices.map { device in
        let p = device.permissions
        return "\(device.name)|pc=\(device.pcName)|control=\(p.control ? 1 : 0)|clipboard=\(p.clipboard ? 1 : 0)"
            + "|own=\(p.connectsOnItsOwn ? 1 : 0)|askDisplay=\(p.askBeforeTakingDisplay ? 1 : 0)"
            + "|lastConnected=\(device.lastConnected == nil ? "no" : "yes")"
    }.sorted().joined(separator: ";")
}
DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {   // the list is published on the main queue
    print("[Harness] paired: \(pairedListText())")
}
var inputDelivered = 0, clipboardDelivered = 0                  // main queue
sender.onInputEvent = { _ in DispatchQueue.main.async { inputDelivered += 1 } }
sender.onClipboardData = { _ in DispatchQueue.main.async { clipboardDelivered += 1 } }
func deviceId(named name: String) -> String? {
    pairing.pairedDevices.first(where: { $0.name == name || $0.pcName == name })?.id
}
func runCommand(_ line: String) {
    let parts = line.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ", maxSplits: 1).map(String.init)
    guard let verb = parts.first else { return }
    let fields = parts.count > 1 ? parts[1].split(separator: "|").map(String.init) : []
    print("[Harness] command: \(line.trimmingCharacters(in: .whitespacesAndNewlines))")
    switch verb {
    case "rights":
        guard let name = fields.first, let id = deviceId(named: name) else { return print("[Harness]   no such PC") }
        var p = pairing.permissions(for: id) ?? DevicePermissions()
        for field in fields.dropFirst() {
            let kv = field.split(separator: "=").map(String.init)
            guard kv.count == 2 else { continue }
            let on = kv[1] == "1"
            switch kv[0] {
            case "control": p.control = on
            case "clipboard": p.clipboard = on
            case "own": p.connectsOnItsOwn = on
            case "askDisplay": p.askBeforeTakingDisplay = on
            default: break
            }
        }
        pairing.setPermissions(p, for: id)
        sender.permissionsChanged(deviceId: id)
    case "rename":
        guard fields.count == 2, let id = deviceId(named: fields[0]) else { return print("[Harness]   no such PC") }
        pairing.rename(deviceId: id, to: fields[1])
    case "forget":
        guard let name = fields.first, let id = deviceId(named: name) else { return print("[Harness]   no such PC") }
        pairing.unpair(deviceId: id)
        sender.forget(deviceId: id)
    case "allow", "notnow":
        guard let question = sender.question, question.kind == .connect else { return print("[Harness]   no question") }
        sender.answerConnection(peerId: question.peerId, allow: verb == "allow")
    case "movedisplay", "keepdisplay":
        guard let question = sender.question, question.kind != .connect else { return print("[Harness]   no question") }
        sender.answerDisplay(peerId: question.peerId, allow: verb == "movedisplay")
    case "sleep":   // D8
        let seconds = Double(fields.first ?? "") ?? Double(parts.count > 1 ? parts[1] : "") ?? 3
        sender.simulateSleep(seconds: seconds)
    case "report":
        let ns = sender.statsSnapshot()
        let report = "inputDelivered=\(inputDelivered)\ninputDropped=\(ns.inputDropped)\n"
            + "clipboardDelivered=\(clipboardDelivered)\nclipboardDropped=\(ns.clipboardDropped)\n"
            + "question=\(sender.question.map { "\($0.name)" } ?? "")\npaired=\(pairedListText())\n"
            + "notice=\(sender.deviceNotice?.text ?? "")\n"
            + "labels=\(pairing.pairedDevices.map(\.label).sorted().joined(separator: ";"))\n"   // D8
            + "otherMacLookups=\(ns.otherMacLookups)\nrequests=\(requestsSeen)\nunknownAttempts=\(unknownAttempts)\n"
            + "kept=\(sender.displayKeptFor ?? "")\n"
            + "logBytes=\(logBytes())\nsecurity=\(securityLines())\n"   // D9
        if let file = environment["EXDP_MAC_REPORT_FILE"] {
            try? report.write(toFile: file, atomically: true, encoding: .utf8)
        }
    default:
        print("[Harness]   unknown command")
    }
}
// D9: how much the log holds, and the security record
func logBytes() -> UInt64 {
    (try? FileManager.default.attributesOfItem(atPath: Log.filePath))?[.size] as? UInt64 ?? 0
}
func securityLines() -> String {
    SecurityLog.flush()
    let text = (try? String(contentsOfFile: SecurityLog.filePath, encoding: .utf8)) ?? ""
    return text.split(separator: "\n").suffix(80).joined(separator: " ¦ ")
}
var commandWatcher: DispatchSourceTimer?
if let file = environment["EXDP_MAC_COMMAND_FILE"] {
    let watcher = DispatchSource.makeTimerSource(queue: .main)
    watcher.schedule(deadline: .now(), repeating: .milliseconds(100))
    watcher.setEventHandler {
        guard let line = try? String(contentsOfFile: file, encoding: .utf8), !line.isEmpty else { return }
        try? FileManager.default.removeItem(atPath: file)   // taken: no second run
        runCommand(line)
        // Done once the network queue has applied it, and the list is published
        sender.probeNetworkQueue {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                let done = file + ".done"
                try? "ok".write(toFile: done, atomically: true, encoding: .utf8)
            }
        }
    }
    watcher.resume()
    commandWatcher = watcher
}

var cancellables = Set<AnyCancellable>()
pairing.$request.receive(on: DispatchQueue.main).sink { request in
    guard let request else { return }
    if request.windowsConfirmed {
        print("[Harness] Windows confirmed the code — " + (rejectPairings ? "rejecting" : "approving"))
        if rejectPairings { pairing.reject() } else { pairing.approve() }
    } else {
        try? request.verificationCode.write(toFile: codeFile, atomically: true, encoding: .utf8)
        requestsSeen += 1
        print("[Harness] Pairing request from \(request.deviceName); code written"
              + (request.nameTaken ? " (a paired PC has this name)" : ""))
        if request.deviceName == notMyPc {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                guard pairing.request?.deviceId == request.deviceId else { return }
                print("[Harness] Not my PC: \(request.deviceName)")
                pairing.reject()
            }
        }
    }
}.store(in: &cancellables)
sender.$state.receive(on: DispatchQueue.main).sink { st in
    print("[Harness] state: \(st.displayText)")
    if case .listening(let port) = st, let file = environment["EXDP_PORT_FILE"] {   // D8
        try? "\(port)".write(toFile: file, atomically: true, encoding: .utf8)
    }
    if case .connected = st { governor.reset(); sender.startStreaming() }
}.store(in: &cancellables)
// D8: the line the Mac window shows when a program holds the usual port
sender.$portNote.compactMap { $0 }.removeDuplicates().receive(on: DispatchQueue.main).sink { note in
    print("[Harness] port: \(note)")
}.store(in: &cancellables)
sender.$displayKeptFor.dropFirst().removeDuplicates().receive(on: DispatchQueue.main).sink { kept in
    print("[Harness] " + (kept.map { "the display is kept for '\($0)'" } ?? "nothing kept"))
}.store(in: &cancellables)
// D6: the questions the Mac's window would show
sender.$question.receive(on: DispatchQueue.main).sink { question in
    guard let question else { return }
    switch question.kind {
    case .connect: print("[Harness] question: '\(question.name)' wants to connect")
    case .takeDisplay(let from): print("[Harness] question: '\(question.name)' wants the display (now on '\(from)')")
    }
}.store(in: &cancellables)
sender.$deviceNotice.receive(on: DispatchQueue.main).sink { notice in
    guard let notice else { return }
    print("[Harness] notice: \(notice.text)")
}.store(in: &cancellables)
// D5: what the Mac's window would show about pairing
sender.$pairingStatus.dropFirst().removeDuplicates().receive(on: DispatchQueue.main).sink { status in
    print("[Harness] pairing " + (status.open ? (status.until == nil ? "open until a PC is paired" : "open")
                                              : "closed (\(status.closed))"))
}.store(in: &cancellables)
sender.$unknownAttempt.receive(on: DispatchQueue.main).sink { attempt in
    guard let attempt else { return }
    unknownAttempts = attempt.count
    print("[Harness] quiet line: an unknown PC ('\(attempt.name)' at \(attempt.address)) tried to connect "
          + "(\(attempt.count) time\(attempt.count == 1 ? "" : "s")), no dialog")
}.store(in: &cancellables)
// D4: the Mac's notice when the display moves to another PC; EXDP_MOVE_BACK=1
// clicks its "Move back" once, two seconds later
var movedBack = false
sender.$handoff.receive(on: DispatchQueue.main).sink { notice in
    guard let notice else { return }
    print("[Harness] notice: the display moved from '\(notice.from)' to '\(notice.to)'"
          + (notice.canMoveBack ? ", Move back offered" : ""))
    guard ProcessInfo.processInfo.environment["EXDP_MOVE_BACK"] == "1", !movedBack, notice.canMoveBack else { return }
    movedBack = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        print("[Harness] Move back")
        sender.moveDisplayBack()
    }
}.store(in: &cancellables)

var config = EncoderConfig()
config.width = Int32(width)
config.height = Int32(height)
let encoder = try! VideoEncoder(config: config)
encoder.onEncodedFrame = { sb, key, timing in
    guard sender.state.isStreaming else { return }
    if let frame = H264Converter.annexBData(from: sb, isKeyframe: key, reservedPrefix: FrameTimingPrefix.size) {
        sender.sendVideoFrame(frameData: frame, isKeyframe: key, timing: timing)
    }
}
sender.onKeyframeRequest = { encoder.forceKeyframe() }

// Adaptive bitrate exactly as in the app (docs/SMOOTHNESS.md, step 6)
governor.onBitrateChange = { encoder.updateBitrate($0) }
governor.encoderOutputBps = { Int(encoder.currentStats().outputBitrateMbps * 1_000_000) }
governor.sentBps = { Int(sender.statsSnapshot().sendMbps * 1_000_000) }
sender.onQualityReport = { governor.onQualityReport($0) }
sender.onRateFeedback = { governor.onRateFeedback($0) }

let captureQueue = DispatchQueue(label: "capture", qos: .userInteractive)
var harnessFps = 60                      // captureQueue
let frameTimer = DispatchSource.makeTimerSource(queue: captureQueue)
/// Step 7: synthetic frames at the frame rate the app would stream at
func setFrameRate(_ fps: Int) {
    captureQueue.async {
        guard fps != harnessFps else { return }
        print("[Harness] frame rate \(harnessFps) -> \(fps) FPS")
        harnessFps = fps
        encoder.updateFrameRate(fps)
        frameTimer.schedule(deadline: .now(), repeating: .nanoseconds(1_000_000_000 / fps), leeway: .microseconds(500))
    }
}

// Pointer drawn by the receiver (docs/SMOOTHNESS.md, step 1)
var pointerMonitor: PointerMonitor?
var pointerScript: DispatchSourceTimer?
sender.onReceiverCaps = { caps in
    let flags = caps.flags
    // 120 Hz (docs/SMOOTHNESS.md, step 7): the frame rate the app would choose
    // on High, with a 120 Hz display and an encoder that keeps up
    setFrameRate(FrameRate.choose(preset: .high, receiverRefreshHz: caps.refreshHz,
                                  displayRefreshHz: 120, encoderKeepsUp: true))
    DispatchQueue.main.async {
        print("[Harness] RECEIVER_CAPS 0x\(String(flags, radix: 16)), screen \(caps.refreshHz) Hz")
        pointerMonitor?.stop()
        pointerMonitor = nil
        pointerScript?.cancel()
        pointerScript = nil
        guard flags & ReceiverCapsPayload.localCursor != 0 else { return }

        // The real monitor: this Mac's pointer image and position
        let monitor = PointerMonitor(displayID: CGMainDisplayID(), streamWidth: width, echo: PointerEcho())
        monitor.onShape = { sender.sendCursorShape($0) }
        monitor.onPosition = { sender.sendCursorPosition($0) }
        monitor.start()
        pointerMonitor = monitor

        // Then a path the receiver can check: the arrow, 100 steps along the
        // diagonal at 120 Hz, then off to another display
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            guard pointerMonitor === monitor else { return }
            monitor.stop()
            pointerMonitor = nil
            if let arrow = PointerImage.render(.arrow, streamPixelsPerPoint: 1) { sender.sendCursorShape(arrow) }
            var step = 0
            let script = DispatchSource.makeTimerSource(queue: .main)
            script.schedule(deadline: .now(), repeating: .microseconds(8333))
            script.setEventHandler {
                if step < 100 {
                    let t = Float(step) / 99
                    sender.sendCursorPosition(CursorPositionPayload(x: t, y: t, flags: CursorPositionPayload.visible))
                } else {
                    sender.sendCursorPosition(CursorPositionPayload(x: 0, y: 0, flags: 0))
                    script.cancel()
                    print("[Harness] pointer: scripted path sent")
                }
                step += 1
            }
            script.resume()
            pointerScript = script
        }
    }
}
sender.streamWidth = UInt32(width)
sender.streamHeight = UInt32(height)
sender.startListening()

// Full-range NV12, as the app captures since docs/SMOOTHNESS.md step 4
let attrs: [CFString: Any] = [
    kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
    kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height,
    kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]]
var pool: CVPixelBufferPool?
CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &pool)

var frameIndex: Int64 = 0
var rng = SystemRandomNumberGenerator()
// EXDP_CONTENT=still: a nearly idle desktop. ScreenCaptureKit delivers a frame
// only when something changes: here 20 a second, small changes as when typing.
// The encoder then sends far less than its target, as in the app most of the time.
let stillContent = ProcessInfo.processInfo.environment["EXDP_CONTENT"] == "still"
frameTimer.schedule(deadline: .now(), repeating: .nanoseconds(1_000_000_000 / harnessFps), leeway: .microseconds(500))
frameTimer.setEventHandler {
    if stillContent && frameIndex % Int64(max(1, harnessFps / 20)) != 0 { frameIndex += 1; return }
    var pbOut: CVPixelBuffer?
    CVPixelBufferPoolCreatePixelBuffer(nil, pool!, &pbOut)
    guard let pb = pbOut else { return }
    CVPixelBufferLockBaseAddress(pb, [])
    let luma = CVPixelBufferGetBaseAddressOfPlane(pb, 0)!.assumingMemoryBound(to: UInt8.self)
    let lumaBpr = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
    let chroma = CVPixelBufferGetBaseAddressOfPlane(pb, 1)!.assumingMemoryBound(to: UInt8.self)
    let chromaBpr = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
    let barX = Int(frameIndex * 8) % (width - 64)
    for y in 0..<height {
        let row = luma + y * lumaBpr
        if stillContent {
            memset(row, Int32(y & 0xFF), width)
            if y >= 100 && y < 116 { memset(row + 100 + Int(frameIndex % 600), 0xFF, 8) }   // "typing"
            continue
        }
        memset(row, Int32(truncatingIfNeeded: (y + Int(frameIndex)) & 0xFF), width)
        memset(row + barX, 0xFF, 64)
        if y >= 300 && y < 420 {
            for x in stride(from: 400, to: 880, by: 4) { row[x] = UInt8.random(in: 0...255, using: &rng) }
        }
    }
    for y in 0..<height / 2 { memset(chroma + y * chromaBpr, 128, width) }   // grey: no colour
    CVPixelBufferUnlockBaseAddress(pb, [])
    // Host-clock timestamps, as ScreenCaptureKit's: they keep rising when the rate changes
    let pts = CMClockGetTime(CMClockGetHostTimeClock())
    frameIndex += 1
    encoder.encode(pixelBuffer: pb, presentationTime: pts,
                   duration: CMTime(value: 1, timescale: CMTimeScale(harnessFps)),
                   captureUs: HostClock.nowUs(), captureIsReal: true)
}
frameTimer.resume()

let metrics = ProcessMetrics()
_ = metrics.sample()
let statTimer = DispatchSource.makeTimerSource(queue: .main)
statTimer.schedule(deadline: .now() + 1, repeating: 1)
statTimer.setEventHandler {
    let es = encoder.currentStats(), u = metrics.sample()
    guard sender.state.isStreaming else { return }
    var p = SenderStatsPayload()
    p.captureFps100 = UInt32(captureQueue.sync { harnessFps } * 100)
    p.encodeFps100 = UInt32(es.encodedFps * 100)
    p.cpuPercent100 = UInt32(u.cpuPercent * 100)
    p.memoryMB = UInt32(u.memoryMB)
    p.encoderKbps = UInt32(es.outputBitrateMbps * 1000)
    p.targetKbps = UInt32(es.targetBitrateMbps * 1000)
    p.flags = es.isHardwareAccelerated ? SenderStatsPayload.flagHardwareEncoder : 0
    p.pacingSpreadUs = UInt32(sender.statsSnapshot().pacingSpreadUs)
    sender.sendSenderStats(p)
}
statTimer.resume()

// Every 2 s: frames encoded and sent, state, and whether the network queue answers
let startedAt = CACurrentMediaTime()
let heartbeat = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
heartbeat.schedule(deadline: .now() + 2, repeating: 2)
heartbeat.setEventHandler {
    let answered = DispatchSemaphore(value: 0)
    sender.probeNetworkQueue { answered.signal() }
    let alive = answered.wait(timeout: .now() + 0.5) == .success
    print(String(format: "[Harness] t=%.0fs encoded %llu sent %llu, %@, network queue %@",
                 CACurrentMediaTime() - startedAt, encoder.currentStats().encodedFrames,
                 sender.statsSnapshot().framesSent, sender.state.displayText, alive ? "ok" : "NOT ANSWERING"))
}
heartbeat.resume()

DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
    let ns = sender.statsSnapshot()
    print("[Harness] done: encoded \(encoder.currentStats().encodedFrames), sent \(ns.framesSent) frames, "
          + "receiver RTT \(ns.receiverRttMs.map { String(format: "%.1f", $0) } ?? "-") ms")
    sender.shutdown()
    exit(0)
}
dispatchMain()
