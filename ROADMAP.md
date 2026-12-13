# Roadmap — making External Display better

The first master prompt (phases 0–20) built the app, and [docs/SMOOTHNESS.md](docs/SMOOTHNESS.md)
(steps 1–8) made it fast. This file lists what comes next, as steps to give one at a time:

```text
Start R1
```

Each step below says why it matters, what to build, how we know it is done, what you test,
and what it needs from you (accounts, devices, money). The steps are in the order I recommend.
Steps marked *optional* can be skipped without blocking the others.

**Before these steps: [DEVICES.md](DEVICES.md)** (D1–D9). It fixes choosing between several
Macs, pairing with several devices, and who may connect.

---

## Rules for every step

1. Inspect the code first; keep what works; change only what the step needs.
2. Verify that every macOS and Windows API used really exists on the minimum versions (macOS 13,
   Windows 10). Research steps report the options and measurements before any code.
3. No new third-party libraries or tools without asking first. Apple and Microsoft SDKs are fine.
4. The protocol stays compatible: new messages and fields are negotiated (RECEIVER_CAPS), and
   older apps ignore what they don't know ([docs/PROTOCOL.md](docs/PROTOCOL.md#versioning)).
5. Tests: the Mac XCTests, the Windows suites (eleven since DEVICES.md D9; x64 and x86), and the loopback test
   (`tests/integration/run-loopback.sh`) must pass; new behaviour gets new tests.
6. Docs are updated in the same step (README, the matching file in `docs/`, this file's status).
7. At the end of each step: stop and explain what changed, the results, and what was not
   verified. Give the commands: `git add` / `git commit` / `git push` (I never commit, push
   or add co-author lines), the Mac rebuild, and the Windows build
   (`cmake --build build --config Release`). Add a checklist for testing on the real machines.
8. Wait for your test results before the next step. When something fails, debug that failure
   instead of rewriting.

**What to send with a step's results:** the `bench-*-summary.txt` files, `receiver.log` (next to
the .exe), the Mac's `sender.log` (menu 🔍 → Show Log), and what you saw.

---

## Overview

| # | Step | Why it matters | Effort | Needs from you |
|---|---|---|---|---|
| **A — Prove it on real machines** | | | | |
| R1 | Real-hardware check and tuning | every gain so far is measured only in tests | M | both laptops, an hour of testing |
| **B — Easy to share, install and update** | | | | |
| R2 | Automatic builds and releases (GitHub Actions) | the .dmg and .zip appear on GitHub by themselves | M | GitHub Actions on (free for public repos) |
| R3 | App icon, name and version info | looks like a real app in Finder, the Dock, the taskbar | S | an icon idea (or I draw a simple one) |
| R4 | Windows: data in the user's folder, and an installer | installs like other apps; can live in Program Files | M | OK to use Inno Setup (free) |
| R5 | Signing and notarization *(optional)* | no "Open Anyway" and no SmartScreen warning | M | Apple Developer Program ($99/year); a Windows signing certificate |
| R6 | "A new version is available" | friends get fixes without asking you | S | a public repository (or a download page) |
| **C — Feels like a native app** | | | | |
| R7 | Mac menu-bar app | start and stop from the menu bar, like Screen Mirroring | M | — |
| R8 | Mac first-start guide for permissions | the three permissions without hunting in Settings | S | — |
| R9 | Automatic: matching size, connect, start at login, clean up | open the lid, and the PC is a display | M | — |
| R10 | Windows: tray icon, settings window, start with Windows | no command-line options needed | M | — |
| R11 | Control Center button *(optional)* | one click in Control Center | L | macOS 26 or newer |
| **D — Sharper picture** | | | | |
| R12 | Retina (HiDPI) virtual display — **done (1.1.2)** | text as sharp as on the Mac's own screen | M | — |
| R13 | HEVC (H.265) option | about the same picture with less data: steadier on weak Wi-Fi | M | the PC's HEVC support (often built in) |
| R14 | Sharper coloured text (4:4:4) — research first *(optional)* | 4:2:0 video blurs the edges of coloured text | L | — |
| **E — More features** | | | | |
| R15 | Sound from the Mac on the PC | videos and calls play on the display they are on | M | — |
| R16 | Clipboard images, and files between the machines | copy a screenshot; drop a file onto the other machine | M | — |
| R17 | Touchscreen, pen and smooth scrolling | Windows touch laptops become touch displays | M | a touchscreen PC to test |
| R18 | Keyboard: Ctrl/Cmd, Windows key, other languages | shortcuts and typing feel like the Mac's own keyboard | M | — |
| R19 | Two displays, or two PCs, at once: **moved to [SCREENS.md](SCREENS.md)** (S1–S7) | every PC its own screen | L | a second PC or monitor |
| **F — Hardening** | | | | |
| R20 | Long runs and recovery on real machines | hours without a freeze, leak or crash | M | 2–4 hours per laptop |
| R21 | Security re-check after the feature steps | sound, files and touch add messages that need the same care | S | — |
| R22 | Code health | smaller files, easier to change safely | M | — |
| R23 | License, privacy note, changelog | needed before sharing widely | S | your choice of license |

