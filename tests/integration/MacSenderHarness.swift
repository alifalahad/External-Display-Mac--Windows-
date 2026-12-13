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
// SCREENS.md S2, a screen for each PC: EXDP_MAX_SCREENS (unset: 1, one PC at
// a time as before S2: one shared 1280×720 screen streams to whichever PC
// shows the display). Above 1 every PC gets a screen of its own at the size it
// says (ScreenPlan), with its own encoder and bitrate governor, as the app's
// engine does. Commands: screens <n>; the report adds inputBy (input taken,
// per PC), screens (each PC's screen: size and frame rate) and showing
// SCREENS.md S3, one PC controls: EXDP_CONTROL_FREE_AFTER=<s> shortens the
// time after which control is free (default 120 s); the rights command takes
// askControl=1 ("F9 asks me first"); commands:
//   givecontrol | keepcontrol     the question "may it have the mouse and keyboard?"
//   giveback                      "Give back" on the notice "‘B’ has the mouse and keyboard now"
// and the report adds controller (who has control; " (away)" while its PC
// reconnects), controlMoves (every PC control moved to, in order: what the
// engine was told; "-" for nobody), controlNotice (the Mac's notice) and
// questionKind (connect, display or control)
// SCREENS.md S4, watching another screen: the rights command takes watch=1
// ("May watch other screens"); this Mac's own screen is one more synthetic
// screen ("mac", 1280×720) while a PC watches it; each screen's bitrate
// follows its watchers through the app's ViewerRates and its keyframes are
// paced by its KeyframePacer, as in the app. inputBy counts input by the
// screen it landed on. The report adds watchers ("PC A<PC B,PC C;mac<PC D"),
// rates (each screen's bitrate and its own PC's, kbps: "PC A:10000/20000")
// and macScreen (1 while this Mac's screen streams)
// SCREENS.md S5, the Mac as a hub: the harness keeps the Mac awake for its PCs
// as the app does (KeepAwake, with the app's rule); commands:
//   stopscreen <name>             "Stop this screen" in the Mac's list
//   givecontrolto <name>          "Give the mouse and keyboard to …"
//   password [<text>]             this Mac's password for new PCs (none: removed)
//   (real mode) resolution <name>|<w>x<h>|same   the size beside its screen in the Mac's window
//   (real mode) systemsize <name>|<w>x<h>        the same in System Settings → Displays
//   (real mode) systemmirror <name>|on|off       System Settings mirrors its screen to this Mac's
//   (real mode) mirror on|off                    Extend or Mirror at the top of the Mac's window
//   (real mode) optimize mac|pc|<name>           Optimize for, beside it (MirrorPlan)
//   (real mode) macresolution <w>x<h>|own         this Mac's resolution in the screen's menu (own: as
//                                                at the start, also left so when the harness ends)
//   and the report adds (real mode) mirror ("PC A<PC A,PC B": the leader of this Mac's mirror set,
//   "mac" for this Mac, then the screens in it; "" none), macsize (this Mac's display's mode) and
//   macsizes (the resolutions its screen's menu offers for it)
//   and the report adds (real mode) dock (the screen showing the Dock: a PC's name, "mac" or "none")
//   and macspace (1.1.2: "desktop", or "full screen" while an app is full screen on this Mac's screen)
//   and captured (each screen's display and the one captured: "PC A:5>5")
//   displaysleep <seconds>        this Mac's displays sleep (pmset displaysleepnow)
//                                 and wake after that long, as a key press would
// SCREENS.md S7, the long run: the report adds memoryMB (this process's
// footprint, as Activity Monitor's Memory column)"
// SCREENS.md S6, two monitors on one PC: the report adds placements (where
// each PC's second monitor says it is: "PC A · 2:2/-120", side/offset) and in
// real mode displays (each screen's display as macOS arranged it)
// and the report adds awake (this process's power assertions, as macOS lists
// them), awakeSamples / awakeMisses (every 5 s: a PC connected without the
// assertion is a miss), slept (seconds the Mac slept during the run: the wall
// clock ran on while the process's did not) and pcNumbers (each PC's last
// report: "PC A:rtt=1,loss=0.0")
//
// The app's own engine (EXDP_REAL_CAPTURE=1, run-loopback.sh's real mode):
// ScreenCaptureEngine instead of synthetic screens — real virtual displays,
// ScreenCaptureKit, the app's input, pointer and keyboard-focus handover —
// started as an app with Screen Recording and Accessibility. Its settings and
// pairings live in the run's home (CFFIXED_USER_HOME): a screen for each PC,
// 1280×720 for a PC that says no size, and never the Mac's own clipboard.
// `harness --check-permissions` asks for both and says whether it has them;
// with --wait it stays open (so that macOS lists it to be switched on) until
// Accessibility is allowed, at most 10 minutes; `--peek-permissions` only says.
//
//   harness <seconds> <code-file> <pairing-dir>
// =============================================================================

import Foundation
import AppKit
import CoreVideo
import CoreMedia
import Combine

_ = NSApplication.shared   // NSCursor needs AppKit set up
if CommandLine.arguments.contains("--check-permissions") {   // real mode: asked once, before the runs
    var screenRecording = CGPreflightScreenCaptureAccess(), accessibility = AXIsProcessTrusted()
    if !screenRecording { CGRequestScreenCaptureAccess() }
    if !accessibility {
        AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }
    // An app that quits at once after asking is not listed in System Settings: it stays open
    // until Accessibility is switched on (Screen Recording counts from its next start)
    if CommandLine.arguments.contains("--wait") && !(screenRecording && accessibility) {
        let until = Date().addingTimeInterval(600)
        while Date() < until && !AXIsProcessTrusted() { RunLoop.main.run(until: Date().addingTimeInterval(1)) }
        accessibility = AXIsProcessTrusted()
        screenRecording = CGPreflightScreenCaptureAccess()
    }
    print("screen-recording=\(screenRecording ? 1 : 0) accessibility=\(accessibility ? 1 : 0)")
    exit(screenRecording && accessibility ? 0 : 2)
}
if CommandLine.arguments.contains("--peek-permissions") {   // asks nothing
    print("screen-recording=\(CGPreflightScreenCaptureAccess() ? 1 : 0) accessibility=\(AXIsProcessTrusted() ? 1 : 0)")
    exit(0)
}
var pairingFileWatcher: DispatchSourceTimer?   // D5: kept alive for the whole run
setvbuf(stdout, nil, _IOLBF, 0)   // lines reach the log at once (also if the run is killed)

