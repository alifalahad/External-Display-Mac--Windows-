# Architecture

## Overview

```
MAC (Swift)                                             WINDOWS (C++)
───────────────────────────────────────────────         ───────────────────────────────────────────────
ScreenCaptureEngine     a ScreenStream for each PC that shows a screen (SCREENS.md S2):
ScreenStream            VirtualDisplayManager (CGVirtualDisplay, one per PC) or the Mac's own
                        display; ScreenCaptureKit, NV12 IOSurface, 30–120 FPS
        │ CVPixelBuffer (stays on the GPU)
VideoEncoder            VideoToolbox H.264, low-latency RC
        │ AVCC → Annex B (H264Converter) + timing prefix
StreamSender            packetize · AES-GCM · UDP ────────▶ StreamReceiver   UDP thread: decrypt, replay check,
                        control · handshake · TCP ◀──────▶                   reassemble; TCP thread: handshake
        ▲                                                       │ H.264 access units (bounded queue)
InputInjector     ◀── input events ───────────────────── InputCapture     window messages → normalized 0…1
ClipboardSync     ◀── clipboard text ─────────────────▶  ClipboardSync    clipboard listener window
PairingManager    keys at rest (0600 file)               PairingManager   keys at rest (DPAPI)
BitrateGovernor   bitrate follows the delay ◀─────────── DelayMonitor     queuing delay (RATE_FEEDBACK, 100 ms)
                  (loss/RTT tiers for older PCs) ◀────── quality reports (loss, RTT, latency)
                                                         H264Decoder      Media Foundation, D3D11 (DXVA)
                                                                │ NV12 texture (GPU → GPU copy)
                                                         D3D11Renderer    NV12→RGB shader, letterbox,
                                                                          waitable swap chain (1 frame)
                                                         ReceiverApp      phases, status card, metrics
```

## Components

**Mac** (`mac-sender/ExternalDisplay/`)