Effort: S = one session, M = a few sessions, L = several sessions and research.

---

## A — Prove it on real machines

### R1 — Real-hardware check and tuning

**Prompt:** `Start R1` — with the results below attached.

**Why.** Steps 1–8 were measured in loopback tests here, not on your Wi-Fi, GPUs and screens.
The first real run already found a problem (the bitrate collapsing, fixed on 2026-11-10).

**You do first** (the checklists are in [docs/SMOOTHNESS.md](docs/SMOOTHNESS.md)):
1. Network ([docs/NETWORK.md](docs/NETWORK.md)): run `tests/network/ping-spikes.sh`, turn off
   AirDrop and Handoff, run it again.
2. On each laptop: `ExternalDisplayReceiver.exe --bench=60` while something moves on the virtual
   display (scroll a long page). Once with Balanced, once with High.
3. The checklists of steps 1–7, briefly: the pointer, a freeze after loss, the colours, the
   picture under a big download, and 120 Hz where a screen has it.

**I do.** Read the summaries and logs, find what is slow or wrong, and fix it with before/after
numbers. Likely candidates: the delay thresholds of step 6, the Display stage on each GPU, and
the 120 Hz mode.

**Done when.** On a good 5 GHz network the targets of [docs/SMOOTHNESS.md](docs/SMOOTHNESS.md)
are met: at 60 Hz, 30–45 ms on average and under 60 ms at p95; 99 % or more of the frames shown;
no regular hitches. Anything that stands in the way is measured and written down in
[docs/PERFORMANCE.md](docs/PERFORMANCE.md).

---

## B — Easy to share, install and update

### R2 — Automatic builds and releases (GitHub Actions)

**Prompt:** `Start R2`

**Why.** Today the .dmg is made on the Mac and the .zip on a Windows PC, and both are uploaded
by hand. GitHub's cloud machines can do all of it.

**Build.**
- `.github/workflows/ci.yml`, on every push: the Mac tests (Xcode) and the Windows build and
  tests (Visual Studio). Tests that need the Mac's hardware encoder skip themselves on cloud
  machines.
- `.github/workflows/release.yml`, on a tag such as `v0.2.0`: runs `packaging/mac/make-app.sh` and
  `packaging/windows/make-zip.ps1`, then creates the GitHub release with both files and the
  notes from the changelog (R23). It uses the `gh` command that cloud machines already have;
  no third-party actions.
- The loopback test needs Wine: an optional job, started by hand.

**Done when.** Pushing a tag puts both downloads on the Releases page within about 20 minutes,
and the README's download link works.

**Needs.** Free for public repositories. Private ones use the account's monthly minutes, and
Mac minutes count ten times.