let args = CommandLine.arguments
let duration = Double(args.count > 1 ? args[1] : "20") ?? 20
let codeFile = args.count > 2 ? args[2] : "code.txt"
let pairingDir = URL(fileURLWithPath: args.count > 3 ? args[3] : "pairings")
let width = 1280, height = 720

let rejectPairings = ProcessInfo.processInfo.environment["EXDP_REJECT"] == "1"
#if REAL_CAPTURE   // run-loopback.sh's real mode compiles the whole app with -D REAL_CAPTURE
let realCapture = ProcessInfo.processInfo.environment["EXDP_REAL_CAPTURE"] == "1"
if realCapture {   // the app's settings, in this run's home
    UserDefaults.standard.set(true, forKey: "screenForEachPC")
    UserDefaults.standard.set(1280, forKey: "defaultScreenWidth")
    UserDefaults.standard.set(720, forKey: "defaultScreenHeight")
    UserDefaults.standard.set(false, forKey: "shareClipboard")   // the Mac's own clipboard stays out of it
}
let engine: ScreenCaptureEngine? = realCapture ? ScreenCaptureEngine() : nil
#if REAL_CAPTURE
/// This Mac's display's mode at the start (macresolution own; back to it at the end)
let macStartSize = VirtualDisplayManager.size(of: macDisplay())
#endif
let sender = engine?.sender ?? StreamSender()
#else
let realCapture = false   // built without the app's engine
let sender = StreamSender()
#endif
sender.advertise = false
if ProcessInfo.processInfo.environment["EXDP_FORGET_PCS"] == "1" {
    try? FileManager.default.removeItem(at: pairingDir.appendingPathComponent("pairings-v2.json"))
    print("[Harness] forgot every PC")
}
#if REAL_CAPTURE
let pairing = engine?.pairingManager ?? PairingManager(directory: pairingDir)
#else
let pairing = PairingManager(directory: pairingDir)
#endif
sender.pairingManager = pairing
let identity = MacIdentity(directory: pairingDir,
                           computerName: ProcessInfo.processInfo.environment["EXDP_MAC_NAME"] ?? "Loopback Mac")
