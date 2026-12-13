<p align="center"><img src="docs/images/logo.png" width="128" alt="External Display"></p>

# External Display — use a Windows laptop as a Mac display

A MacBook streams a **virtual second display** to a Windows laptop over Wi-Fi or Ethernet. The
Windows screen behaves like an extra monitor: move windows onto it, click and type on it, and
copy and paste between the two machines. Several laptops at once each get a screen of their own
([SCREENS.md](SCREENS.md)).

```
 MacBook                                         Windows laptop
 ┌──────────────────────────┐                    ┌──────────────────────────┐
 │ virtual display (macOS)  │                    │ full-screen receiver      │
 │ ScreenCaptureKit capture │   encrypted LAN    │ hardware H.264 decode     │
 │ VideoToolbox H.264 (HW)  │ ─── video (UDP) ──▶│ Direct3D 11, 1 frame queue│
 │ input / clipboard inject │ ◀── input, ──────  │ mouse, keyboard, clipboard│
 └──────────────────────────┘   clipboard (TCP)  └──────────────────────────┘
```

## Features

- A real virtual display: it appears in System Settings → Displays and can be arranged like a
  monitor.
- A screen for each PC: up to four PCs at once, each with a screen of its own at its own size;
  one of them uses the Mac's mouse and keyboard, the others watch, and **F9** on one of them asks
  for the mouse and keyboard. A PC the Mac allows may watch another PC's screen or the Mac's own
  (**F6**), and the PC whose screen it watches is told. The Mac's window lists every screen with
  its numbers and actions (move the front window there, give its PC the mouse and keyboard, stop
  it), the menu bar sends the front window to a PC's screen, and the Mac stays awake while PCs are
  connected. A PC with two monitors shows a second screen on its other monitor (**F10**), beside
  the first on the Mac as on the PC. Or one PC at a time, as before.
- Extend or Mirror: each PC one more screen, or every PC the same as the Mac's screen, mirrored
  the way macOS mirrors, with *Optimize for* (this Mac, or the PC) in the app and in System
  Settings → Displays. Each PC's screen offers several resolutions, also while mirrored, and the
  picture follows what System Settings does.
- Connect like to a Wi-Fi network: pick the Mac in the PC's list and type the password set on the
  Mac (a password-authenticated key exchange: it never crosses the network), or pair with a code.
  From other networks through Tailscale: the PC lists the Mac wherever it is.
- The Dock comes to a PC's screen, over full-screen apps too, when its pointer rests at the bottom
  (in full screen on the PC, also when Windows leaves its taskbar over the picture). The picture
  pauses for a moment while it comes: macOS moves the Dock to no screen that is being captured.