| Folder | Responsibility |
|---|---|
| `Capture/` | `ScreenCaptureEngine`: sharing on and off, a `ScreenStream` for each PC that gets a screen (SCREENS.md S2), the frame rates the shared encoder allows, preview, quality presets, diagnostics tick. `ScreenStream`: one screen's display, capture, encoder, bitrate governor, keyframes, pointer monitor and input mapping, and its recovery |
| `Display/` | `VirtualDisplayManager`: creates and removes one virtual monitor (since S2 one per PC, each with its identity); `ScreenPlan` (S2): a PC's screen size, its identity, and the frame rate when screens share the encoder; `WindowRescuer` (S2): the windows of a screen that goes, moved to the Mac's main screen; `WindowMover` (S5: the front window to a PC's screen) |
| `Encoder/` | `VideoEncoder` (VideoToolbox), `H264Converter`, `FrameRate` and `EncoderLoad` (60 or 120 FPS, and whether the encoder keeps up), `DelayRateController` and `BitrateGovernor` (bitrate from the PC's delay reports), `ViewerRates` and `KeyframePacer` (S4: one screen shown on several PCs: the slowest within limits, merged keyframes), `AdaptiveQuality` (loss/RTT tiers), `QualityPreset`, `EncoderConfig` |
| `Network/` | `Protocol` (wire format, handshake extensions, names; `MessageRules`: what may cross before the proof, D9), `LocalAddresses` (what a PC can type: D7), `ListeningPort` (the TCP port: the next free one when another program holds the usual one, and which program: D8), `StreamSender` (listener and Bonjour TXT record; one handshake, session and heartbeat per connection; the PC that shows the display, moving it, and keeping it for a PC that lost its connection: D8; "not this Mac" to a PC looking for another; S2: the PCs that show a screen, each with its own video channel, the ones that wait; S3: the PC that controls the Mac, F9 and the Mac's answer, its notice and Give back; S4: the screens each PC may watch, what each one shows, its owner told; encryption, video packets, every screen's frames to every PC that shows it), `ControlPolicy` (S3: what F9 does, when control is free, who has it when the screens change), `WatchPolicy` (S4: which screens a PC may watch, a watch request's answer, the slowest watcher within limits), `ConnectionPolicy` (who may take the Mac's time, and what a proven PC gets: D4, D8; at most 1,024 addresses remembered: D9), `FrameParity` (parity packets, pacing) |
| `Security/` | `SecureChannel` (key agreement, AES-GCM), `PairingManager` (pairings, approval, what each PC may do: `DevicePermissions`, D6), `PairingWindow` (when an unknown PC may pair, and the queue of new PCs: D5), `MacIdentity` (this Mac's ID and chosen name) |
| `Input/`, `Clipboard/` | Injecting Windows input with CGEvent (`InputInjector`, one per screen: since S3 it lets go of the keys and buttons a PC still holds when control moves; since S4 the PC in control reaches the screen it shows); `ControlHandover` (S3): the pointer to the middle of the screen of the PC that gets control, the keyboard focus to the front window there (Accessibility); `PointerMonitor`; pasteboard sync |
| `Performance/` | Clock, rolling statistics, process CPU and memory |
| `App/`, `UI/` | Logging (`RotatingFile`: 5 MB, then `.1`, also while running: D9), `SecurityLog` (the short record of security events: D9), `AppInstance` (a second copy's folder, port and log), `SingleInstance` (one copy per data folder: a second start shows the first one's window, D8), `ConnectionNotifier` (a PC connected: D6), `KeepAwake` (S5: the power assertions while PCs are connected and show screens); SwiftUI views (`PairedPCsView`: every PC and its permissions, D6; `ScreensMenu`: the menu bar's and the Screens menu's "Move the front window to …", S5) |

**Windows** (`windows-receiver/src/`)

| Folder | Responsibility |
|---|---|
| `App/` | `ReceiverApp` (main loop, phases; a remembered Mac that does not answer: the next paired one, D8; F9 asks for the Mac's mouse and keyboard, S3; F6's list of the Mac's screens and the notices about watching, S4; F10's second screen on the second monitor, a second `ReceiverApp` run by the first, S6), `MonitorLayout` (S6: which monitor, where it is, when the second screen opens), `MacFinder` and `MacChooser` (the list of Macs; those that answer on this network first: D8), `MacAddress` (typed addresses, the PC's networks first, remembered addresses: D7), `NetworkInfo` (adapters, network profile, firewall rule: D7), `SingleInstance` (one receiver per Windows session: D8), `Options`, `Settings` (`receiver-settings.txt`), `StatusText`, `Window`, `Log` (5 MB, then `.1`, also while running: D9), `SecurityLog` (`security.log`, the short record of security events: D9), `CrashHandler` |
| `Network/` | `Protocol.h` (with `AllowedBeforeProof` / `PlaintextAllowed`: D9), `StreamReceiver` (TCP/UDP, handshake, decryption, clock sync, where the display is while this PC waits and taking it: D4; the Mac it looks for, addresses where another Mac answers skipped, DISCONNECT when its user ends the session: D8; who has the mouse and keyboard, S3; the screens it may watch, what it shows, who watches it, S4), `UdpPort` (the video port, exclusive, the next free one when another program holds it: D8), `HandshakeExtension` (who the Mac is: records after HELLO and KEY_EXCHANGE, names, IDs), `FrameAssembler` (reassembly, parity repair), `DelayMonitor` (queuing delay on the way), `NetworkSimulator` (test loss and narrow links) |
| `Security/` | `Crypto` (CNG wrappers, DPAPI), `SecureChannel` (key schedule, session ciphers), `ReplayWindow`, `PairingManager` (`pairings.dat`: every paired Mac, sealed with DPAPI; the device IDs), `PairingStore` (its records and versioned text, the update from `pairing.dat`), `PairingPolicy` (which key after KEY_EXCHANGE, when to ask), `PairingRecord` (the old one-pairing text) |
| `Decoder/` | `H264Decoder` (Media Foundation; D3D11 hardware or software) |
| `Renderer/` | `D3D11Renderer` (swap chain, NV12 shader, status card, overlay, frame statistics) |
| `Input/`, `Clipboard/`, `Discovery/`, `UI/` | Input capture and mapping, clipboard, mDNS (`MdnsMessage` reads answers, `ServiceTable` keeps the Macs that answer and their TXT records, at most 64 (D9), `ServiceDiscovery` the socket), the code and PC-name dialogs |
| `Performance/` | Pipeline metrics, clock sync, benchmark recorder, system monitor |

## Threads and queues

Every queue is bounded. When a stage falls behind, the **oldest** work is dropped: a fresh frame
matters more than a complete history.

| Where | Thread / queue | Work | Bound / drop rule |
|---|---|---|---|
| Mac | ScreenCaptureKit sample queue (one per screen, S2) | frame arrives, submit to that screen's VideoToolbox session | SCK `queueDepth` 3 |
| Mac | VideoToolbox callback | AVCC → Annex B | encoder's own (real-time mode) |
| Mac | `networkQueue` (serial) | packetize, encrypt, send; control messages; every connection's handshake; once a second: pings and the deadlines of unproven connections (D4) | sends immediately, no app queue; at most 8 unproven connections |
| Mac | main | SwiftUI, 1 Hz diagnostics, clipboard poll | — |
| Windows | UDP thread | receive, authenticate, de-duplicate, reassemble; measure the queuing delay, send RATE_FEEDBACK every 100 ms | incomplete frames dropped 10 frames later |
| Windows | network thread | TCP control, handshake, reconnection | — |
| Windows | UI thread | messages, decode, render, metrics (S6: of both screens, one after the other) | input queue 4 frames (trimmed to the newest keyframe); newest decoded picture wins; 1 frame in the swap chain |
| Windows | SystemMonitor thread | CPU / RAM / GPU counters, 1 Hz | — |
| Windows | mDNS thread (only while the list of Macs is open, and while the network thread looks for a Mac's new address) | asks every 3 s, reads every answer | a Mac silent for 10 s leaves the list |

The Windows UI thread sleeps in `MsgWaitForMultipleObjectsEx`. It wakes for:
- a frame arriving (an event set by the network thread; with a second screen, either screen's);
- window input;
- a timer (overlay updates at 4 Hz, statistics at 1 Hz).

It renders only when the picture, the overlay or the status card changed.

## Video path and latency

1. **Capture:** ScreenCaptureKit delivers only changed frames, as IOSurface-backed buffers in
   full-range NV12 (BT.709), the encoder's input format. `displayTime` is when the frame was
   on screen. At 120 FPS when the preset, the PC's screen, the display and the encoder allow it
   (`FrameRate`, [SMOOTHNESS.md](SMOOTHNESS.md) step 7), else 60 (30 for Battery Saver).
2. **Encode:** VideoToolbox H.264 in hardware, *low-latency rate control*, Constrained High, no
   B-frames. Keyframes only on request, plus one a minute as a safety net
   ([SMOOTHNESS.md](SMOOTHNESS.md), step 2). The bitrate follows the PC's reports of how long
   packets wait on the way (step 6).
3. **Send:** Annex B plus a 40-byte timing prefix. The frame is cut into fragments of up to
   1,340 bytes, plus about one parity packet per 10 fragments. Each datagram is encrypted with
   AES-256-GCM. A frame's datagrams leave paced, in bursts of 8 over about 1 ms.
4. **Receive:** authenticate, check for replays, reassemble, rebuilding a lost fragment from
   parity (`FrameAssembler`), then queue for decoding.
5. **Decode:** the Media Foundation H.264 decoder on the renderer's D3D11 device (DXVA).
   Pictures stay in GPU memory and are copied GPU→GPU into the texture the shader samples.
   In front of it, the keyframe gate holds frames that follow a missing one until a keyframe
   arrives. The shader converts YCbCr to RGB with the range and matrix the stream's SPS states.
6. **Present:** wait for the swap chain's frame slot (maximum frame latency 1), decode whatever
   arrived meanwhile, draw the newest picture, then present on the next refresh (or at once with
   F5, where the driver allows tearing). The receiver is per-monitor DPI-aware, so the swap chain
   has the screen's real pixels.

Every frame carries timestamps through all of these steps, and the receiver syncs its clock with
the Mac's. That is how the overlay and the benchmark measure each stage
([PERFORMANCE.md](PERFORMANCE.md)).

## Design decisions

**TCP + UDP with our own framing (rather than WebRTC, QUIC or one TCP stream).**
- Video goes over UDP: a lost packet costs a short freeze until the requested keyframe (about
  one round trip), while TCP would stall every following frame (head-of-line blocking).
- Control messages go over TCP: they must arrive and stay in order.
- QUIC (Network.framework on the Mac, MsQuic on Windows) would add a dependency on Windows and
  a second congestion controller on top of our adaptive bitrate.
- WebRTC is far larger than the problem.
- Recovery on UDP:
  - Lost packets show up as gaps in the per-packet sequence, and the network thread asks for a
    keyframe at once (at most every 0.5 s).
  - The keyframe gate in front of the decoder checks the Mac's frame numbers. That covers frames
    lost entirely, incomplete ones, and ones trimmed from the decode queue. After a gap it holds
    the picture (at most 300 ms) and asks every 250 ms until a keyframe arrives.

**The Mac listens; Windows discovers and connects.**
- The Mac app advertises `_externaldisplay._tcp` with Bonjour; the receiver browses with its own
  minimal mDNS client (no Bonjour SDK needed on Windows). It reads every record of every answer
  and drops a Mac at its goodbye or after 10 s of silence ([DEVICES.md](../DEVICES.md) D1).
- Several Macs: the PC lists them (`MacChooser`: the one used last first, then by name) and
  connects by itself only when that is clear: one Mac, or the last-used one after a 3 s
  countdown. F6 ends a session and brings the list back.
- The master prompt sketched the reverse (the Mac discovering Windows). This direction means the
  PC never runs a server and needs no inbound firewall rule for discovery. The Mac already has
  to approve every new receiver anyway.

**Security from standard primitives.**
- ECDH P-256 + HKDF + AES-256-GCM, with a hash commitment and a verification code, modelled on
  ZRTP and Bluetooth numeric comparison.
- TLS/DTLS was considered: Windows SChannel has no PSK mode, DTLS needs certificate handling on
  both sides, and the pairing UX would still need a code. Noise needs a third-party library on
  both platforms.
- Reasoning and limitations: [SECURITY.md](SECURITY.md).

**Hardware first, software fallbacks.**
- Every hardware path has a fallback that keeps the display working, and the fallback is logged
  and shown:
  - hardware encoder, then the normal encoder;
  - hardware decoder, then software decode;
  - full renderer, then compatible, then WARP.

**Event-driven, power-aware.**
- The Mac preview is off while streaming, and App Nap is blocked during capture.
- The Windows loop sleeps until there is work; a static screen costs almost nothing.
- Battery Saver halves the frame rate.

## Virtual display

macOS has no public API to create a display. `CGVirtualDisplay`, a private CoreGraphics class,
is reached at runtime with `NSClassFromString`. The display appears
in System Settings → Displays and can be arranged like any monitor.

What SCREENS.md S1 measured, and `VirtualDisplayManager` follows since S2:
- The display goes only when its object is freed; there is no method to remove it. The objects
  are made with balanced references inside an autorelease pool (the private classes hand out
  autoreleased references). Before S2 one reference too many kept every display until the app
  quit.
- macOS refuses two displays with the same vendor, product and serial number, and keeps a
  display's place by them. Each PC's screen has a serial number from the PC's device ID
  (`ScreenPlan.serial`), so it comes back where it was.
- macOS adds and removes displays in a transaction that waits for every app's main thread: the
  app never blocks it while a display comes or goes (`whenActive` calls back instead).
- A new display starts at its highest refresh rate; it is switched to the one asked for once
  macOS lists it.
- Windows on a display that goes end up on a Space that is not showing: `WindowRescuer` moves them
  to the Mac's main screen first (Accessibility).

Risk: a macOS update can change or remove the class. `VirtualDisplayManager` checks for every
class and selector before using it, and reports a clear error instead of crashing. Capturing a
physical display (mirroring) still works without it.

The public alternative is a DriverKit display driver. That needs a system extension, entitlements
and notarization, which is out of scope for this project.

## Control (SCREENS.md S3)

One PC controls the Mac (mouse, keyboard, clipboard); the others watch their screens. Control is
`StreamSender`'s own state, by device: it is no longer "the first screen". `ControlPolicy` decides,
`StreamSender` applies it on its network queue and tells each PC (CONTROL_STATE; DISPLAY_STATE 7
and PERMISSIONS for older PCs). When control moves, `onControlMoved` reaches the engine on the
network queue: the old PC's `InputInjector` lets go at once, before the new PC's first event; then
on the main thread `ControlHandover` moves the pointer, and off it (an app that does not answer
could take up to a second) gives the focus to the front window on the new PC's screen. Measured
here with `tools/screens-bench.sh control`.

## Watching (SCREENS.md S4)

A PC the Mac lets watch may show another PC's screen, or the Mac's own, instead of its own.
Nothing new is captured or encoded for it: each screen keeps its one `ScreenStream`, and
`StreamSender.sendVideoFrame` sends every frame to each PC that shows that screen, over that PC's
own channel, numbered and encrypted for it. When a PC switches, its channel gets START_STREAM with
the other screen's size and then that screen's frames from its next keyframe (`needsKeyframe`).
Everything the PC sends back counts for the screen it shows: keyframe requests, rate reports, and
the input of the PC in control (`onInputEvent` gets the screen's key). The Mac's own screen is a
`ScreenStream` like the others (key "mac", `onMacScreen`), made while somebody watches it.

Each `ScreenStream` keeps `ViewerRates`: its own PC's bitrate from its governor (as before), and a
delay controller per watcher fed by that watcher's RATE_FEEDBACK. The encoder gets the slowest,
never below half of its own PC's (`WatchPolicy.bitrate`); a watcher below that for 5 s is reported
to the sender, which sends that PC back to its own screen ("too slow"). Keyframes go through a
`KeyframePacer`: at most one per 300 ms while several PCs show the screen, and a request in between
is served at the end of the 300 ms, not dropped.

## The hub (SCREENS.md S5)

The Mac's window lists every screen (`ScreenCaptureEngine.screens`) with its encoder's numbers and
its PC's (`StreamSender.receiverNumbers`, from each PC's QUALITY_REPORT), who controls, who
watches, and the encoder's load (`ScreenPlan.load`: every screen at its frame rate against the
measured budget). Its actions go to the sender (`stopScreen`, `giveControl`, `stopWatchers`) or
stay on the Mac: `WindowMover` sends the front window of the app you work in to a screen through
the Accessibility API — in the middle of the screen's usable area, made smaller first if it does
not fit. Clicking this app's window or its Screens menu makes this app the front one, so
`WindowMover` keeps track of the app that was in front before; the menu bar's External Display
menu (`ScreensMenu`) never changes the front app.

`KeepAwake` holds an IOKit assertion against idle system sleep while a PC is connected (or its
screen is kept for it), and one against idle display sleep while a PC shows a screen: measured
with `tools/screens-bench.sh sleep`, the PCs' screens get no frames while this Mac's display
sleeps, and ScreenCaptureKit stops every capture then ("no capture source"). Should the displays
sleep anyway (the lock key, a hot corner, a closed lid), `ScreenCaptureEngine` keeps each screen
and its windows and starts its capture again when the displays wake (`ScreenStream.resumeCapture`);
before S5 it made each screen again, which failed while the displays slept and gave the screen up
after five tries. A capture stopped while the displays are awake (seen when another PC's screen is
removed) starts again after 0.25 s on the same display; only a screen whose display is gone is
made again.

## Two monitors on one PC (SCREENS.md S6)

F10 on the PC opens a second screen of the Mac on the PC's other monitor. On the PC it is a second
`ReceiverApp` with a `Window` of its own on that monitor (`Window::Role::SecondScreen`: it does
not end the message loop when closed, and has its own window class so a second start still finds
the first window), its own renderer, decoder, `StreamReceiver` (HELLO record "monitor 1",
RECEIVER_CAPS with where that monitor is) and `InputCapture`. The first `ReceiverApp` owns it and
runs it inside its loop: one UI thread pumps both windows' messages and waits on both wake events.
It shares the first's pairing records, never pairs, never chooses a Mac, and carries no
clipboard. `MonitorLayout` picks the monitor (the one sharing the longest edge with the first
window's) and where it is, and decides when the second screen opens and closes: only on proven
facts (the F10 setting, a second monitor, a session whose proven KEY_EXCHANGE said the Mac takes
it, the PC's screen shown), so the first connection connecting again does not close it. F3 on
either window applies to both (one mouse and keyboard). The second screen's log lines say `/2`.

On the Mac the second connection is a `Peer` like any other, with `monitor = 1`; its screen key is
the device ID with "#2" (`ScreenKey`), which is what `ScreenCaptureEngine`, `ConnectionPolicy`,
`ViewerRates`, the pacers and the kept screens use. Rights, control and pairing stay per device.
Each screen has its `InputInjector`, mapping input to its own display; the two of one PC share a
`HeldInput` (buttons, keys, last position), so a drag that starts on one screen and ends on the
other stays a drag, and control moving lets go of everything wherever it is. The engine places the
second display beside the first (`ScreenPlan.pairOrigins`, `CGConfigureDisplayOrigin`); when
another display is in that spot, the two move together past the other displays.

## Reliability (SCREENS.md S7)

The network queue sends every PC's video, so nothing slow may run on it. The long run (`s7-soak`)
found a disk write there: each connection's "last connected" (and a renamed PC's name) went to the
pairings file on the network queue, and a PC connecting again and again held up the others' video
for 40–70 ms. Those writes now go to a serial queue of their own (`pairingSaves`). The security
record already wrote on its own queue.