sender.setIdentity(id: identity.id, name: identity.name)
#if REAL_CAPTURE
let password = engine?.password ?? AccessPassword(directory: pairingDir, macId: identity.id)
#else
let password = AccessPassword(directory: pairingDir, macId: identity.id)
#endif
sender.accessPassword = password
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
var inputBy: [String: Int] = [:]                                // S2: by device ID (main queue)
let engineInput = sender.onInputEvent   // real mode: the engine's InputInjector moves the real pointer
sender.onInputEvent = { device, event in
    DispatchQueue.main.async { inputDelivered += 1; inputBy[device, default: 0] += 1 }
    engineInput?(device, event)
}
sender.onClipboardData = { _ in DispatchQueue.main.async { clipboardDelivered += 1 } }   // never the Mac's clipboard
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
            case "askControl": p.askBeforeTakingControl = on   // S3
            case "watch": p.watchesOthers = on                   // S4
            case "macscreen": p.showsMacScreen = on              // "Shows this Mac's screen" (1.1.1: mirrored)
            default: break
            }
        }
        #if REAL_CAPTURE
        if let engine {   // as the app does it: also its screen's mirroring
            engine.setPermissions(p, for: id)
            return
        }
        #endif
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
        guard let question = sender.question, case .takeDisplay = question.kind else { return print("[Harness]   no question") }
        sender.answerDisplay(peerId: question.peerId, allow: verb == "movedisplay")
    case "givecontrol", "keepcontrol":   // S3
        guard let question = sender.question, case .takeControl = question.kind else { return print("[Harness]   no question") }
        sender.answerControl(peerId: question.peerId, allow: verb == "givecontrol")
    case "stopscreen":   // S5
        guard let name = fields.first ?? (parts.count > 1 ? parts[1] : nil), let id = deviceId(named: name) else {
            return print("[Harness]   no such PC")
        }
        sender.stopScreen(deviceId: id)
    case "givecontrolto":   // S5
        guard let name = fields.first ?? (parts.count > 1 ? parts[1] : nil), let id = deviceId(named: name) else {
            return print("[Harness]   no such PC")
        }
        sender.giveControl(to: id)
    case "displaysleep":   // S5, real mode: the captures stop and must start again
        let seconds = Double(fields.first ?? "") ?? Double(parts.count > 1 ? parts[1] : "") ?? 8
        let pmset = Process()
        pmset.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        pmset.arguments = ["displaysleepnow"]
        try? pmset.run()
        print("[Harness] the displays sleep for \(Int(seconds)) s")
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            let wake = Process()
            wake.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
            wake.arguments = ["-u", "-t", "1"]   // user activity: the displays wake
            try? wake.run()
            print("[Harness] the displays wake")
        }
    case "giveback":   // S3
        guard sender.controlNotice?.canGiveBack == true else { return print("[Harness]   no Give back") }
        sender.giveControlBack()
    case "screens":   // S2: one PC at a time, or a screen for each
        let count = Int(fields.first ?? "") ?? Int(parts.count > 1 ? parts[1] : "") ?? 1
        maxScreens = count
        sender.setScreens(max: count, fallbackSize: (width, height), macScreenSize: (width, height))
    #if REAL_CAPTURE
    case "resolution", "systemsize", "systemmirror":
        guard let engine, fields.count == 2, let id = deviceId(named: fields[0]),
              let screen = engine.screens.first(where: { $0.id == id }) else { return print("[Harness]   no such screen") }
        let wh = fields[1].split(separator: "x").compactMap { Int($0) }
        let size = wh.count == 2 ? ScreenSize(width: wh[0], height: wh[1]) : nil
        switch verb {
        case "resolution":
            engine.setResolution(size, for: screen)
        case "systemsize":
            guard let size, let display = engine.displayForTests(id)?.own,
                  let mode = (CGDisplayCopyAllDisplayModes(display, nil) as? [CGDisplayMode])?
                      .first(where: { $0.width == size.width && $0.height == size.height }) else { return print("[Harness]   no such mode") }
            var config: CGDisplayConfigRef?
            CGBeginDisplayConfiguration(&config)
            CGConfigureDisplayWithDisplayMode(config, display, mode, nil)
            print("[Harness]   System Settings: \(CGCompleteDisplayConfiguration(config, .forSession).rawValue)")
        default:   // systemmirror; for this app only: undone when it quits
            guard let display = engine.displayForTests(id)?.own else { return }
            var config: CGDisplayConfigRef?
            CGBeginDisplayConfiguration(&config)
            CGConfigureDisplayMirrorOfDisplay(config, display, fields[1] == "on" ? CGMainDisplayID() : kCGNullDirectDisplay)
            print("[Harness]   mirroring: \(CGCompleteDisplayConfiguration(config, .forAppOnly).rawValue)")
        }
    case "mirror":
        engine?.mirrorsMac = (fields.first ?? (parts.count > 1 ? parts[1] : "")) == "on"
    case "optimize":
        guard let engine, let what = fields.first ?? (parts.count > 1 ? parts[1] : nil) else { return }
        engine.mirrorOptimizedFor = what == "mac" ? MirrorPlan.mac : what == "pc" ? MirrorPlan.anyPC
            : deviceId(named: what) ?? MirrorPlan.anyPC
    case "macresolution":
        guard let engine, let what = fields.first ?? (parts.count > 1 ? parts[1] : nil) else { return }
        let wh = what.split(separator: "x").compactMap { Int($0) }
        guard let size = what == "own" ? macStartSize : wh.count == 2 ? ScreenSize(width: wh[0], height: wh[1]) : nil else {
            return print("[Harness]   no such size")
        }
        engine.setMacResolution(size)
    #endif
    case "password":
        if parts.count > 1 { password.set(parts[1]) } else { password.remove() }
        sender.passwordChanged()
    case "sleep":   // D8
        let seconds = Double(fields.first ?? "") ?? Double(parts.count > 1 ? parts[1] : "") ?? 3
        sender.simulateSleep(seconds: seconds)
    case "report":
        let ns = sender.statsSnapshot()
        let moves: String = controlMoves.map { $0.map(nameOf) ?? "-" }.joined(separator: ";")
        let report = "inputDelivered=\(inputDelivered)\ninputDropped=\(ns.inputDropped)\n"
            + "clipboardDelivered=\(clipboardDelivered)\nclipboardDropped=\(ns.clipboardDropped)\n"
            + "question=\(sender.question.map { "\($0.name)" } ?? "")\npaired=\(pairedListText())\n"
            + "notice=\(sender.deviceNotice?.text ?? "")\n"
            + "labels=\(pairing.pairedDevices.map(\.label).sorted().joined(separator: ";"))\n"   // D8
            + "otherMacLookups=\(ns.otherMacLookups)\nrequests=\(requestsSeen)\nunknownAttempts=\(unknownAttempts)\n"
            + "kept=\(sender.displayKeptFor ?? "")\n"
            + "inputBy=\(inputBy.map { "\(nameOf($0.key)):\($0.value)" }.sorted().joined(separator: ";"))\n"   // S2
            + "screens=\(screensText())\nshowing=\(sender.connectedDevices.filter { $0.value.showsDisplay }.map { nameOf($0.key) }.sorted().joined(separator: ";"))\n"
            + "controller=\(controllerText())\ncontrolMoves=\(moves)\n"   // S3
            + "controlNotice=\(controlNoticeText(sender.controlNotice))\nquestionKind=\(questionKind(sender.question))\n"
            + "watchers=\(watchersText())\nrates=\(ratesText())\nmacScreen=\(macScreenText())\n"   // S4
            + "awake=\(KeepAwake.ownAssertions().joined(separator: ";"))\nawakeSamples=\(awakeSamples)\n"   // S5
            + "awakeMisses=\(awakeMisses)\nslept=\(Int(sleptSeconds))\npcNumbers=\(pcNumbersText())\n"
            + "memoryMB=\(Int(ProcessMetrics().sample().memoryMB))\n"   // S7"
            + "placements=\(placementsText())\ndisplays=\(displaysText())\n"   // S6
            + "dock=\(dockText())\ncaptured=\(capturedText())\npointer=\(pointerText())\n"   // 1.1, real mode
            + "macspace=\(macSpaceText())\n"   // 1.1.2, real mode: this Mac's screen shows a desktop or a full-screen app
            + "mirror=\(mirrorText())\nmacsize=\(macSizeText())\nmacsizes=\(macSizesText())\n"   // 1.1, real mode: Optimize for
            + "modes=\(screenModesText())\n"   // R12, real mode: each PC's screen, Retina or not
            + "logBytes=\(logBytes())\nsecurity=\(securityLines())\n"   // D9
        if let file = environment["EXDP_MAC_REPORT_FILE"] {
            try? report.write(toFile: file, atomically: true, encoding: .utf8)
        }
    default:
        print("[Harness]   unknown command")
    }
}
// S3: who has control, every move the engine was told of, the Mac's notice
var controlMoves: [String?] = []   // device IDs (named when reported: a new pairing is listed a moment later)
func controllerText() -> String {
    guard let id = sender.controllerDeviceId else { return "" }
    return nameOf(id) + (sender.controllerAway ? " (away)" : "")
}
func controlNoticeText(_ notice: ControlNotice?) -> String {
    guard let notice else { return "" }
    return "\(notice.from)>\(notice.to)" + (notice.canGiveBack ? " giveback" : "")
}
func questionKind(_ question: DeviceQuestion?) -> String {
    switch question?.kind {
    case .connect: return "connect"
    case .takeDisplay: return "display"
    case .takeControl: return "control"
    case nil: return ""
    }
}
// S5: the Mac awake for its PCs, as the app keeps it (real mode: the engine's own)
let keepAwake = KeepAwake()
var awakeSamples = 0, awakeMisses = 0   // main queue
var sleptSeconds = 0.0
func updateKeepAwake() {
    guard !realCapture else { return }
    keepAwake.apply(KeepAwake.wanted(enabled: true, connectedPCs: sender.connectedDevices.count,
                                     keptScreens: sender.displayKeptFor == nil ? 0 : 1,
                                     screensShown: sender.connectedDevices.values.filter(\.showsDisplay).count))
}
func pcNumbersText() -> String {
    sender.receiverNumbers().map { id, n in
        "\(nameOf(id)):rtt=\(n.rttMs.map { String(Int($0)) } ?? "-"),loss=\(String(format: "%.1f", n.lossPercent))"
    }.sorted().joined(separator: ";")
}
// Every 5 s: is the assertion held while a PC is connected; did the Mac sleep
// (the process's clock stops while the Mac sleeps, the wall clock does not)?
var lastWall = Date(), lastMono = CACurrentMediaTime()
let awakeTimer = DispatchSource.makeTimerSource(queue: .main)
awakeTimer.schedule(deadline: .now() + 5, repeating: 5)
awakeTimer.setEventHandler {
    let wall = Date(), mono = CACurrentMediaTime()
    let gap = wall.timeIntervalSince(lastWall) - (mono - lastMono)
    if gap > 2 { sleptSeconds += gap; print("[Harness] the Mac slept for \(Int(gap)) s") }
    lastWall = wall
    lastMono = mono
    guard !sender.connectedDevices.isEmpty else { return }
    awakeSamples += 1
    if !KeepAwake.ownAssertions().contains(where: { $0.contains(KeepAwake.systemName) }) { awakeMisses += 1 }
}
awakeTimer.resume()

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
}.store(in: &cancellables)
// D8: the line the Mac window shows when a program holds the usual port
sender.$portNote.compactMap { $0 }.removeDuplicates().receive(on: DispatchQueue.main).sink { note in
    print("[Harness] port: \(note)")
}.store(in: &cancellables)
sender.$displayKeptFor.dropFirst().removeDuplicates().receive(on: DispatchQueue.main).sink { kept in
    print("[Harness] " + (kept.map { "the display is kept for '\($0)'" } ?? "nothing kept"))
}.store(in: &cancellables)
// S5: awake while PCs are connected
sender.$connectedDevices.combineLatest(sender.$displayKeptFor).receive(on: DispatchQueue.main).sink { _ in
    DispatchQueue.main.async {
        let before = keepAwake.holding
        updateKeepAwake()
        if keepAwake.holding != before {
            print("[Harness] awake: " + (keepAwake.holding.system ? "held (\(sender.connectedDevices.count) PCs)" : "let go"))
        }
    }
}.store(in: &cancellables)
// D6: the questions the Mac's window would show
sender.$question.receive(on: DispatchQueue.main).sink { question in
    guard let question else { return }
    switch question.kind {
    case .connect: print("[Harness] question: '\(question.name)' wants to connect")
    case .takeDisplay(let from): print("[Harness] question: '\(question.name)' wants the display (now on '\(from)')")
    case .takeControl(let from): print("[Harness] question: '\(question.name)' wants the mouse and keyboard ('\(from)' has them)")
    }
}.store(in: &cancellables)
// S3: the Mac's notice when control moves, and what the engine is told
sender.$controlNotice.receive(on: DispatchQueue.main).sink { notice in
    guard let notice else { return }
    print("[Harness] notice: '\(notice.to)' has the mouse and keyboard now (from '\(notice.from)'"
          + (notice.why.isEmpty ? ")" : "; \(notice.why))") + (notice.canGiveBack ? ", Give back offered" : ""))
}.store(in: &cancellables)
let engineControl = sender.onControlMoved   // real mode: the pointer and the keyboard focus move
sender.onControlMoved = { move in
    engineControl?(move)
    DispatchQueue.main.async {
        if move.to == move.from {   // S4: the PC in control shows another screen
            print("[Harness] control: '\(move.to.map(nameOf) ?? "-")' works on the screen of '"
                  + "\(move.toScreen.map(nameOf) ?? "-")' now")
            return
        }
        controlMoves.append(move.to)
        print("[Harness] control: " + (move.to.map { "'\(nameOf($0))'" } ?? "nobody") + " has the mouse and keyboard"
              + (move.from.map { " (from '\(nameOf($0))')" } ?? ""))
    }
}
// S4: who watches which screen, as the Mac's window shows it
sender.$watchers.dropFirst().removeDuplicates().receive(on: DispatchQueue.main).sink { map in
    print("[Harness] watchers: " + (map.isEmpty ? "none" : watchersText(map)))
}.store(in: &cancellables)
if let seconds = Double(environment["EXDP_CONTROL_FREE_AFTER"] ?? "") { sender.setControlFreeAfter(seconds) }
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