### R3 — App icon, name and version info

**Prompt:** `Start R3`

**Build.**
- An icon in every size: `AppIcon.icns` for the Mac, `.ico` for Windows. Either your design, or a
  simple one I draw as vector art (a laptop beside a display).
- Windows: a version resource, so Properties shows the name, the version and "External Display".
- One place for the version number. The Mac bundle, the Windows exe, the packages and the
  release all read it.

**Done when.** The icon shows in Finder, the Dock, the .dmg, the taskbar and Explorer, and the
version matches everywhere.

### R4 — Windows: data in the user's folder, and an installer

**Prompt:** `Start R4`

**Why.** The receiver keeps its pairing, settings and logs next to the .exe, so it cannot live in
Program Files, and an update replaces the folder.

**Build.**
- Move `pairing.dat`, `device_id.dat`, the settings, `receiver.log` and crash dumps to
  `%LOCALAPPDATA%\ExternalDisplay`. Move existing files over on the first start, so nobody has to
  pair again.
- An installer made with Inno Setup (free; asked before it is added). It installs per user
  (no administrator needed), with a Start menu entry and an uninstaller. A per-machine option can
  also add the firewall rule, so Windows does not ask.
- `make-zip.ps1` keeps working for the zip.

**Done when.** Install, update and uninstall work on a clean PC, and an update keeps the pairing.

### R5 — Signing and notarization *(optional)*

**Prompt:** `Start R5` — after you have the accounts.

**Why.** Without signing, macOS needs "Open Anyway" and Windows shows SmartScreen. Signing also
lets macOS remember the permissions across updates. With ad-hoc signing, each new build counts
as a new app.

**Needs from you.**
- Apple Developer Program ($99/year): a "Developer ID Application" certificate, and an
  app-specific password or an API key for notarization.
- Windows: a code-signing certificate, or Microsoft's signing service (prices vary).

**Build.** Sign the app with the hardened runtime, notarize it (`xcrun notarytool`), staple it
(`xcrun stapler`), and sign the .dmg. Sign the exe and the installer. Store the secrets in
GitHub Actions (R2), never in the repository.

**Done when.** A freshly downloaded .dmg opens without any warning, and so does the PC
installer, or SmartScreen at least shows the publisher's name.

### R6 — "A new version is available"

**Prompt:** `Start R6`

**Build.**
- Both apps check the latest GitHub release at most once a day. If it is newer, they show a
  small notice with a download button. No automatic install yet.
- An option to turn the check off.
- *Later, optional:* one-click updates on the Mac with Sparkle (a third-party library: asked
  first), and on Windows through the installer from R4.

**Needs.** A public repository: the check uses GitHub's public API.

---

## C — Feels like a native app

### R7 — Mac menu-bar app

**Prompt:** `Start R7`

**Why.** Today the Mac side is a window full of diagnostics. Screen Mirroring and Sidecar live in
the menu bar.