- Sharp text: a PC's screen is drawn as Retina and sent at the PC's own pixels, which it shows
  1:1, the way macOS's scaled resolutions look on a Mac's built-in display (a 1920×1080 PC at
  125 %: 1536×864 points, 1920×1080 pixels), at every resolution its menu offers. It applies
  where it costs no frames, and Settings → Picture → *Sharp text* turns it off. The PC draws the
  Mac's pointer as large as macOS draws it (Accessibility's size, a shaken pointer).
  The numbers: [docs/PERFORMANCE.md](docs/PERFORMANCE.md#sharp-text-roadmap-r12).
- Hardware encoding (VideoToolbox, low-latency mode) and hardware decoding (Media Foundation
  through Direct3D 11). Frames stay on the GPU, with a software fallback.
- Event-driven rendering with a single queued frame: nothing is drawn when nothing changed.
- A bitrate that follows the network: it drops as soon as packets start to queue on the way,
  before any are lost, and rises again when the queue is gone. The quality preset (Battery
  Saver / Balanced / High) sets how high it goes.
- Lost packets are rebuilt on the PC from parity packets, so a single lost packet causes no
  freeze.
- 120 FPS to a PC screen at 120 Hz or more (High preset, where the Mac's encoder keeps up at the
  display's size).
- Mouse, keyboard and clipboard (text) forwarding. Windows draws the Mac's pointer itself, so
  the mouse feels local: no video round trip ([docs/SMOOTHNESS.md](docs/SMOOTHNESS.md)).
- Automatic discovery (Bonjour/mDNS), automatic reconnection and recovery after sleep.
- Several PCs: a PC that shows the display is never pushed out by another connection. A second
  PC waits and takes the display when you press Enter there; the Mac shows a notice with
  *Move back*.
- **Security:** pairing with a verification code, only after you click *Pair a new PC…* on the
  Mac, and every message encrypted (ECDH P-256, AES-256-GCM). What each PC may do is set per PC
  on the Mac. Each side keeps a short record of security events. What an attacker on the network
  can do at most, row by row, each one tested: [docs/SECURITY.md](docs/SECURITY.md).
- Diagnostics overlay (F2) with real measurements: latency per stage, FPS, jitter, losses,
  CPU/GPU. A benchmark mode writes CSV files.
- Structured logs on both sides.

## Download and install

No Xcode or Visual Studio needed. From the
[latest release](https://github.com/alifalahad/External-Display-Mac--Windows-/releases/latest),
download:

| For | File |
|---|---|
| the Mac: macOS 13 or newer, Apple Silicon or Intel | `ExternalDisplay-<version>.dmg` |
| the PC: Windows 10 or 11, 64-bit | `ExternalDisplayReceiver-<version>-win64.zip` |

Both machines must be on the same network, and not a guest Wi-Fi.

**Mac**
1. Open the `.dmg` and drag **External Display** onto **Applications**.
2. Open it. The first time, macOS blocks it, because the app is not signed by a registered
   Apple developer. Click **Done**, then go to System Settings → Privacy & Security and click
   **Open Anyway**.
3. Allow **Screen Recording**, **Accessibility** and **Local Network** when asked. After
   allowing Screen Recording, quit and reopen the app.
4. Click **Start**. Each PC that connects gets a screen of its own.

**Windows**
1. Run **ExternalDisplay-…-Setup.exe** (or unzip the **.zip**, somewhere of your own, not Program
   Files). If Windows says "Windows protected your PC", click **More info** → **Run anyway**.
2. Open **External Display** from the Start menu.
   - When the firewall asks, allow it on **Private networks**.
   - The PC finds the Mac by itself. On networks that block that (guest Wi-Fi, offices), press
     **A** and type the address the Mac app shows while it waits for PCs.

Then pair the two machines (below). Step by step, and what to do when something does not work:
[docs/INSTALL.md](docs/INSTALL.md).

## Build it yourself

**Mac** (macOS 13+, Apple silicon recommended):
1. Open `mac-sender/Package.swift` in Xcode and run.
2. Allow **Screen Recording** when asked. Also allow **Accessibility**, so the PC can control
   the mouse and keyboard.
3. Click **Start**.

**Windows** (10/11, x64):
```bat
cd windows-receiver
cmake -B build
cmake --build build --config Release
.\build\ExternalDisplayReceiver.exe
```
To make the two downloads for other people: [docs/BUILD.md](docs/BUILD.md#packages-for-others).

## Pair and use

The receiver finds the Mac on its own. One Mac: it connects. Several: they are listed, the one
used last first; choose with ↑ ↓ and Enter, a click or its number. The Mac used last connects
by itself after 3 seconds unless you press a key. **F6** comes back to the list at any time.

**The first time, pair the two machines:**
1. The Mac shows a 6-digit code.
2. Type it on Windows.
3. Click **Pair** on the Mac.

From then on they connect without asking. The PC remembers every Mac it paired with: switching
with F6 needs no code. The list says "paired" or "new", and **Delete** forgets a paired Mac.

**What each PC may do.** In the Mac app, **Paired PCs…** lists every PC with its own settings:
mouse and keyboard (F9 takes them, F9 asks you first, or never: it only watches), clipboard,
whether it may watch other screens, connect on its own or ask you each time,
ask before it takes the display. **Forget…** disconnects it at once. When a PC connects, the Mac
tells you which one and what it may do. On the PC, **F8** lists the paired Macs; forgetting one
tells that Mac too. Who paired, connected, was refused or forgotten: the Mac's 🔍 → **Show
Security Events**, and `security.log` next to the receiver.

**Another PC.** Click **Pair a new PC…** in the Mac app first: a new PC may pair for 2 minutes
after that click (the first PC does not need it). At any other time a stranger's PC gets no
pairing request on your Mac, only a quiet line saying it tried.
If a Mac no longer accepts the PC, the PC asks before pairing again; it never forgets a Mac by
itself.

**Names.** Each side shows the other under a name you can choose, the computer's name until then.
On the Mac: Settings (⌘,), "Name shown on PCs". On the PC, press
**F7** ("Name shown on Macs"). Two Macs with the same name are told apart by a short tag, and a
renamed Mac stays the one used last.

**Several PCs.** Each gets a screen of its own (up to four); one uses the mouse and keyboard at a
time, the others watch, and F9 asks for them. With *One PC at a time* instead, the others wait:
"… is showing on ‘Office PC’. Press Enter to move the display here." **Enter** moves the picture.
The first PC then offers **Enter** to bring it back, and the Mac shows a notice with *Move back*.

Controls on Windows: **Esc** quit (asks first) · **F6** this Mac's screens (if it lets this PC watch), then
another Mac · **F7** name of this PC ·
**F9** ask for the Mac's mouse & keyboard · **F10** a second screen on the second monitor ·
**F11** full screen / window · **F2** diagnostics ·
**F3** mouse & keyboard to the Mac ·
**F4** pointer drawn on the PC / in the video · **F5** present at once / on the refresh.

## Documentation

| | |
|---|---|
| [docs/BUILD.md](docs/BUILD.md) | Prerequisites, building, running, command-line options |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | Components, data flow, threads, design decisions |
| [docs/PROTOCOL.md](docs/PROTOCOL.md) | Wire format, messages, handshake, encryption |
| [docs/SECURITY.md](docs/SECURITY.md) | Threat model, pairing, encryption, limitations |
| [docs/PERFORMANCE.md](docs/PERFORMANCE.md) | What is measured, benchmarks, results |
| [DEVICES.md](DEVICES.md) | Several Macs and PCs — choosing, pairing, who may connect. Steps D1–D9, all done here |
| [ROADMAP.md](ROADMAP.md) | Next: steps R1–R23, to give one at a time (`Start R1`) |
| [SCREENS.md](SCREENS.md) | One Mac, a screen for every PC: steps S1–S7 (`Start S1`); why not a separate Mac desktop for each person |
| [docs/SMOOTHNESS.md](docs/SMOOTHNESS.md) | Roadmap to lower latency: the steps, their status, how each is checked |
| [docs/INSTALL.md](docs/INSTALL.md) | Install and first start for people who only use the app (the .dmg and the .zip) |
| [docs/NETWORK.md](docs/NETWORK.md) | Wi-Fi and network setup for the smoothest picture (AWDL on the Mac, power saving on the PC) |
| [docs/TESTING.md](docs/TESTING.md) | Unit, integration and stress tests |
| [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md) | Symptoms, causes, fixes, where the logs are |

## Status and limitations

- A screen for each PC, up to four ([SCREENS.md](SCREENS.md) S2), but one Mac desktop: one PC at a
  time uses the mouse and keyboard, the others watch; F9 moves them (S3); a PC may watch another
  screen when the Mac allows it (S4); the Mac's window is the hub for all of them (S5); a PC with
  two monitors may show two screens, F10 (S6). A separate Mac desktop for each person is not
  possible
  ([why](SCREENS.md#what-this-file-does-not-do-a-separate-mac-for-each-person)).
- All screens share the Mac's video encoder: more screens can mean fewer frames a second each
  (measured on an M2: [PERFORMANCE.md](docs/PERFORMANCE.md#several-screens-at-once-screensmd-s1)).
- The Mac's name and ID are visible to everyone on the network while it listens. There is no
  "hide this Mac" ([why](docs/SECURITY.md#names-on-the-network-devicesmd-d9)).
- Text clipboard only; no images or files yet.
- The virtual display uses `CGVirtualDisplay`, a private macOS API: there is no public API for
  virtual displays (see [ARCHITECTURE.md](docs/ARCHITECTURE.md#virtual-display)).
- No audio.
- The downloads are not signed by a registered developer yet: macOS and Windows each ask once
  before the first start (see Download and install).
- Performance targets: measured results are in [docs/PERFORMANCE.md](docs/PERFORMANCE.md).
  Numbers that have not been measured are not claimed.