// ── Screens (SCREENS.md S2) ─────────────────────────────────────────────────

var maxScreens = realCapture ? ScreenPlan.maxScreens : Int(environment["EXDP_MAX_SCREENS"] ?? "") ?? 1
if !realCapture { sender.setScreens(max: maxScreens, fallbackSize: (width, height), macScreenSize: (width, height)) }
// EXDP_CONTENT=still: a nearly idle desktop. ScreenCaptureKit delivers a frame
// only when something changes: here 20 a second, small changes as when typing.
// The encoder then sends far less than its target, as in the app most of the time.
let stillContent = environment["EXDP_CONTENT"] == "still"

/// The name this Mac shows for a device ID ("mac": this Mac's own screen;
/// S6: "PC A · 2" for the key of a PC's second monitor's screen)
func nameOf(_ deviceId: String) -> String {
    let device = ScreenKey.device(of: deviceId)
    let name = pairing.pairedDevices.first(where: { $0.id == device })?.name ?? String(device.prefix(8))
    return ScreenKey.label(name, key: deviceId)
}

/// S4: "PC A<PC B,PC C;mac<PC D"
func watchersText(_ map: [String: [String]]? = nil) -> String {
    (map ?? sender.watchers).map { "\(nameOf($0.key))<\($0.value.joined(separator: ","))" }.sorted().joined(separator: ";")
}