**Build.**
- A menu-bar icon (SwiftUI `MenuBarExtra`, macOS 13+). It shows:
  - the state (Off, Waiting for the PC, Connected to "PC name", 60/120 FPS);
  - **Use PC as display** on/off;
  - the resolution;
  - Battery Saver / Balanced / High;
  - Open diagnostics (today's window), Show log, Quit.
- Optional: no Dock icon while the main window is closed.

**Done when.** Everyday use (start, stop, change quality) needs only the menu bar, and the
diagnostics window still works.

### R8 — Mac first-start guide for permissions

**Prompt:** `Start R8`

**Why.** Screen Recording, Accessibility and Local Network are the most common reason a friend
gets "no picture" or "mouse does nothing".

**Build.**
- A setup window on the first start, and whenever a permission is missing. It shows each
  permission with a ✓ or a button that opens the exact page in System Settings. For checking,
  use `CGPreflightScreenCaptureAccess` and `AXIsProcessTrusted`.
- It explains why each one is needed, in one sentence.
- After Screen Recording is turned on, it offers to relaunch.

**Done when.** A new user gets from the first start to a picture without reading
[docs/INSTALL.md](docs/INSTALL.md).

### R9 — Automatic: matching size, connect, start at login, clean up

**Prompt:** `Start R9`

**Why.** Today you choose a resolution, create the display, and start capture by hand. When the
PC goes away, the virtual display stays, and windows on it are out of sight.

**Build.**
- **The PC says its screen size** (pixels, scale, refresh), in a new negotiated message. The Mac
  creates the virtual display to match, so pixels are 1:1 and text is sharp. A manual override
  stays.
- **Paired PC connects** → the virtual display appears and streaming starts. **It disconnects**
  → after a grace period (~30 s, for Wi-Fi blips) the virtual display is removed, and macOS
  moves its windows back.
- **Start at login** (`SMAppService`, macOS 13+; needs the app bundle from the .dmg).

**Done when.** With both apps set to start automatically, opening the PC makes it a display
within a few seconds, with no clicks. Closing it brings the windows back to the Mac.

**Since [SCREENS.md](SCREENS.md) S2:** the PC says its screen's size (RECEIVER_CAPS) and the Mac
makes a screen to match; screens come and go with the PCs, and the windows of a screen that goes
come back to the Mac. What remains here: start at login, and sharing on without a click.

### R10 — Windows: tray icon, settings window, start with Windows

**Prompt:** `Start R10`

**Build.**
- A tray icon with a menu:
  - the state;
  - connect to which Mac;
  - full screen or window;
  - the pointer mode;
  - start with Windows (per user, no administrator);
  - Open log, Quit.
- A small settings window for what are command-line options today (present mode, frame-rate
  limit, loss repair, …). Settings are saved in `%LOCALAPPDATA%` (R4). The command line still
  works.
- Without a Mac, the receiver waits in the tray. It shows its window when streaming starts.

**Done when.** Everyday use needs neither a terminal nor flags.

### R11 — Control Center button *(optional)*

**Prompt:** `Start R11`

**Build.** A Control Center control (macOS 26+ widget controls) that starts and stops "Use PC as
display". It needs a widget extension, so the Mac app moves from the Swift package to an Xcode
project with two targets. That is the expensive part: check first that the extension works with
an unsigned or ad-hoc-signed app.

---

## D — Sharper picture

### R12 — Retina (HiDPI) virtual display — done (1.1.2)

**Prompt:** `Start R12`

**Why.** At 1× scaling, text on a high-resolution PC screen is either tiny or soft. Retina
renders at twice the pixels.

**Build.**
- Offer HiDPI modes on the virtual display (`hiDPI` in its settings). For example, "looks like
  1280×800" rendered at 2560×1600 for a 2560×1600 screen.
- Capture and encode the full pixels.
- Show the cost honestly. More pixels means more encoding: on an M2, 2560×1600 cannot do 120 FPS
  (step 7 measured about 10.7 ms per frame), so it streams at 60.

**Done when.** On a high-resolution PC, text looks like the Mac's own screen at the chosen size.
The latency and bitrate cost are measured.

**Done (2026-12-12).** Why text had got softer: since [SCREENS.md](SCREENS.md) S2 a PC's screen
had one pixel a point, at the PC's logical size. A 1920×1080 PC at 125 % got 1536×864 pixels,
and the PC stretched them by 1.25 with a bilinear filter.
- **The PC's screen is drawn as Retina** at every resolution it offers, up to 2560×1440 points
  (5120×2880 pixels; macOS refused a Retina 3840×2160). 1536×864 points are drawn with 3072×1728
  pixels, as macOS's own scaled resolutions are on a Mac's built-in display. Since 1.1.2 also the
  PC's pixels one to one (1920×1080 drawn at 3840×2160, scaled 2 : 1) and more space than the
  PC's pixels (2560×1440 drawn at 5120×2880 and scaled to the PC's 1920×1080), which 1.1.1's first
  version still drew at one pixel a point.
