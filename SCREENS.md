# Screens — one Mac, a screen for every PC

Today one PC at a time shows the Mac's extra screen; the others wait and take it over with Enter
([DEVICES.md](DEVICES.md) D4). This file lets several PCs do that at once: **every
paired PC that connects gets its own screen** on the Mac, at its own size, with its own stream.
One PC controls the Mac at a time; the others watch their own screens live. It replaces
[ROADMAP.md](ROADMAP.md) R19. Steps to give one at a time:

```text
Start S1
```

| You write | What happens |
|---|---|
| `Start S2` | I do step S2, then stop and explain |
| `Continue S2` | the step was too large for one session: I carry on |
| `S2 failed: …` plus what you saw and the logs | I debug that failure, without rewriting |

---

## What this file does not do: a separate Mac for each person

Every screen here belongs to the same Mac desktop: one user, one pointer, one keyboard. A
server like Windows Remote Desktop, where every person has their own login, apps, pointer and
keyboard, is not in this file.

**The macOS licence does not allow it.** The licence on this Mac (macOS 27.2.1, read on
2026-12-04 in `/System/Library/CoreServices/Setup Assistant.app/Contents/Resources/en.lproj/OSXSoftwareLicense.html`),
section 2I, *Remote Desktop Connections*:

> (i) only one (1) Device may remotely connect at any one time, whether directly or indirectly,
> to control the graphical desktop session of the Apple Software that is running and being
> displayed on the Home Mac; and (ii) a reasonable number of Devices may remotely connect at
> the same time for the sole purpose of simultaneously observing the same graphical desktop
> session […]; but (iii) only one (1) Apple-branded Device may remotely connect at any one time
> […] to control a separate graphical desktop session […], and such connection may only be
> made through the Screen Sharing feature of the Apple Software.

The same section rules out "service bureau, time-sharing, terminal sharing or other similar
types of services, whether such services are being provided within your own organization or to
third parties". Virtual machines do not change this. Section 2B(iii) allows two extra copies of
macOS in virtual machines, for development, testing or personal non-commercial use. It
excludes using them for "service bureau, time-sharing, terminal sharing, relay service or other
similar types of services". (This is my reading, not legal advice.)

So a second, separate desktop may be used remotely only from one other **Mac**, with Apple's
Screen Sharing. Windows PCs may control the Mac's own desktop, **one at a time**, and any number
may **watch** it. This file is built on exactly that.

**This Mac could not carry it anyway.** It is a MacBook Air M2 with 8 GB of memory and 45 GB of
free disk. Apple's Virtualization framework runs at most two macOS virtual machines at once
(`VZErrorVirtualMachineLimitExceeded`), and each one needs several GB of memory and tens of GB
of disk.

**What to use instead:**
- Give each person their own computer. This app gives any of them extra screens.
- For a second Mac user, Apple's Screen Sharing from another Mac gives that user a session of
  their own.
- A shared machine for several Windows users is what Windows Server with Remote Desktop
  Services, or Linux with a remote desktop server, is made for, each with its own licensing.
  That is outside this project.

---

## What happens today

Checked in the code after DEVICES.md D9 (commit 32e1e00).

| # | Situation | What happens today | Fixed in |
|---|---|---|---|
| 1 | Two paired PCs connect | One shows the display. The other shows "… is showing on ‘Office PC’. Press Enter to move the display here." | S2 (done) |
| 2 | One display, one stream | `VirtualDisplayManager` holds one virtual display. `ScreenCaptureEngine` has one capture and one encoder. `StreamSender` keeps the video connection and the stream state for "the active PC" only | S2 (done) |
| 3 | The size of the screen | Chosen by hand on the Mac (the *Resolution* picker), the same for every PC | S2 (done) |
| 4 | The screen's identity | Every PC gets the same name ("External Display (Windows)") and serial number 0. macOS cannot tell the PCs apart, so it cannot remember where each PC's screen goes | S2 (done) |
| 5 | Mirror or extend | One choice on the Mac (the *Display* picker), for the one PC that shows | S2 (done) |
| 6 | Mouse and keyboard with several PCs | Only the PC that shows the display controls. Control cannot move while the other PCs keep their picture | S3 (done) |
| 7 | Two PCs see the same screen | Not possible | S4 |
| 8 | The Mac's window | Statistics for one stream. No list of screens | S5 |
| 9 | PCs that only watch | The Mac may go to sleep: the app allows idle system sleep, and only forwarded input counts as activity | S5 |
| 10 | A PC with two monitors | One window, one stream | S6 |
| 11 | *Remove* on the Mac | The virtual display stays, invisible, with any windows on it, until the app quits: `VirtualDisplayManager` keeps one reference too many (found in S1) | S2 (done) |