/// One screen: synthetic frames (full-range NV12, as the app captures since
/// docs/SMOOTHNESS.md step 4), the real encoder and bitrate governor
final class SyntheticScreen {
    let width: Int, height: Int
    let encoder: VideoEncoder
    let governor = BitrateGovernor(preset: .balanced)
    let rates = ViewerRates(preset: .balanced)       // S4: the owner's bitrate and the watchers'
    private let keyframes = KeyframePacer()          // S4: merged while several PCs show it
    private(set) var ownerBps = QualityPreset.balanced.startBitrateBps
    private let queue = DispatchQueue(label: "harness.screen", qos: .userInteractive)
    private let timer: DispatchSourceTimer
    private let lock = NSLock()
    private var _target: String        // the PC its video goes to
    private var _fps = 60
    var wantedFps = 60                 // screensQueue: what its PC's screen asks for (step 7)
    private var frameIndex: Int64 = 0  // queue
    private var pool: CVPixelBufferPool?
    private var rng = SystemRandomNumberGenerator()

    var target: String {
        get { lock.lock(); defer { lock.unlock() }; return _target }
        set { lock.lock(); _target = newValue; lock.unlock() }
    }
    var fps: Int { lock.lock(); defer { lock.unlock() }; return _fps }

    init(target: String, width: Int, height: Int) {
        self.width = width
        self.height = height
        _target = target
        var config = EncoderConfig()
        config.width = Int32(width)
        config.height = Int32(height)
        encoder = try! VideoEncoder(config: config)
        timer = DispatchSource.makeTimerSource(queue: queue)
        let attrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]]
        CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &pool)
        encoder.onEncodedFrame = { [weak self] sb, key, timing in
            guard let self else { return }
            if let frame = H264Converter.annexBData(from: sb, isKeyframe: key, reservedPrefix: FrameTimingPrefix.size) {
                sender.sendVideoFrame(deviceId: self.target, frameData: frame, isKeyframe: key, timing: timing)
            }
        }
        // Adaptive bitrate exactly as in the app (docs/SMOOTHNESS.md, step 6), from its own channel;
        // S4: with its watchers' (ViewerRates), as ScreenStream does
        rates.onBitrate = { [weak self] in self?.encoder.updateBitrate($0) }
        governor.onBitrateChange = { [weak self] in self?.ownerBps = $0; self?.rates.setOwnerTarget($0) }
        rates.onTooSlow = { [weak self] viewer in
            guard let self else { return }
            print("[Harness] '\(nameOf(viewer))' is too slow for the screen of '\(nameOf(self.target))'")
            sender.watcherTooSlow(deviceId: viewer, screen: self.target)
        }
        governor.encoderOutputBps = { [weak self] in Int((self?.encoder.currentStats().outputBitrateMbps ?? 0) * 1_000_000) }
        governor.sentBps = { [weak self] in Int(sender.sendMbps(deviceId: self?.target ?? "") * 1_000_000) }
        timer.schedule(deadline: .now(), repeating: .nanoseconds(1_000_000_000 / 60), leeway: .microseconds(500))
        timer.setEventHandler { [weak self] in self?.frame() }
        timer.resume()
    }

    /// Step 7: synthetic frames at the frame rate the app would stream at
    func setFrameRate(_ fps: Int) {
        queue.async { [weak self] in
            guard let self, fps != self.fps else { return }
            print("[Harness] frame rate \(self.fps) -> \(fps) FPS (\(self.width)×\(self.height))")
            self.lock.lock(); self._fps = fps; self.lock.unlock()
            self.encoder.updateFrameRate(fps)
            self.timer.schedule(deadline: .now(), repeating: .nanoseconds(1_000_000_000 / fps), leeway: .microseconds(500))
        }
    }

    func stop() {
        timer.cancel()
        queue.sync {}
        encoder.stop()
    }

    /// As ScreenStream: at most one per 100 ms, per 300 ms with several PCs; never dropped (S4)
    func requestKeyframe() {
        queue.async { [weak self] in
            guard let self, let wait = self.keyframes.request(now: CACurrentMediaTime()) else { return }
            guard wait > 0 else { return self.encoder.forceKeyframe() }
            self.queue.asyncAfter(deadline: .now() + wait) { [weak self] in
                guard let self else { return }
                self.keyframes.made(now: CACurrentMediaTime())
                self.encoder.forceKeyframe()
            }
        }
    }

    /// S4: who shows it now
    func setViewers(ownerShows: Bool, watchers: [String]) {
        rates.setViewers(ownerShows: ownerShows, watchers: watchers)
        keyframes.interval = WatchPolicy.keyframeInterval(viewers: (ownerShows ? 1 : 0) + watchers.count)
    }

    /// S4: its own PC steers the governor, a watcher its share
    func rateFeedback(from viewer: String, _ feedback: RateFeedbackPayload) {
        if viewer == target {
            governor.onRateFeedback(feedback)
        } else {
            rates.feedback(from: viewer, feedback, encoderBps: governor.encoderOutputBps())
        }
    }

    private func frame() {
        let fps = self.fps
        if stillContent && frameIndex % Int64(max(1, fps / 20)) != 0 { frameIndex += 1; return }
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
                for x in stride(from: 400, to: min(880, width), by: 4) { row[x] = UInt8.random(in: 0...255, using: &rng) }
            }
        }
        for y in 0..<height / 2 { memset(chroma + y * chromaBpr, 128, width) }   // grey: no colour
        CVPixelBufferUnlockBaseAddress(pb, [])
        // Host-clock timestamps, as ScreenCaptureKit's: they keep rising when the rate changes
        let pts = CMClockGetTime(CMClockGetHostTimeClock())
        frameIndex += 1
        encoder.encode(pixelBuffer: pb, presentationTime: pts,
                       duration: CMTime(value: 1, timescale: CMTimeScale(fps)),
                       captureUs: HostClock.nowUs(), captureIsReal: true)
    }
}

/// The screens, by device ID; one PC at a time: one, "shared"
let screensQueue = DispatchQueue(label: "harness.screens")
var screens: [String: SyntheticScreen] = [:]   // screensQueue

/// The screen a device's video comes from (screensQueue)
func screen(for deviceId: String) -> SyntheticScreen? {
    if let own = screens[deviceId] { return own }
    if let shared = screens["shared"], shared.target == deviceId { return shared }
    return nil
}