- **It is streamed at the PC's own pixels.** ScreenCaptureKit scales the Retina picture to
  1920×1080, and the PC shows it 1:1. The F2 overlay says `1:1`. Since 1.1.3 the app makes it
  smaller itself, on the GPU, with Lanczos (FrameScaler): ScreenCaptureKit's scaling left strokes
  bold and uneven (small text 27 → 55 dB, [PERFORMANCE.md](docs/PERFORMANCE.md#clarity-113)).
- **Mirror** fits this Mac's display into the PC's pixels from its Retina picture. A 1920×1243
  Mac on a 1920×1080 PC is 1670×1080, shown 1:1 between bars, instead of 1920×1242 shrunk by
  the PC. Optimized for the PC, the PC's screen leads as Retina, so this Mac's display shows a
  Retina picture too.
- **The PC draws a picture of its own size 1:1, on whole pixels.** Before, a fit by aspect alone
  could give 1919.99 or an offset of 125.5, which softened every letter. A picture that must be
  scaled (a window, an older Mac app, light streams) now uses a bicubic (Catmull-Rom) filter
  instead of bilinear.
- **Colour samples are read where they were taken.** H.264's usual place (what ScreenCaptureKit
  makes, and what the stream says) is beside every second pixel, not centred. Read centred, the
  colour sat half a pixel off coloured text's edges.
- **Sharp only where it costs no frames.** The encoder has the PC's pixels to do: on an M2, about
  8 ms a frame at 1920×1080 against 5 at 1536×864 (about 4 ms for each million pixels).
  - A sharp stream has at most 1920×1200 worth of pixels. A 2880×1800 PC at 200 % gets 1920×1200
    and stretches the rest, instead of some 20 ms a frame.
  - A screen streams light (one pixel a point, as before) at 120 FPS, on Battery Saver, and when
    sharp screens together would get a lower frame rate from the shared encoder.
  - Settings → Picture → **Sharp text** switches it off.
- **One reference frame** in the encoder: 0.1–0.6 ms less a frame on an M2, so part of the cost
  is won back.
- **Balanced's screens refresh at 120 Hz**, as High's always did, while still streaming 60 FPS.
  A change waits half as long before it is drawn and captured: 13–14 ms instead of 21–23 on an
  M2. That is more than sharp text costs. Battery Saver stays at 60 Hz.
- Measured with `tools/screens-bench.sh sharpness codec|speed|screen|latency`; the numbers are
  in [docs/PERFORMANCE.md](docs/PERFORMANCE.md#sharp-text-roadmap-r12).

### R13 — HEVC (H.265) option

**Prompt:** `Start R13`

**Why.** HEVC needs about a third less data for the same picture. That gives a sharper picture
on the same Wi-Fi, or fewer hitches on weak Wi-Fi.

**Build.**
- **The PC says whether it decodes HEVC in hardware**, in a new RECEIVER_CAPS bit, after checking
  for the decoder (on some PCs it needs Microsoft's "HEVC Video Extensions").
- **The Mac encodes HEVC** with the low-latency settings. First verify that low-latency rate
  control supports HEVC on macOS 13. START_STREAM already has a codec field.
- Fall back to H.264 whenever either side cannot.
- Measure encode and decode time, bitrate and latency against H.264.

**Done when.** On a PC that can decode it, HEVC runs automatically or by choice. It is measured,
and it never breaks a PC that can't decode it.

### R14 — Sharper coloured text (4:4:4) — research first *(optional)*

**Prompt:** `Start R14 (research)`

*Since R12:* the colour samples are read where they were taken (half a pixel off before), which
fixed the faint fringe on coloured text. What remains is 4:2:0 itself: one colour sample for
each 2×2 pixels.
*Since 1.1.3:* colour from brightness on the PC (`ChromaFromLuma.h`) gives each pixel of text of
one colour on another its own colour back: coloured text 30 → 42 dB, a code editor's dark theme
39 → 46 dB, at no cost on the Mac or the network. What is left for 4:4:4 is where several colours
meet within a few pixels.
- Found meanwhile: VideoToolbox on macOS offers no 4:4:4 profile. H.264 has Baseline, Main,
  High and Constrained High; HEVC has Main, Main 10, Main 4:2:2 10 and Monochrome.
- So 4:4:4 means the two-stream trick. HEVC 4:2:2 (twice the colour across) works only where the
  Mac's encoder and the PC's decoder both have it.

**Why.** Video stores colour at half resolution (4:2:0). Red or blue text on a light background
gets soft edges. Remote-desktop apps solve this with 4:4:4.

**Research and report before any code:**
- Can Apple Silicon's hardware encoder produce HEVC 4:4:4, and which profiles?
- Which Windows GPUs decode it?
- The cost of a two-stream trick: a full-resolution luma stream plus a chroma stream.
- How visible the problem is in practice, with screenshots of coloured text at 4:2:0.

Then decide together whether to build it.

---

## E — More features

### R15 — Sound from the Mac on the PC

**Prompt:** `Start R15`

**Build.**
- **Capture:** the Mac's audio with ScreenCaptureKit (`capturesAudio`, macOS 13+).
- **Send:** 48 kHz stereo over the encrypted channel. Start with uncompressed PCM: about 1.5 Mbps,
  no codec delay, no library. Compress (AAC) only if needed.
- **Play** on the PC with WASAPI low-latency playback (`IAudioClient3`), through a small jitter
  buffer (20–40 ms).
- **Sync** sound and picture using the clock sync that already exists.
- **Settings:** sound on the PC or on the Mac, and a mute.

**Done when.** A video on the virtual display plays its sound on the PC in sync with the picture
(within ~40 ms), without crackles over 10 minutes.

### R16 — Clipboard images, and files between the machines

**Prompt:** `Start R16`

**Build.**
- **Clipboard images** both ways: PNG on the Mac, DIB or PNG on Windows. Keep a size limit and
  the "Share clipboard" switch.
- **Files:** drop a file onto the receiver's window → it appears in the Mac's Downloads. "Send
  file to PC" goes the other way.
- Transfers are sent in chunks with progress shown, only to paired devices, and never get in the
  way of the video (lower priority).

**Done when.** A screenshot copied on the Mac pastes on the PC and back, and a 100 MB file
crosses without a visible hitch in the picture.

### R17 — Touchscreen, pen and smooth scrolling

**Prompt:** `Start R17`

**Build.**
- **Touch and pen:** Windows pointer input (`WM_POINTER`) becomes Mac input:
  - tap = click, long press = right click;
  - two-finger drag = scroll;
  - pen = mouse with pressure where macOS supports it.
- **Smooth scrolling:** touchpad and high-resolution wheels scroll pixel by pixel, with momentum,
  like on a Mac.
- **Pinch and rotate:** research first whether macOS lets an app inject them through a public API.

**Done when.** On a touchscreen laptop, tapping, scrolling and dragging on the virtual display
feel natural. Scrolling with the touchpad is as smooth as on the Mac.

### R18 — Keyboard: Ctrl/Cmd, Windows key, other languages

**Prompt:** `Start R18`

**Build.**
- **Modifiers:** an option to swap Ctrl and Cmd, so Windows habits work on the Mac. The Windows
  key acts as Cmd.
- **Shortcuts:** while the receiver is in front, Alt+Tab and the Windows key go to the Mac (a
  keyboard hook), with an escape key and a switch to turn it off.
- **Other languages:** Unicode text input, so other keyboard layouts and input methods type the
  right characters.
- **Special keys:** media and function keys, and Caps Lock kept in step.

**Done when.** Typing in another language and the usual shortcuts work as on the Mac. Nothing
gets stuck when the receiver loses focus.

### R19 — Two displays, or two PCs, at once: moved to SCREENS.md

This step became its own file, [SCREENS.md](SCREENS.md), steps S1–S7: a screen for every PC,
one PC in control at a time, watching another screen, a PC with two monitors. That file also
explains why a separate Mac desktop for each person is not possible (the macOS licence).

---

## F — Hardening

### R20 — Long runs and recovery on real machines

**Prompt:** `Start R20`

**Build and test.**
- **Long runs:** 2–4 hour runs with `--bench` on each laptop, watching the memory, handle counts
  and latency trend.
- **Scripted interruptions:**
  - Mac sleep and wake, the Mac's display asleep, PC sleep and lid close;
  - Wi-Fi off and on, switching networks;
  - restarting each app.
- Fix leaks, stalls and crashes. Mac crash reports and Windows dumps are collected and named in
  the logs.

**Done when.** No leak trend, no crash, and recovery from every interruption within a few
seconds, without clicks. The results are added to [docs/TESTING.md](docs/TESTING.md).

### R21 — Security re-check after the feature steps

**Prompt:** `Start R21`

Managing paired devices, and the security review of choosing, pairing and connecting, are done in
[DEVICES.md](DEVICES.md) (D6 and D9). What remains here:

**Build.**
- Go over [docs/SECURITY.md](docs/SECURITY.md) again for everything added since: sound (R15),
  images and files (R16), touch and keyboard (R17, R18), several screens
  ([SCREENS.md](SCREENS.md)).
- For each new message: who may send it, what a view-only PC may do, replay and downgrade
  checks, size limits, and what the logs reveal.
- An attack test for each, in the style of DEVICES.md D9.
- *Optional:* an ID in the Mac's announcement that changes, and that only paired PCs can
  recognise (a key shared at pairing), so a Mac cannot be followed from one network to the next
  ([SECURITY.md](docs/SECURITY.md#names-on-the-network-devicesmd-d9), limit 7). A protocol
  change: older PCs would then find the Mac only by its name.

### R22 — Code health

**Prompt:** `Start R22`

**Build.**
- **Split the largest files** (about 1,000 lines each) into units with one job each:
  `ScreenCaptureEngine.swift`, `StreamSender.swift`, `ReceiverApp.cpp`, `StreamReceiver.cpp` and
  `D3D11Renderer.cpp`. Behaviour stays the same, and the tests prove it.
- Warnings treated as errors in CI (R2).
- Remove code that nothing uses any more.

**Done when.** No file over ~600 lines without a reason. All tests pass before and after, and
the loopback and benchmark numbers are unchanged.

### R23 — License, privacy note, changelog

**Prompt:** `Start R23`

**Build.**
- **A `LICENSE`.** Your choice: MIT (anyone may use and change it), GPL (changes must stay open),
  or "all rights reserved" (only with your permission). I explain the difference; you decide.
- **`PRIVACY.md`.** What the app sends (only to your own paired devices, encrypted), and that it
  collects nothing.
- **`CHANGELOG.md`.** One section per version, which the release workflow (R2) uses as the
  release notes.
- A short rule for version numbers: 0.x while testing, 1.0 when R1, R4, R8, R9 and R10 are done.

---

## Suggested order

0. **[DEVICES.md](DEVICES.md) first** (D1–D9). R1 can run in between, whenever you have the
   benchmark files.
1. **R1.** Fix what the real machines show.
2. **R2, R3, R23.** Sharing becomes one tag push, with an icon and a license.
3. **R8, R7, R9, R10.** It feels like a real app on both sides.
4. **R4, R6, then R5** when you are ready to pay for signing.
5. **Picture and features as you like:** R12, R13, R15, R16, R17, R18.
6. **R20, R21, R22** before calling it 1.0.

R11 and R14 are optional. [SCREENS.md](SCREENS.md) (R19) is optional too and can come before or
after R1.