## How it should work when the steps are done

- **Every paired PC that connects gets its own screen,** at the PC's own size, next to the
  Mac's screen in *System Settings → Displays*. Drag windows onto it, or send the front window
  there from the Mac's menu.
- **One PC controls at a time** (mouse, keyboard, clipboard). The others watch their own
  screens, live. F9 on a PC asks for control. The Mac's settings for that PC decide whether
  control moves at once, the Mac's user is asked first, or never (view only).
- **A PC may watch another screen,** another PC's or the Mac's own, if the Mac allows it. The
  owner of that screen is told. This covers a class, a meeting, or showing your work to the
  person next to you.
- **A PC that comes back finds its screen where it was.** Within a grace period its windows are
  still there.
- **The Mac lists its screens:** who controls, who watches, and how much more the encoder can
  carry. A PC that arrives when the Mac is full is told so, and waits.
- **Old apps keep working:** a PC or Mac without these steps behaves as today.

---

## Rules for every step

The rules of [ROADMAP.md](ROADMAP.md#rules-for-every-step) and
[DEVICES.md](DEVICES.md#rules-for-every-step) apply: inspect first, verify every API, no new
libraries without asking, security never weaker, old apps keep working, tests and docs in the
same step. Then I stop, explain, and give the git and build commands. I never commit or push. On
top of those:

1. **One controller.** Only one PC controls the Mac at a time (licence section 2I(i), and the
   Mac has one pointer). The Mac enforces this itself, not only the PC's window.
2. **One PC's trouble stays its own.** A PC with poor Wi-Fi, a slow decoder or a crash lowers
   only its own screen. The loopback test checks that no gap over 100 ms appears in the other
   PCs' frames.
3. **A PC sees only what it may see:** its own screen, and other screens only with the Mac's
   permission. The owner is told.
4. **Limits come from measurements** (S1) and are written in
   [docs/PERFORMANCE.md](docs/PERFORMANCE.md).
5. **Measure on mains power,** with the lid open, unless the step measures the battery or the
   lid. On battery the 100 ms gap checks get noisy.

---

## Overview

| # | Step | Status | What you get | Effort | To test it you need |
|---|---|---|---|---|---|
| S1 | Research: how many screens this Mac carries | **measured here: encoders and displays; capture, sleep and Wi-Fi to measure on your Mac and PCs** | the limits, measured | S–M | the Mac on mains power; both PCs for 20 min |
| S2 | A screen for each PC | **done here, to test on the Mac and 2 PCs** | every PC its own screen, at its own size | L | 1 Mac, 2 PCs |
| S3 | One PC controls, the others watch | **done here, to test on the Mac and 2 PCs** | control moves with F9; no fights over the pointer | M | 1 Mac, 2 PCs |
| S4 | Watch another screen | to do | presentations, help, the Mac's own screen on a PC | M | 1 Mac, 2 PCs |
| S5 | The Mac as a hub | to do | the list of screens, sending windows, staying awake | M | 1 Mac, 1–2 PCs |
| S6 | Two monitors on one PC *(optional)* | to do | two screens for one PC | M | a PC with two monitors |
| S7 | Reliability, security and the guide | to do | a 30-minute run with three PCs; the threat table | M | 2 PCs, an hour |

Effort: S = one session, M = a few sessions, L = several sessions.

---

## S1 — Research: how many screens this Mac carries

**Prompt:** `Start S1`

**Status: measured here (encoders, virtual displays, sleep settings); capture, sleep and Wi-Fi
to measure on your Mac and PCs (below).** The numbers are in
[docs/PERFORMANCE.md](docs/PERFORMANCE.md#several-screens-at-once-screensmd-s1). In short:
- **The encoder is the limit.** All screens share one hardware encoder: about 400 million pixels
  a second at most. 2 screens at 1080p60 are as fast as one, 3 still keep 60 FPS but with about
  7 ms more delay, 4 slow down to 48 FPS with 100 ms of delay. 1440p: one is fine, two at the
  limit. 120 FPS only with one screen. 3 × 1080p60 ran 10 minutes without slowing down: the
  fanless Air did not get too warm.
- **Four virtual displays work** on this M2, each there in about 0.4 s. macOS keeps a display's
  place by its serial number, and refuses two displays with the same vendor, product and serial
  number.
- **Removal needs care.** A display goes only when its object is freed. The app's
  `VirtualDisplayManager` never frees it, so *Remove* leaves an invisible display (row 11). Its
  windows go onto a Space that is not showing.
- **Never block the main thread** while a display comes or goes: macOS waits for every app's
  main thread to finish the change.
- **Sleep:** virtual displays hold no power assertion. With PCs that only watch, the Mac should
  sleep after about 3 minutes (this Mac's settings on mains power).
- The loopback test with three receivers moves to S2: today's Mac app streams to one PC only.
- The measuring tool: `tools/screens-bench.sh` (`displays`, `encode`, `soak`, `capture`).

**Why.** Every screen costs a capture, an encoder and Wi-Fi airtime. The M2 in a MacBook Air
has one media engine and no fan. The limits in S2 must come from numbers. Some macOS behaviour
is unknown too.

**I do** (measuring tools and tests only; the app does not change):
- **Virtual displays:** 1 to 4 `CGVirtualDisplay`s at once, with different sizes, names and
  serial numbers. Do they all appear and work on this M2? Its built-in limit is one physical
  external display. Does macOS remember a display's place by its serial number after the display
  is removed and created again? Where do the windows go when a display is removed?
- **Capture:** one `SCStream` per virtual display at 60 FPS: frames delivered, CPU, memory.
- **Encoding:** 1, 2, 3 and 4 hardware H.264 sessions at once with the app's encoder settings,
  at 1080p60 and 1440p60, and one at 120 FPS. Measure the encode time (average and p95) and the
  frames per second, and note whether the hardware refuses a session. Run it for 10 minutes to
  see whether the fanless Air slows down when it gets warm.
- **Sleep:** with PCs that only watch (no input), when does the Mac go to sleep? Do the virtual
  displays keep producing frames while the Mac's own screen is asleep, or with the lid closed on
  mains power?
- **Wi-Fi:** two PCs at once, and the loopback test with three receivers. Measure the total
  bitrate and the delay at Balanced and at High.

**Done when.** [docs/PERFORMANCE.md](docs/PERFORMANCE.md) has a section "Several screens
(SCREENS.md S1)" with the numbers. S2 below has its limits filled in: the most screens at once,
the quality each gets when several share the encoder, and what sleep and the lid do.

**You do.** Quit the External Display app and keep the Mac on mains power.
1. **Capture** (about 5 minutes): `tools/screens-bench.sh capture 2 1920x1080 60`. The first time,
   macOS asks to allow Screen Recording for "Screens Bench": allow it in System Settings →
   Privacy & Security → Screen & System Audio Recording, then run the command again. Then
   `tools/screens-bench.sh capture 3 1920x1080 60`. Don't move the pointer far to the right
   while it runs: the test screens are there.
2. **Sleep and lid** (about 5 minutes): `tools/screens-bench.sh capture 2 1920x1080 240`. After
   about a minute, run `pmset displaysleepnow` in another Terminal window, wait 30 s and wake the
   Mac with a key. Then close the lid for 30 s and open it again. Leave the Mac untouched for the
   rest of the run.
3. **Two PCs on Wi-Fi** (about 20 minutes): the app on PC A, and a second copy
   (`tools/second-mac.sh`) on PC B, both streaming at once. The second copy needs another width
   (2560×1440, 1536×864 or 1366×768), because two displays with the same width cannot both be
   made today. On both PCs at the same time: `ExternalDisplayReceiver.exe --bench=60` while
   something scrolls on both Mac screens. Once on Balanced, once on High.

Tell me when 1 and 2 are done: I read the results in `tools/screens-bench/.build/results/`
myself. From the PCs, send the two `bench-*-summary.txt` files.

---

## S2 — A screen for each PC

**Prompt:** `Start S2`

**Status: done here, to test on the Mac and two PCs** (the checklist in
[docs/TESTING.md](docs/TESTING.md#a-screen-for-each-pc-screensmd-s2)). What was built:
- **The Mac's window:** *Start* / *Stop* share the Mac; *A screen for each PC* (the default) or
  *One PC at a time*; *Size* for a PC that says none; the screens listed with their size, FPS and
  who has the mouse and keyboard. Paired PCs gets *Shows this Mac's screen* (mirror) per PC; *This
  Mac's screen* chooses which display. *Create Virtual Display* is gone: screens come and go with
  the PCs.
- **`StreamSender`:** the PCs that show a screen, in order (the first controls the Mac), each with
  its own video channel (UDP, sequence numbers, parity, pacing, send rate); screens kept for PCs
  that dropped (D8) count; the ones that wait get a screen by themselves when one is free. With
  one screen at a time everything is as in D4–D8 (the whole loopback suite passed unchanged,
  `EXDP_MAX_SCREENS=1`). `ConnectionPolicy.afterProof` with screens (unit-tested, D4 exactly with one).
- **`ScreenCaptureEngine` and `ScreenStream`:** one ScreenStream per screen (its display,
  capture, encoder, bitrate governor, keyframes, pointer monitor, input mapping, its own
  recovery); the frame rates the shared encoder allows (`ScreenPlan`).
- **`VirtualDisplayManager`:** one display per PC with its identity (serial number from the
  device ID), balanced references in an autorelease pool (row 11 fixed: a screen really goes),
  nothing waits on the main thread, the refresh rate asked for. Tested on this Mac with
  `tools/screens-bench.sh displays` (section 5: two PCs' screens, one removed in 45 ms while the
  other stays, an identity in use refused).
- **`WindowRescuer`:** the windows of a screen that goes, moved to the Mac's main screen.
- **On the wire** ([PROTOCOL.md](docs/PROTOCOL.md#a-screen-for-each-pc-screensmd-s2)): HELLO feature
  bit 5; RECEIVER_CAPS 20 bytes (the PC's screen: pixels and scale); DISPLAY_STATE 7 (a screen of
  its own; who controls) and 8 (the Mac is full). A PC before S2 gets a screen at the Mac's size
  and "view only" (D6) while another PC controls.
- **The PC:** says its monitor's size and scale (again when the window moves to another monitor
  or scale); "Watching: ‘PC A’ uses the mouse and keyboard on …" (and sends no input meanwhile);
  "… is showing all the screens it can" without a key to press.
- Tests: Mac 133 (`ScreenPlanTests`, 15); Windows AppLogic 308, Network 127, Pointer 73, Identity 67,
  Display 58; loopback `s2-screens` (three PCs, sizes 1280×720, 1536×960, 1280×720; C losing a
  fifth of its packets: A's and B's longest gap 35 and 30 ms; drop, kept, back, leave) and
  `s2-full`, also with the 32-bit receiver. The whole loopback suite (35 runs) passed; so did the
  Mac before S2 with this receiver (pair, paired, D4), the 0.1.0 receiver with this Mac, and a
  0.1.0 receiver beside this one (busy, pairing closed).
- **Not checked here:** ScreenCaptureKit capture of the PCs' screens and the app's window: this
  Mac's shell has no Screen Recording permission. The loopback feeds the same sender with
  synthetic frames; the checklist covers the rest.

**Why.** Rows 1–5. This is the main step.

**Build** (mostly the Mac app; the PC a little).
- **One screen per PC.** `StreamSender` and `ScreenCaptureEngine` keep these things for "the
  active PC" only: the virtual display, the capture, the encoder, the bitrate control, pacing,
  loss repair and the UDP connection. They become one `Screen` per connected PC that may show.
  The handshake, the session and the heartbeat are already per connection (D4).
- **Its size comes from the PC.** The PC adds its screen size (pixels and scale) to
  RECEIVER_CAPS. A Mac from before this step reads only the first 8 bytes and ignores the rest.
  The Mac makes the screen match, so pixels are 1:1. This is the first part of ROADMAP R9; R9
  keeps the rest. The manual *Resolution* choice stays as an override.
- **Its identity.** Each PC's virtual display gets the PC's name and a serial number made from
  the PC's ID. macOS keeps one place for each PC's screen and puts it back when the PC returns
  (S1). No two screens may have the same vendor, product and serial number: macOS refuses the
  second one.
- **Making and removing screens** (S1). The app owns each display object with balanced
  references and makes it inside an autorelease pool, so releasing it removes the screen. This
  also fixes *Remove* (row 11). The main thread never waits for a display to come or go: macOS
  finishes the change only when every app's main thread is free.
- **Mirror or extend, per PC.** A PC shows its own screen (extend) or the Mac's built-in screen
  (mirror).
- **Comes and goes.** A PC that disconnects keeps its screen for the grace period of D8. Then
  the app moves that screen's windows to the Mac's built-in screen (Accessibility API) and
  removes the screen. Left to itself, macOS would put them on a Space that is not showing (S1).
- **Sharing the encoder** (S1, M2). The screens together may use up to 375 million pixels a
  second (width × height × FPS, added up). Up to 250 million, each screen is as fast as alone.
  120 FPS only with one screen. Over the budget, every screen gets a lower frame rate (60, then
  45, then 30) before anyone is turned away. For example: 2 × 1080p60 as smooth as one; 3 ×
  1080p60 with a few ms more; 4 × 1080p at 45 FPS; 2 × 1440p at 60 FPS each (S1: at the limit)
  or 45. On other Macs the same budget is a starting point, and the encoder load check of
  SMOOTHNESS.md step 7 lowers the frame rate when an encoder falls behind. The capture
  measurements still to come in S1 may lower these numbers.
- **When the Mac is full** (even 30 FPS each would not fit), the PC shows "This Mac is showing N
  screens already (‘A’, ‘B’). F6 = choose another Mac." It gets a screen when one becomes free.
- **Old apps.** A PC without the new HELLO feature bit gets today's behaviour: one shared
  screen, wait and press Enter (D4). A new PC with an older Mac behaves the same. The bit is
  covered by the transcript (DEVICES.md rule 2).
- **Control stays simple until S3.** The PC that showed first controls. The other PCs' input is
  dropped and counted, as for a view-only PC (D6). Their window says "Watching. ‘A’ uses the
  mouse and keyboard."

**Done when.**
- Two PCs each show their own screen at their own size, at 60 FPS or what S1 allows. A window
  dragged onto PC A's screen appears only on A.
- *Remove* and a PC that leaves for good really remove the screen, and its windows come back to
  the Mac's screen in view.
- The loopback test with three receivers: each gets its own stream. When one receiver drops off
  or loses 20 % of its packets, the others' frames show no gap over 100 ms.
- A 0.1.0 receiver and a D9 receiver still connect and behave as today.
- PC A leaves and comes back: within the grace period its screen and windows are still there.
  Later, the screen comes back in the same place.

**You test.** Two PCs, with the checklist this step adds to [docs/TESTING.md](docs/TESTING.md).

---

## S3 — One PC controls, the others watch

**Prompt:** `Start S3`

**Status: done here, to test on the Mac and two PCs** (the checklist in
[docs/TESTING.md](docs/TESTING.md#one-pc-controls-the-others-watch-screensmd-s3)). What was built:
- **Control is its own state** on the Mac (`StreamSender`, rules in `ControlPolicy`), by device,
  no longer "the first screen". It stays with its PC while that PC shows its screen, and while its
  screen is kept after it dropped (D8: "away"; before, it went to the next PC at once). When the
  PC leaves for good or is made view only, the PC that has shown its screen longest and may
  control gets it.
- **F9** on a PC sends CONTROL_REQUEST (feature bit 6). Per PC on the Mac (Paired PCs, *Mouse
  and keyboard*): *F9 takes them*, *F9 asks me first* (the question "‘C’ wants the mouse and
  keyboard", *Keep them* / *Give them*, 60 s), or *never* (view only). F9 is never sent to the Mac
  as a key, and counts only 0.75 s after control last moved.
- **Free after a pause:** with nobody in control, its PC away, or 2 minutes without its input (a
  setting: 1, 2, 5, 10 minutes or never), F9 takes control without asking.
- **What every PC hears:** CONTROL_STATE (here, another PC, asking, kept, away, nobody), and
  DISPLAY_STATE 7 / PERMISSIONS for PCs before S3 as in S2. Its notices: "Watching: ‘A’ … F9 = ask
  for them", "‘B’ has the mouse and keyboard on … now. F9 = ask for them back", "Asking …'s user
  …", "…'s user kept …", "‘A’ lost its connection … F9 = take …", "Nobody uses …", "…'s app is
  older" (a Mac before S3).
- **On the Mac:** the pointer moves to the middle of the screen of the PC that gets control and
  the keyboard focus to the front window there (`ControlHandover`, Accessibility); the keys and
  buttons the other PC still held are let go first (`InputInjector.releaseAll`). The notice
  "‘B’ has the mouse and keyboard now (from ‘A’; F9 on that PC)" with *Give back*; the screens
  list says who has control (and "kept while it reconnects"); every move between two PCs and every
  refusal is in the security record.
- **Tests:** Mac 141 (`ControlTests`, 8); Windows AppLogic 321, Network 135, Identity 68; the loopback
  `s3-control` (three PCs: F9 at once in about 11 ms, Give back, asked and kept, asked and given,
  free after a pause, away and back, taken at once while away, passed on, view only refused; only
  the controller's input and clipboard taken; longest frame gap while control moved 28 ms) and
  `s2-screens` with control kept for a PC that dropped; the same with the 32-bit receiver (5 of 5,
  gaps up to 66 ms). The whole loopback suite: 34 of 36 at first, the two others (`d9-attacks`,
  `s3-control`) failing the 100 ms gap check while this 8 GB Mac swapped 3–4 GB: `s3-control`
  passed alone, and `d9-attacks` failed the same way built from S2's commit, so it is this Mac's
  memory, not S3. Older apps: the S2 Mac with this PC (pair, paired, D4 hand-off, `s2-full`), the
  S2 PC with this Mac (the same; in `s2-screens` exactly the two expected differences: control is
  kept for a PC that drops instead of passing to B at once), the 0.1.0 receiver with this Mac and
  beside a new one: all pass. `tools/screens-bench.sh control` on this
  Mac's real displays, with the app's code (Accessibility allowed): the pointer exactly in the
  middle of each PC's screen; the keyboard focus moved to the other app's window there in 47–95 ms;
  typing from the PC in control landed only in the focused window; a held button and key let go;
  a PC's click focused the window on its own screen in 8 ms; a leaving PC's window back on the
  built-in display (S2's `WindowRescuer`, checked here for the first time).
- **Not checked yet:** the app's real engine against the receivers
  (`EXDP_REAL_CAPTURE=1 tests/integration/run-loopback.sh 20`: real virtual displays captured with
  ScreenCaptureKit, the S2 part never seen working here). It is built and waits for Screen
  Recording and Accessibility for "Loopback Mac".

**Why.** Row 6. The Mac has one pointer and one keyboard focus, and the licence allows one
controlling device at a time. Without rules, two people fight over the pointer.

**Build.**
- **Control** means the mouse, the keyboard and the clipboard. One PC has it at a time. The Mac
  drops and counts input and clipboard from the others, as for a view-only PC (D6).
- **Asking for control: F9** on a watching PC (the receiver already uses F2–F8 and F11). The
  Mac's settings for that PC decide what happens:
  - *takes control at once*;
  - *asks the Mac's user first*, as D6 does for the display;
  - *never*: view only, as today.

  The PC that had control shows "‘B’ has the mouse and keyboard now. F9 = ask for them back."
  As in D4, a key press counts only after the card has been up for 0.75 s.
- **Free after a pause.** After a while without input from the PC in control (2 minutes; a
  setting), control is free. The next PC that presses F9 gets it without asking.
- **The pointer** moves to the middle of the screen of the PC that takes control. Each PC draws
  the pointer only while it is on its own screen (CURSOR_POSITION already has a *visible* flag).
- **Keyboard focus** goes to the front window on that PC's screen, through the Accessibility
  API. The app already has that permission for input.
- **The Mac** shows who has control, and a short notice when control moves, with *Give back*.

**Done when.** In the loopback test with three receivers, only the PC in control has its clicks
and clipboard taken; the others' are counted. F9 moves control within about 50 ms with each
setting, and the free-after-a-pause rule works. The pointer and the focus follow. No receiver's
frames show a gap over 100 ms during a handover.

---

## S4 — Watch another screen

**Prompt:** `Start S4`

**Why.** Row 7: a class, a meeting, or helping someone. The licence allows any number of
devices to watch.

**Build.**
- **The right to watch:** a new per-PC setting on the Mac, *May watch other screens*, off by
  default. With it, the PC's F6 list (today, the Macs) also lists the screens of the connected
  Mac: the other PCs' screens and the Mac's own.
- **The owner is told.** The watched PC shows "‘B’ is watching this screen". For the Mac's own
  screen, the Mac's window shows it.
- **One encoder per screen, sent to every watcher.** Each PC keeps its own key and session, so
  every packet is still encrypted for each PC on its own. Keyframe requests from several watchers
  are merged (at most one keyframe per 300 ms).
- **The slowest watcher.** The bitrate follows the slowest watcher, within limits. A watcher far
  below the others is told its connection is too slow and stops watching. It cannot spoil the
  owner's picture (rule 2).
- **Control while watching.** The PC in control may watch another screen. Its clicks then land
  on the screen it shows, so it can help.

**Done when.** In the loopback test, one screen has three watchers. Each gets every frame, and
one watcher at 20 % loss spoils nobody else's picture. A PC without the right is refused, and
the refusal appears in *Security Events*.

---

## S5 — The Mac as a hub

**Prompt:** `Start S5`

**Why.** Rows 8 and 9. With several screens, the Mac's window must show them all, and the Mac
must stay awake for PCs that only watch.

**Build.**
- **The list of screens** in the Mac's window. For each PC: its screen (size, FPS, bitrate,
  delay), whether it controls, who watches, and the encoder's load ("2 of 3 screens, encoder
  60 %"). Actions: *Stop this screen*, *Give control to…*, *Show in Displays settings*.
- **Send a window:** *Move the front window to ‘PC B’* in the menu, through the Accessibility
  API (`kAXPositionAttribute`).
- **Stay awake:** while a PC is connected, the Mac does not go to sleep when idle (an IOKit
  power assertion). What the Mac's own screen may do follows S1. A switch *Keep the Mac awake for
  its PCs*, on by default. On battery, a note that this drains it.
- **The lid:** whatever S1 found goes in [docs/INSTALL.md](docs/INSTALL.md).

**Done when.** With two PCs that only watch for 30 minutes, the Mac stays awake. The list
matches what the PCs show. A window sent to a PC appears on that PC's screen.

---

## S6 — Two monitors on one PC *(optional)*

**Prompt:** `Start S6`

**Why.** Row 10 (from R19). A PC with two monitors should be two screens.

**Build.** The PC opens one window per monitor it is told to use, each with its own stream. On
the Mac it counts as two screens against the limit. Control covers both: the pointer moves
between them as between any two displays.

**Done when.** A PC with two monitors shows two Mac screens, and moving the pointer from one to
the other works without a jump.

---

## S7 — Reliability, security and the guide

**Prompt:** `Start S7`

**Build.**
- **A long run:** the loopback modes of S2–S6 together, with three receivers for 30 minutes,
  connecting, dropping, taking control and watching. Memory must not grow, and no receiver may
  cause a gap over 100 ms in another's frames.
- **The threat table** in [docs/SECURITY.md](docs/SECURITY.md):
  - a paired PC that fills the Mac's screens (at most one screen per PC, two with S6);
  - watching without the right;
  - taking control without the right;
  - one PC's key used for another (each has its own);
  - the notice to the owner of a watched screen.
- **Guides:** [docs/INSTALL.md](docs/INSTALL.md) (several PCs at once),
  [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md) ("my screen is missing", "the Mac is
  full"), [docs/PROTOCOL.md](docs/PROTOCOL.md), [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md),
  the README.
- **A checklist** in [docs/TESTING.md](docs/TESTING.md) for one Mac and two PCs.

**Done when.** Every row of the threat table has a test or a stated limit. The 30-minute run
passes on mains power.

---

## Steps of ROADMAP.md that change

- **R9:** the screen size part is done in S2.
- **R15, sound:** macOS has one sound output. Sound goes to the PC in control (S3), or to one
  PC chosen on the Mac.
- **R16, R17, R18** (files, touch, keyboard): they act for the PC in control.
- **R19:** replaced by this file.
- **R21:** the security re-check also covers S2–S6.

## Testing with what you have

- **One Mac and one PC:** the loopback test runs several receivers on the Mac, as D4 and D8 did.
  S2 adds a third.
- **Two PCs:** your two laptops (S1–S5).
- **Mains power:** for every measurement (rule 5).
- **The Mac alone:** `tools/screens-bench.sh` measures virtual displays, encoders and capture
  without the app and without a PC (S1).

## After this file

Go on with [ROADMAP.md](ROADMAP.md). This file can come before or after R1; S1's measurements
are useful for both.