/// S4: "PC A:10000/20000" (the screen's bitrate / its own PC's, kbps)
func ratesText() -> String {
    #if REAL_CAPTURE
    if let engine {   // real mode: the engine's screens (main thread)
        return engine.bitrates().map { "\(nameOf($0.key)):\($0.value.screen / 1000)/\($0.value.ownPC / 1000)" }
            .sorted().joined(separator: ";")
    }
    #endif
    return screensQueue.sync {
        screens.values.map { "\(nameOf($0.target)):\($0.rates.bitrate / 1000)/\($0.ownerBps / 1000)" }.sorted().joined(separator: ";")
    }
}

func macScreenText() -> String {
    #if REAL_CAPTURE
    if let engine { return engine.screens.contains { $0.id == WatchPolicy.macScreenKey } ? "1" : "0" }
    #endif
    return screensQueue.sync { screens[WatchPolicy.macScreenKey] != nil ? "1" : "0" }
}

func screensText() -> String {
    #if REAL_CAPTURE
    if let engine {   // real mode: the engine's list (main thread)
        return engine.screens.map { "\($0.name)@\($0.width)x\($0.height):\($0.fps)" }.sorted().joined(separator: ";")
    }
    #endif
    return screensQueue.sync {
        screens.map { key, s in "\(nameOf(s.target))@\(s.width)x\(s.height):\(s.fps)" }.sorted().joined(separator: ";")
    }
}

/// S2: all screens share the encoder: the frame rate ScreenPlan allows, at most
/// what each one's PC asks for (screensQueue)
func recomputeFrameRates() {
    let budget = ScreenPlan.framesPerSecond(screens: screens.values.map { ($0.width, $0.height) }, maxFps: 120)
        ?? ScreenPlan.lowestFps
    for s in screens.values { s.setFrameRate(min(s.wantedFps, budget)) }
}

// Pointer drawn by the receiver (docs/SMOOTHNESS.md, step 1)
var pointerMonitor: PointerMonitor?
var pointerScript: DispatchSourceTimer?

/// RECEIVER_CAPS of a PC that shows a screen: its frame rate (step 7) and the pointer
func apply(_ caps: ReceiverCapsPayload, deviceId: String) {
    let flags = caps.flags
    if let s = screen(for: deviceId) {
        // Step 7: the frame rate the app would choose on High, with a 120 Hz
        // display and an encoder that keeps up
        s.wantedFps = FrameRate.choose(preset: .high, receiverRefreshHz: caps.refreshHz,
                                       displayRefreshHz: 120, encoderKeepsUp: true)
        recomputeFrameRates()
    }
    DispatchQueue.main.async {
        print("[Harness] RECEIVER_CAPS 0x\(String(flags, radix: 16)), screen \(caps.refreshHz) Hz ('\(nameOf(deviceId))')")
        pointerMonitor?.stop()
        pointerMonitor = nil
        pointerScript?.cancel()
        pointerScript = nil
        guard flags & ReceiverCapsPayload.localCursor != 0 else { return }

        // The real monitor: this Mac's pointer image and position
        let monitor = PointerMonitor(displayID: CGMainDisplayID(), streamWidth: width, echo: PointerEcho())
        monitor.onShape = { sender.sendCursorShape(deviceId: deviceId, $0) }
        monitor.onPosition = { sender.sendCursorPosition(deviceId: deviceId, $0) }
        monitor.start()
        pointerMonitor = monitor

        // Then a path the receiver can check: the arrow, 100 steps along the
        // diagonal at 120 Hz, then off to another display
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            guard pointerMonitor === monitor else { return }
            monitor.stop()
            pointerMonitor = nil
            if let arrow = PointerImage.render(.arrow, streamPixelsPerPoint: 1) { sender.sendCursorShape(deviceId: deviceId, arrow) }
            var step = 0
            let script = DispatchSource.makeTimerSource(queue: .main)
            script.schedule(deadline: .now(), repeating: .microseconds(8333))
            script.setEventHandler {
                if step < 100 {
                    let t = Float(step) / 99
                    sender.sendCursorPosition(deviceId: deviceId, CursorPositionPayload(x: t, y: t, flags: CursorPositionPayload.visible))
                } else {
                    sender.sendCursorPosition(deviceId: deviceId, CursorPositionPayload(x: 0, y: 0, flags: 0))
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

// What the engine does (ScreenCaptureEngine): a screen when a PC gets one,
// its video to it, its keyframes and bitrate (real mode: the engine itself)
if !realCapture {
sender.onScreenShow = { request in
    screensQueue.async {
        let multi = maxScreens > 1
        let key = multi ? request.deviceId : "shared"
        let size = multi ? ScreenPlan.size(pixelsWide: Int(request.caps?.pixelsWide ?? 0),
                                           pixelsHigh: Int(request.caps?.pixelsHigh ?? 0),
                                           scalePercent: Int(request.caps?.scalePercent ?? 0),
                                           fallback: (width, height))
                         : (width: width, height: height)
        // ROADMAP R12, as the engine: streamed at its PC's pixels (its screen Retina) where that costs
        // no frames (ScreenPlan.streamsSharp; synthetic screens stream 60 FPS), else one pixel a point
        let caps = request.caps
        let pc = multi && (caps?.pixelsWide ?? 0) > 0 && (caps?.pixelsHigh ?? 0) > 0
            ? ScreenSize(width: Int(caps?.pixelsWide ?? 0), height: Int(caps?.pixelsHigh ?? 0)) : nil
        let points = ScreenSize(width: size.width, height: size.height)
        let sharpSize = ScreenPlan.streamSize(points: points, pixels: ScreenPlan.plannedPixels(points: points, pc: pc, sharp: true),
                                              pc: pc, sharp: true)
        let lightSize = ScreenPlan.streamSize(points: points, pixels: points, pc: pc, sharp: false)
        let others = screens.filter { $0.key != key }.values.map { (width: $0.width, height: $0.height) }
        let sharp = ScreenPlan.streamsSharp(preset: .balanced, fps: 60, sharp: others + [(sharpSize.width, sharpSize.height)],
                                            light: others + [(lightSize.width, lightSize.height)])
        let stream = sharp ? sharpSize : lightSize
        let s: SyntheticScreen
        if let existing = screens[key], existing.width == stream.width, existing.height == stream.height {
            existing.target = request.deviceId
            s = existing
        } else {
            screens[key]?.stop()
            s = SyntheticScreen(target: request.deviceId, width: stream.width, height: stream.height)
            screens[key] = s
        }
        print("[Harness] screen for '\(request.name)': \(size.width)×\(size.height)"
              + (stream != points ? ", streamed at \(stream.width)×\(stream.height)" : "")
              + (request.ownScreenAware ? " (it said its size)" : ""))
        s.governor.reset()   // from the preset's start bitrate
        apply(request.caps ?? ReceiverCapsPayload(), deviceId: request.deviceId)
        sender.startStreaming(deviceId: request.deviceId, width: stream.width, height: stream.height,
                              fps: 60, bitrate: 15_000_000)
        s.encoder.forceKeyframe()
    }
}
sender.onScreenCaps = { deviceId, caps in screensQueue.async { apply(caps, deviceId: deviceId) } }
sender.onScreenPause = { deviceId in print("[Harness] '\(nameOf(deviceId))' lost its connection: its screen is kept") }
sender.onScreenRemove = { deviceId in
    screensQueue.async {
        guard let s = screens.removeValue(forKey: deviceId) else { return }
        print("[Harness] screen of '\(nameOf(deviceId))' removed")
        s.stop()
        recomputeFrameRates()
    }
}
sender.onKeyframeRequest = { key in screensQueue.async { screen(for: key)?.requestKeyframe() } }
sender.onQualityReport = { key, from, report in
    screensQueue.async {
        guard let s = screen(for: key), s.target == from else { return }   // watchers steer with RATE_FEEDBACK (S4)
        s.governor.onQualityReport(report)
    }
}
sender.onRateFeedback = { key, from, feedback in screensQueue.async { screen(for: key)?.rateFeedback(from: from, feedback) } }
// S4: who shows each screen; this Mac's own screen while a PC watches it
sender.onViewers = { key, ownerShows, watchers in
    screensQueue.async { screen(for: key)?.setViewers(ownerShows: ownerShows, watchers: watchers) }
}
sender.onMacScreen = { wanted in
    screensQueue.async {
        let key = WatchPolicy.macScreenKey
        if wanted {
            guard screens[key] == nil else { return }
            let s = SyntheticScreen(target: key, width: width, height: height)
            screens[key] = s
            recomputeFrameRates()
            print("[Harness] this Mac's screen streams (\(width)×\(height)): a PC watches it")
            sender.startStreaming(deviceId: key, width: width, height: height, fps: 60, bitrate: 15_000_000)
            s.encoder.forceKeyframe()
        } else if let s = screens.removeValue(forKey: key) {
            print("[Harness] this Mac's screen stops: nobody watches it")
            s.stop()
            recomputeFrameRates()
        }
    }
}
}

// S6: where each PC's second monitor is (RECEIVER_CAPS bytes 20–27), for the
// report; in real mode the engine places that screen beside the first as well
var placements: [String: String] = [:]   // screen key → "side/offset" (main queue)
func notePlacement(_ caps: ReceiverCapsPayload?, key: String) {
    guard let caps, caps.side != 0 else { return }
    DispatchQueue.main.async { placements[key] = "\(caps.side)/\(caps.offset)" }
}
let shownScreen = sender.onScreenShow
sender.onScreenShow = { request in
    notePlacement(request.caps, key: request.deviceId)
    shownScreen?(request)
}
let screenCaps = sender.onScreenCaps
sender.onScreenCaps = { key, caps in
    notePlacement(caps, key: key)
    screenCaps?(key, caps)
}
func placementsText() -> String {
    placements.map { "\(nameOf($0.key)):\($0.value)" }.sorted().joined(separator: ";")
}
/// Real mode: each screen's display as macOS arranged it ("PC A@0,0,1280x720")
/// The screen the Dock is on (real mode): by the Dock's own windows (as the window
/// server has them), else by the screen whose usable area leaves room for it
func dockText() -> String {
    #if REAL_CAPTURE
    guard let engine else { return "" }
    let windows = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []).compactMap {
        info -> CGRect? in
        guard (info[kCGWindowOwnerName as String] as? String) == "Dock", (info[kCGWindowLayer as String] as? Int) == 20,
              let dict = info[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: dict)
    }
    for s in engine.screens {
        guard let own = engine.displayForTests(s.id)?.own else { continue }
        let bounds = CGDisplayBounds(own)
        if windows.contains(where: { $0.intersection(bounds).width > bounds.width / 2 }) { return nameOf(s.id) }
    }
    for screen in NSScreen.screens {
        let f = screen.frame, v = screen.visibleFrame
        guard max(v.minY - f.minY, v.minX - f.minX, f.maxX - v.maxX) > 20,
              let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value else { continue }
        for s in engine.screens where engine.displayForTests(s.id)?.own == id { return nameOf(s.id) }
        return id == CGMainDisplayID() ? "mac" : "display \(id)"
    }
    return "none"
    #else
    return ""
    #endif
}

/// What this Mac's main display shows now (real mode): "desktop", or "full screen"
/// when an app is full screen there (macOS then keeps the Dock on it)
func macSpaceText() -> String {
    #if REAL_CAPTURE
    return DockPlace.showsFullScreen(CGMainDisplayID()) ? "full screen" : "desktop"
    #else
    return ""
    #endif
}

/// Where the pointer is, and the Dock's windows (real mode, for a test that fails)
func pointerText() -> String {
    #if REAL_CAPTURE
    let at = CGEvent(source: nil)?.location ?? .zero
    let docks = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []).compactMap {
        info -> String? in
        guard (info[kCGWindowOwnerName as String] as? String) == "Dock",
              let dict = info[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: dict)
        else { return nil }
        return "L\(info[kCGWindowLayer as String] as? Int ?? 0) \(Int(r.minX)),\(Int(r.minY)) \(Int(r.width))x\(Int(r.height))"
    }
    return "\(Int(at.x)),\(Int(at.y)); Dock windows: " + docks.joined(separator: " | ")
    #else
    return ""
    #endif
}

#if REAL_CAPTURE
/// This Mac's own display: the first online one that is not a PC's screen (in a mirror set the
/// main display may be a PC's screen)
func macDisplay() -> CGDirectDisplayID {
    var ids = [CGDirectDisplayID](repeating: 0, count: 32)
    var count: UInt32 = 0
    CGGetOnlineDisplayList(32, &ids, &count)
    let own = ids.prefix(Int(count)).filter { CGDisplayVendorNumber($0) != ScreenPlan.vendor }
    return own.first { CGDisplayIsBuiltin($0) != 0 } ?? own.first ?? CGMainDisplayID()
}
#endif

/// This Mac's mirror set (real mode): "PC A<PC A" optimized for PC A, "mac<PC A,PC B", "" none
func mirrorText() -> String {
    #if REAL_CAPTURE
    guard let engine else { return "" }
    let set = engine.mirrorForTests()
    guard !set.leader.isEmpty else { return "" }
    return (set.leader == MirrorPlan.mac ? "mac" : nameOf(set.leader)) + "<" + set.mirroring.map(nameOf).sorted().joined(separator: ",")
    #else
    return ""
    #endif
}

/// This Mac's display's resolution now (real mode)
func macSizeText() -> String {
    #if REAL_CAPTURE
    return VirtualDisplayManager.size(of: macDisplay()).map { "\($0.width)x\($0.height)" } ?? ""
    #else
    return ""
    #endif
}

/// This Mac's display's resolutions, as its screen's menu offers them (real mode)
func macSizesText() -> String {
    #if REAL_CAPTURE
    return MacDisplayModes.resolutions(of: macDisplay()).map { "\($0.width)x\($0.height)" }.joined(separator: ";")
    #else
    return ""
    #endif
}

/// Each screen's display and the one captured (real mode): "PC A:5>1" while 5 is mirrored to 1
func capturedText() -> String {
    #if REAL_CAPTURE
    guard let engine else { return "" }
    return engine.screens.compactMap { s in
        engine.displayForTests(s.id).map { "\(nameOf(s.id)):\($0.own)>\($0.captured)" }
    }.sorted().joined(separator: ";")
    #else
    return ""
    #endif
}

/// R12 (real mode): each PC's screen's mode now, "PC A:1536×864 Retina @ 60 Hz"
func screenModesText() -> String {
    #if REAL_CAPTURE
    guard let engine else { return "" }
    return engine.screens.compactMap { s in
        engine.displayForTests(s.id).flatMap { ids in
            CGDisplayCopyDisplayMode(ids.own).map { "\(nameOf(s.id)):\(DisplayModeChoice.Facts($0).text)" }
        }
    }.sorted().joined(separator: ";")
    #else
    return ""
    #endif
}

func displaysText() -> String {
    #if REAL_CAPTURE
    if let engine {
        return engine.displayBoundsForTests().map { key, b in
            "\(nameOf(key))@\(Int(b.minX)),\(Int(b.minY)),\(Int(b.width))x\(Int(b.height))"
        }.sorted().joined(separator: ";")
    }
    #endif
    return ""
}

#if REAL_CAPTURE
if let engine {
    Task { @MainActor in
        let started = await engine.startCapture()
        print("[Harness] real capture: " + (started ? "the app's engine shares this Mac (screen for each PC)"
                                                    : "NO SCREEN RECORDING PERMISSION — stopping"))
        if !started { exit(3) }
    }
    // What the window would list, once a second while it changes
    var lastScreens = ""
    Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
        let text = screensText()
        if text != lastScreens { lastScreens = text; print("[Harness] screens: \(text.isEmpty ? "none" : text)") }
    }
} else {
    sender.startListening()
}
#else
sender.startListening()
#endif

let metrics = ProcessMetrics()
_ = metrics.sample()
let statTimer = DispatchSource.makeTimerSource(queue: .main)
statTimer.schedule(deadline: .now() + 1, repeating: 1)
statTimer.setEventHandler {
    let u = metrics.sample()
    screensQueue.async {
        for s in screens.values {
            let es = s.encoder.currentStats()
            var p = SenderStatsPayload()
            p.captureFps100 = UInt32(s.fps * 100)
            p.encodeFps100 = UInt32(es.encodedFps * 100)
            p.cpuPercent100 = UInt32(u.cpuPercent * 100)
            p.memoryMB = UInt32(u.memoryMB)
            p.encoderKbps = UInt32(es.outputBitrateMbps * 1000)
            p.targetKbps = UInt32(es.targetBitrateMbps * 1000)
            p.flags = es.isHardwareAccelerated ? SenderStatsPayload.flagHardwareEncoder : 0
            p.pacingSpreadUs = UInt32(sender.pacingSpreadUs(deviceId: s.target))
            sender.sendSenderStats(deviceId: s.target, p)
        }
    }
}
statTimer.resume()

func encodedFrames() -> UInt64 {
    screensQueue.sync { screens.values.reduce(0) { $0 + $1.encoder.currentStats().encodedFrames } }
}

// Every 2 s: frames encoded and sent, state, and whether the network queue answers
let startedAt = CACurrentMediaTime()
let heartbeat = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
heartbeat.schedule(deadline: .now() + 2, repeating: 2)
heartbeat.setEventHandler {
    let answered = DispatchSemaphore(value: 0)
    sender.probeNetworkQueue { answered.signal() }
    let alive = answered.wait(timeout: .now() + 0.5) == .success
    print(String(format: "[Harness] t=%.0fs encoded %llu sent %llu, %@, network queue %@",
                 CACurrentMediaTime() - startedAt, encodedFrames(),
                 sender.statsSnapshot().framesSent, sender.state.displayText, alive ? "ok" : "NOT ANSWERING"))
}
heartbeat.resume()

DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
    let ns = sender.statsSnapshot()
    print("[Harness] done: encoded \(encodedFrames()), sent \(ns.framesSent) frames, "
          + "receiver RTT \(ns.receiverRttMs.map { String(format: "%.1f", $0) } ?? "-") ms")
    #if REAL_CAPTURE
    if let engine { engine.stopCapture() } else { sender.shutdown() }
    if let engine, let start = macStartSize, VirtualDisplayManager.size(of: macDisplay()) != start {
        engine.setMacResolution(start)   // a test that changed it and ended early
        print("[Harness] this Mac's resolution back at \(start.text)")
    }
    #else
    sender.shutdown()
    #endif
    exit(0)
}
if realCapture {
    // Real displays: macOS adds and removes a display in a transaction that
    // waits for every app's main run loop (SCREENS.md S1), so it must run
    NSApp.setActivationPolicy(.accessory)
    NSApp.run()
} else {
    dispatchMain()
}
