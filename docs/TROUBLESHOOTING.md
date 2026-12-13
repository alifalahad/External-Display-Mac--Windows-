# Troubleshooting

## Where the logs are

| | Location | More detail |
|---|---|---|
| Windows | `receiver.log` next to `ExternalDisplayReceiver.exe` | run with `--verbose` (or `--log=trace`); `--console` shows it live |
| Mac | `~/Library/Logs/ExternalDisplay/sender.log` (menu 🔍 → Show Log) | menu 🔍 → Diagnostics logging; live: `log stream --predicate 'subsystem == "com.externaldisplay.sender"' --level debug` |
| Windows crash | `receiver-crash.txt` / `.dmp` next to the exe | open the `.dmp` in Visual Studio or WinDbg with the `.pdb` next to it |
| Security events, Windows | `security.log` next to the exe (F8 names it) | one line per event: paired, connected, refused, forgotten, permissions, the display moved |
| Security events, Mac | `~/Library/Logs/ExternalDisplay/security.log` (🔍 → Show Security Events) | the same from the Mac's side, with pairing opened and closed and the addresses it refused |

The logs never contain keys, verification codes, keystrokes or clipboard text, so they are safe
to share. Each holds 5 MB (the security events 256 KB), then becomes `<name>.1`, also while
the app runs: nothing can fill the disk.

## Windows receiver

**The window flashes and closes / "nothing opens."**
Since version 2 the reason is shown in a message box and written to `receiver.log`. Look for
`[Renderer] ... failed` lines. The receiver tries three renderer modes (full → compatible →
software); if all three fail, the message lists each reason.
- Update the graphics driver.
- On hybrid laptops try `--gpu=high` or `--gpu=low`.
- `--renderer=software` always works (slowly) and shows whether the GPU path is the problem.
- If the build came from a plain "Developer Command Prompt", it is 32-bit: rebuild from
  "x64 Native Tools Command Prompt".

(Before version 2 such errors were invisible: the message box closed immediately and the exit
code was 0.)

**"Looking for your Mac…" for a long time.**
- On the Mac, External Display must be open and started (the toolbar shows **Stop**).
- After 10 s the PC says what it found itself: no network, a network Windows treats as
  *Public* (it hides other devices: make it *Private* in Settings → Network & Internet → the
  network → Network profile type), or a firewall rule that blocks the receiver (Windows Security
  → Firewall & network protection → Allow an app through firewall → tick *Private*).
- Many networks (guest Wi-Fi, offices, hotels) block finding devices even then. Press **A** on
  the PC and type the address the Mac app shows while it waits for PCs, e.g.
  `192.168.1.20` or `Alifs-MacBook-Air.local` (a second copy of the app adds its port:
  `192.168.1.20:9886`). The same works on the command line: `ExternalDisplayReceiver.exe 192.168.1.20`.
- Once connected, the PC remembers where the Mac answered: next time that Mac is in the list at
  once ("last known address") and is tried while discovery still looks.

**A Mac is missing from the list, or one that quit is still in it.** The PC asks every 3 s. A
Mac that quits the app says goodbye and leaves at once; one that just stops answering (crash,
sleep, other network) leaves after 10 s. `receiver.log` says when each one was found, moved to
another address and left ("Found …", "… moved to …", "… is gone"). A Mac that never appears:
see the entry above.

**The PC connected to the wrong Mac.** Press **F6**: the list comes back, choose the right one.
The Mac used last is chosen by itself after 3 s; any key stops that countdown.

**Two Macs with the same name.** The list adds the start of each Mac's ID ("Studio · 3f2a").
Better: give them different names (on the Mac: Settings, ⌘,). A Mac app
from before D2 has no ID; its address is shown instead.

**The Mac used last is not counted down any more.** Two answers on the network claimed its ID:
both are listed with their addresses, and the PC waits for you. One of them is not your Mac (or
an old copy of the Mac's `identity.json` runs on another Mac). `receiver.log` lists each answer
("Found … (ID …)").

**"The Mac announced ID … but proved …" in `receiver.log`.** The ID announced on the network
differs from the one the handshake proved: an old announcement, or someone else's. The receiver
keeps the proven one.

**"The Mac's ID is missing from KEY_EXCHANGE — the handshake was changed on the way".** Something
between the PC and the Mac removed the identity (a proxy, or an attacker). The receiver refuses
the connection. On a network you trust, check for a VPN or security software that rewrites
traffic.

**A Mac shows the PC under an old name.** Press **F7** on the PC, check the name, and reconnect:
a paired Mac updates its list when the PC next authenticates.

**"… no longer recognises this PC. Pair again?"** The Mac asked for a new pairing although this
PC holds its key, or it refused the key. Usually someone forgot this PC on the Mac, or the Mac
app was reinstalled. **Enter** pairs again: the Mac then shows a code, as the first time. If
you did not expect this, press **F6**: another device may be pretending to be that Mac. The PC
keeps its old pairing until a new one succeeds.

**"This PC has no pairing with …"** The Mac still knows this PC, but the PC's key for it is gone:
it was forgotten here (Delete in the list), or `pairings.dat` was deleted or comes from another
Windows user. **Enter** pairs again; the Mac lists this PC a second time until you forget the
old entry there.

**"… is showing on ‘Office PC’. Press Enter to move the display here."** Another PC shows the
Mac's display. This PC is connected and waits; nothing changes on the other PC until you press
**Enter** here. The Mac then shows a notice with *Move back*.

**"The display moved to ‘…’. Enter = bring it back."** Someone pressed Enter on another PC, and
the picture went there. **Enter** brings it back; **F6** chooses another Mac.

**"… is not showing on any PC."** The PC that showed the display was closed, or it lost its
network more than 30 seconds ago. **Enter** shows it here.

**"‘…’ lost its connection. The display is kept for it…"** The PC that showed the display dropped
off without being closed (it went to sleep, its Wi-Fi dropped, or the Mac slept). The Mac keeps
the display for it for up to 30 seconds, so that it comes back there and not on whichever PC
reconnects first. **Enter** shows it here at once. The Mac's window says the same in a grey line.

**"another PC named ‘…’ (3f2a)".** Two PCs have the same name; the Mac adds the start of each
one's ID to tell them apart. Give one of them another name with **F7**.

**"… did not answer at its last known address."** The receiver tried the Mac it used last at the
address where it last answered, and nothing answered there (another place, the Mac is off, or its
address changed). It then looks for another paired Mac. If the right Mac is on this network and
not found: press **A** and type the address its window shows.

**"The Mac at … is not the one this PC looks for" in `receiver.log`.** The address belongs to
another Mac now (its router gave the address away). The receiver skips it for this session and
finds the Mac by discovery or its other addresses. Nothing happens on that other Mac.

**"Refused: the Mac at … sent message type … before proving who it is" in `security.log`.**
Whatever answered at that address is not behaving like the Mac app: before its proof a Mac sends
only the handshake. The receiver ended that connection; it deletes nothing. If it is not your
Mac, someone may be pretending to be one: choose your Mac with **F6**, or type its address.

**"… sent PAIR_ACCEPT with a changed flag (someone in between?)" in `security.log`.** A byte the
Mac's proof does not cover arrived changed. The receiver goes by what the handshake proved and
keeps its pairing as it is. Once is a glitch; again and again on a network you trust: look for a
proxy or security software that rewrites traffic.

**"Closed: a message from the Mac at … failed authentication" in `security.log`.** An encrypted
message arrived changed (someone in between, or a damaged connection). The receiver ends that
connection and reconnects.

**Starting the receiver again shows the open window instead.** Only one receiver runs per
Windows session: a second start brings the first one's window to the front and ends. Quit the
first (Esc) to start it with other options.

**"UDP port 9877 is used by … : the video comes in on port … instead" in `receiver.log`.** Another
program holds the usual video port; the receiver uses the next free one and tells the Mac. If
your firewall has a rule for UDP 9877 only (not for the receiver as a program), allow the
receiver as a program instead (Windows Security → Firewall → Allow an app through firewall).

**An older receiver keeps saying "Reconnecting" while another PC shows the display.** Receivers
before D4 cannot wait their turn: the Mac turns them away ("busy"; `receiver.log`: "The Mac
refused the handshake (reason 5)") and they try again every few seconds. Update that receiver,
or close the receiver on the other PC.

**"View only: … does not take this PC's mouse and keyboard."** In the Mac app's **Paired PCs**,
"Mouse and keyboard" is off for this PC. The picture still shows; F3 does nothing. The Mac's user
can switch it on there; the PC follows at once.

**Copy and paste stops working with one PC.** "Clipboard" is off for it in **Paired PCs** on the
Mac.

**F10 says "… does not show a second screen for this PC".** The Mac shows one PC at a time, or
its app is older than this receiver. Choose **A screen for each PC** above the preview on the Mac
(and update the Mac app), then press F10 twice (off and on): the PC asks again at once.

**F10 says the second screen "opens when this PC has a second monitor".** Windows sees one
monitor. Connect the second one and *extend* the desktop onto it (Windows key + P → **Extend**):
*Duplicate* shows one desktop on both, which counts as one monitor.

**The second screen is on the wrong side of the first on the Mac.** The PC tells the Mac where
Windows has its monitors (Settings → System → Display → *Rearrange your displays*); fix it there
and the Mac follows within a second. When another of the Mac's displays was in that spot, the Mac
moved both of the PC's screens past its other displays: arrange them in System Settings → Displays
if you like. `receiver.log` ("Monitors: 2; the second screen's is … left of this one") and the
Mac's `sender.log` ("‘… · 2’ placed left of ‘…’") say what each side did.

**Windows' taskbar covers the bottom of the second screen.** Windows shows a taskbar on every
monitor, above a full-screen window that is not the active one. Click into the second screen, or
turn off **Show my taskbar on all displays** (Settings → Personalization → Taskbar → Taskbar
behaviors).

**The second screen closes, and opens again after a while.** Its own connection failed: the
reason is in `receiver.log` ("Second screen closed: …"); it is tried again after 5 s, then less
often (at most once a minute) while it keeps failing. The second screen's lines in the log carry
`/2` (`[Net/2]`, `[Main/2]`).

**"Waiting for …" (Someone at the Mac must click Allow).** "Connects on its own" is off for this
PC: the Mac asks each time it connects. Click **Allow** in the Mac app. A reconnect within a
minute is not asked again.

**"… did not allow this PC."** Someone clicked **Not now** on the Mac, or nobody answered within
2 minutes. Press **Enter** on the PC to ask again.

**"… kept the display on ‘…’."** "Ask before it takes the display" is on for this PC, and the
Mac's user chose **Keep it**. Press Enter to ask again.

**"… removed this PC."** Someone forgot this PC in the Mac's **Paired PCs**; the PC forgot that
Mac too. **Enter** pairs again (click **Pair a new PC…** on the Mac first).

**"Forgot … here. It did not answer: remove this PC in its Paired PCs too."** A PC that forgets a
Mac (F8, Delete) asks that Mac to remove the PC as well, when the Mac is on the network. When
it is not, or its app is older, remove the PC there by hand.

**"Pairing is closed on …"** The Mac does not know this PC yet, and it lets a new PC pair only
after someone clicks **Pair a new PC…** in the Mac app (for 2 minutes, or until one PC is paired).
Click it, then press **Enter** on the PC. If the PC was paired before, the Mac forgot it (or the
Mac app was reinstalled).

**The Mac says "An unknown PC ('…' at …) tried to connect."** A PC the Mac does not know tried
while pairing was closed. Nothing else happened: it got no request and no picture. If it is
yours, click **Pair a new PC…** and press Enter on that PC. A receiver older than this version
keeps trying every few seconds, so the line counts up; it pairs as soon as you open pairing.

**"Pairing closed after 5 failed attempts."** Five pairings in a row did not finish: wrong
codes, *Not my PC*, or a PC that gave up halfway. If that was not you, someone nearby may be
trying codes; open pairing again only when your PC is ready.

**"The Mac is busy pairing with another PC. Trying again…"** Another new PC is pairing with the
Mac, and the Mac pairs one PC at a time. Finish or reject that request on the Mac (or close the
receiver on that PC); this PC then gets its code within a few seconds.

**Switching Macs asks for a code every time.** Both receivers before D3 kept one pairing. Update
the receiver; from then on every Mac's pairing is kept (`receiver.log` lists them at start:
"N Mac(s) paired").

**"pairings.dat is from a newer receiver"** in `receiver.log`. A newer receiver wrote it, and this
one does not change it: it pairs, but saves nothing. Use the newer receiver again.

**"That code does not match the Mac's."** A digit was mistyped, or someone is between the two
machines. A new code appears on the Mac automatically; type the new one. If it keeps failing on
a trusted network, check whether another PC is also trying to connect.

**"Pairing was rejected on the Mac."** Someone clicked Reject. The list of Macs comes back:
choose the Mac again to send a new request, or another Mac. Cancelling the code on the PC also
leads back to the list ("Pairing with … was cancelled.").

**"The Mac app and this receiver are different versions."** Update both from the same commit.
Protocol 2 does not talk to protocol 1.

**Connected, but the screen stays on "Waiting for the picture".** Click **Start** on
the Mac. If capture is running and the Mac's screen is static, nothing is sent until something
changes; move a window.

**"Direct3D 11 could not be initialised" with HRESULT 0x887A002D in all three modes.** That
receiver was a Debug build. A Debug build asks Windows for the Direct3D debug layer, which only
PCs with the optional "Graphics Tools" have. The receiver now continues without it, but build
Release anyway (Debug is several times slower): delete the `build` folder, then
`cmake -B build` and `cmake --build build --config Release`, and run
`.\build\ExternalDisplayReceiver.exe`. Other HRESULTs in that message point to the graphics
driver; `receiver.log` has the details.

**Status card says "Graphics: compatible / software mode".** The GPU refused the full mode
(details in `receiver.log`). Everything works, with more latency (compatible) or much more CPU
(software).

**High latency or stutter.** Press F2 and see which stage dominates
([PERFORMANCE.md](PERFORMANCE.md)):
- **Decode (CPU)** in the FPS line means software decoding: check the `[Decoder]` lines in the
  log.
- **Network** spikes point to Wi-Fi. Regular hitches about once a second usually come from AWDL
  on the Mac (AirDrop, Handoff, Universal Control). [NETWORK.md](NETWORK.md) shows how to measure
  it (`tests/network/ping-spikes.sh`) and what to turn off. Also: 5 GHz, near the access point,
  or Ethernet on one side.
- **Display n/a** means the driver gives no frame statistics. Total is then measured to
  Present().

**The mouse lands in the wrong place.** Fixed in version 2: clicks are mapped through the
letterboxed picture. If it still happens, send `receiver.log` with `--verbose`.

**Colours look washed out (black is grey, white is dull).** That was a bug: the Mac sent video
range (16–235) and the PC showed it as full range. Fixed in smoothness step 4; update both apps.
The F2 overlay names the colours the stream uses (`full-range BT.709`).

**A line tears through the picture while scrolling.** "Present at once" is on (F5 or
`--present=immediate`): frames are shown without waiting for the refresh. Press F5 to go back
to presenting on the refresh (the default).

**Text on the status card or overlay is tiny or huge.** The receiver follows Windows' display
scale (Settings → System → Display → Scale). `receiver.log` shows what it found
(`DPI awareness: ..., screen at 150 %`). If it says `not DPI-aware`, Windows refused. Send the
log.

**The picture freezes for a moment, then continues.** A frame went missing, and the PC keeps
the last good picture until the Mac's keyframe arrives, usually within a few hundredths of a
second ([SMOOTHNESS.md](SMOOTHNESS.md), step 2). A single lost packet is normally rebuilt from
parity without any freeze (step 5). Freezes mean several packets of one frame were lost.
- The F2 `Loss` line shows how many packets were lost and rebuilt. If loss is high, see step 8
  of SMOOTHNESS.md (Wi-Fi setup).
- To check that the repair works at all, use `--simulate-loss=1` on a good network: the
  `rebuilt` count rises and the picture stays smooth.
- If `paced` is missing from the overlay's `Mac` line, the Mac app is older than step 5.

**Text on the PC looks soft or a little blurred.** Press **F2** on the PC. The first line ends
with how the picture is drawn ([ROADMAP R12](../ROADMAP.md#r12--retina-hidpi-virtual-display--done-112)):
- `1:1`: the Mac sends this screen's own pixels, as sharp as it gets. If text still looks soft,
  see the next entry (a busy Wi-Fi lowers the bitrate).
- `scaled x1.25` (or another factor): the picture is stretched to fit. The reasons:
  - The Mac app is older than 1.1.2, or *Sharp text* is off in its Settings → Picture.
  - The Mac's Settings say "Sharp text waits": Battery Saver, 120 FPS (the encoder needs its
    time, so it streams one pixel a point), or several screens that share the encoder.
  - The receiver runs in a window (F11): a window smaller than the screen is scaled. Full screen
    is 1:1.
- In the Mac's log, each screen says how it is streamed, e.g. `Screen of 'PC A' started:
  1920×1080 @ 60 FPS sharp, made smaller from 3072×1728 on the GPU (display 5, 1536×864 Retina
  @ 120 Hz)`. In `receiver.log`: `Picture 1920x1080 shown 1:1 at 1920x1080 in a 1920x1080 window`.
- Since 1.1.3 the Mac makes a Retina picture smaller itself (*made smaller from … on the GPU*).
  Without that phrase, ScreenCaptureKit scales it, as up to 1.1.2: an older app, a Mac without
  Metal (the log says `ScreenCaptureKit scales Retina screens`), or the app started with
  `EXDP_SCK_SCALING=1` (to compare the two).
- Coloured text (a code editor's colours, links): since 1.1.3 `receiver.log` says `Colour from
  brightness: on (lines fitted for 960x540 colour samples a frame)` once a picture arrives. `Colour
  from brightness is off: …` means the PC's graphics could not run it, and colour is drawn as up to
  1.1.2 (paler, softer coloured text); the rest of the picture is the same.
- A resolution picked in System Settings → Displays stays Retina: the app switches it to the
  Retina version of that size.

**The picture gets softer when the Wi-Fi is busy.** That is intended
([SMOOTHNESS.md](SMOOTHNESS.md), step 6). When packets start to wait in a queue on the way,
before any are lost, the Mac lowers the bitrate within a few tenths of a second. It raises it
again once the queue is gone. A softer picture that keeps up is smoother than a sharp one that
lags.
- F2: the `Net wait` line shows how long packets waited on the way and the verdict: `normal`,
  `hold`, or `overuse: Mac lowers the bitrate`. The `Mac` line shows the encoder's bitrate and
  its target (`enc 5.9/6.8 Mbps`).
- The Mac's log (menu 🔍 → Show Log) shows every cut and, once a second, the rises:
  `Bitrate down to 5980 kbps (overuse, queue 21 ms, loss 0 %, received 7900 kbps, link full at
  7960 kbps)`. `link full at` is what the network carried while it was full.
- `Net wait` says overuse again and again while the target is already low: the network is too
  slow or very busy. See step 8 of SMOOTHNESS.md.
- `--adapt=tiers` brings back the older behaviour (lower only after loss or a long RTT), to
  compare.
- To see it work on a good network: `--simulate-link=8000` (an 8 Mbps link with a 200 ms queue).
  The target goes below 8 Mbps within about 2 s, and `Net wait` stays at a few milliseconds.
- If the target never changes while `Net wait` says overuse, the Mac app is older than step 6:
  it ignores the PC's reports and keeps the tiers.

**No 120 FPS on a 120 Hz screen.** The Mac's window says why next to the preset
([SMOOTHNESS.md](SMOOTHNESS.md), step 7):
- `High streams 120 to this PC's 120 Hz screen`: choose the High preset.
- `the PC's screen runs at 60 Hz`: Windows runs the screen at 60. Change it in Settings → System
  → Display → Advanced display. `receiver.log` says `Screen refresh rate: … Hz`. Was the receiver
  started with `--max-fps=60`?
- `the PC has not said its screen's refresh rate`: the receiver is older than step 7. Update it.
- `the captured display refreshes at 60 Hz`: the virtual display has no 120 Hz mode. The Mac's
  log lists the modes it offers (`No 120 Hz mode (this display offers …)`). Create the virtual
  display again with High selected.
- `the encoder cannot keep up with 120 at this size`: this Mac encodes a frame of this size in
  more than 8.3 ms. On an M2 that happens at 2560×1440 and larger. Use 1920×1080 or 1920×1200
  for 120 FPS. The log line says how long a frame took.
- `receiver.log` shows `START_STREAM … @ 60 FPS` even when it then runs at 120. The PC's refresh
  rate arrives a moment after the stream starts, and the frame rate changes without a new
  START_STREAM. F2's FPS line shows the real rate.

**Two pointers, no pointer, or the pointer looks wrong.** Since step 1 of
[SMOOTHNESS.md](SMOOTHNESS.md), Windows draws the Mac's pointer. With F3 off you see Windows'
own arrow *and* the Mac's pointer: that is intended. Press **F4** (or start with
`--cursor=video`) to put the pointer back into the video. `receiver.log` says which mode the
Mac was told (`Telling the Mac: pointer drawn here / in the video`).

## Mac sender

### Quick answers (1.1)

- **After an update, Accessibility or Screen Recording is switched on but does not work:** macOS
  remembers them by the app's signature. From 1.1.1 the app clears its old entries itself at the
  first start of a new version, so macOS asks again: switch it on. Still shown as on and not
  working? Remove External Display there with −, and allow it when asked. Releases signed with
  the project's certificate keep both from version to version ([BUILD.md](BUILD.md)); builds from
  Xcode keep them too (signed with your Apple Development certificate).
- **Typing in the Mac app's Settings lands in Xcode:** fixed in 1.1.1 (an app run from Xcode had
  no right to the keyboard). Run it again from Xcode after `git pull`.
- **The Dock does not come to the PC's screen:** use full screen on the PC (**F11**), move the
  pointer to the very bottom and leave it there, or push on. The Mac then glides it a little along
  the edge (the PC stops reporting moves there) and pauses that screen's picture for about a third
  of a second, since macOS brings the Dock to no screen that is being captured (before 1.1.2 it
  therefore never came while the PC showed the screen). What the logs say:
  - PC (`receiver.log`): "Pushing at the bottom of the screen: passed on to the Mac (its Dock)",
    and "The taskbar lies over the picture…" when Windows' taskbar covers it. No such line: the
    pointer never reached the bottom of the picture (in a window it leaves the picture first).
  - Mac: "its capture pauses while the pointer reaches the Dock's edge", "rests at the Dock's
    edge", then "captured again after the Dock's pause (… ms without new frames)".
  - Mac: "An app is full screen on the display the Dock is on": macOS keeps the Dock there,
    whatever the pointer does. Leave full screen there, or switch that screen to a desktop
    (Control-← / →, or a swipe), then rest the pointer at the PC's screen's bottom again.
  - Mac: "the Dock did not come; the picture does not pause for it for a minute": something else
    kept it. Push at the bottom of the Mac's own screen once, then try again after that minute.
  Displays must have separate Spaces (System Settings → Desktop & Dock), as by default. With
  "Automatically hide and show the Dock" on, the Mac cannot tell which screen has the Dock, so the
  picture does not pause and the Dock does not move to a PC's screen (not measured further).
- **The resolution does not change:** choose it beside the PC's screen in the Mac's window (or in
  System Settings → Displays for that screen). Mirrored, the screen that leads sets it (*Optimize
  for*): the menu sets the PC's, or the Mac's own when optimized for this Mac.
- **No "Optimize for" in System Settings:** it shows while a PC's screen mirrors the Mac's (Mirror
  in the app, or "Mirror for Built-in Display" in System Settings), on 1.1.1 or later; 1.1's Mirror
  made no screen for the PC. The app has the same choice beside Mirror, and each follows the other.
- **The PC is on another network:** see *From another network* in [INSTALL.md](INSTALL.md).
- **"That is not this Mac's password":** capital letters count; spaces at either end do not. After
  five wrong ones the Mac takes none for a minute, then 5, 15, 60 minutes; the Mac's window says so.
  Forgot it? Set a new one on the Mac.

**Mouse and keyboard from the PC do nothing.** Accessibility permission is missing (logged as a
warning at start). System Settings → Privacy & Security → Accessibility: add the app, then
**restart it**. A rebuilt development copy can lose the permission even though it is still
listed (each build is signed differently): remove it from the list with −, add it again, and
restart it.

**"Permission denied" / no displays.** Screen Recording permission: System Settings → Privacy &
Security → Screen Recording, then click ↺.

**No pairing request appears.**
- Pairing must be open: click **Pair a new PC…** (2 minutes, or until one PC pairs), then press
  **Enter** on the PC. A Mac with no PC paired yet is open without the click.
- The receiver may already be paired: check the "Paired PCs" menu.
- After *Forget*, the receiver has to pair again (with pairing open).
- Five pairings that did not finish closed pairing: click **Pair a new PC…** again.

**"Refused: a connection from … sent … before proving who it is" in the security events.** A
device sent something other than the handshake before proving who it is: a port scanner, a
broken program, or someone trying. The Mac closed the connection; nothing else happened. Once a
minute per address at most, with the number held back.

**"Refused: … failed 5 times in a minute and waits 30 s".** Five handshakes from that address
failed within a minute (wrong keys, broken messages, codes never finished). It waits 30 s before
the Mac reads it again; PCs that show or wait for the display are not affected. If it is your
PC: check that it is paired (its pairing may have been forgotten here).

**"Refused: ‘…’ at … did not prove its key".** A PC that says it is paired could not prove the
key: it lost its pairing (reinstalled, its files deleted), or it is not that PC. It is asked to
pair again; that needs **Pair a new PC…** and the code.

**"Closed: a message from ‘…’ failed authentication" / "got an unencrypted message after its
proof".** Something between the PC and the Mac changed the connection, or it was damaged. The Mac
ended it; the PC reconnects by itself. Often on a network you trust: look for a proxy or security
software that rewrites traffic.

**"Port 9876 is used by … This Mac listens on port 9877 instead."** Another program listens on
the app's usual port. The Mac uses the next free one and announces it, so PCs find it by
themselves; a typed address needs the new port (the Mac shows it while it waits for PCs). Quit
that program, then Stop and Start, to get 9876 back. "Another program"
without a name: it belongs to another user (or the system).

**Starting the app again only brings its window to the front.** One copy runs per Mac user: a
second start (the Xcode build while the installed app runs, or the other way round) shows the
first one and ends. For a second Mac on this Mac, use `tools/second-mac.sh` (its own data, name
and port).

**The virtual display does not appear.** It uses a private macOS API; see
[ARCHITECTURE.md](ARCHITECTURE.md#virtual-display). Look for `[Display]` errors in
`sender.log`. Capturing a physical display still works.

**Windows are gone after a PC left, or the pointer disappears off an edge.** Since
[SCREENS.md](../SCREENS.md) S2 a PC's screen goes when the PC leaves, and its windows are moved to
the Mac's main screen first — with Accessibility allowed. Without it macOS puts them on a desktop
Space that may not be showing: find them with Mission Control. (Before S2, *Remove* left the
virtual display behind, invisible, until the app quit.)

**A PC says "… is showing all the screens it can" (the Mac is full).** The Mac shows four screens,
or the screens already need all the encoder can carry (large screens: the Mac's list says "encoder
up to …%"). The PC gets a screen by itself as soon as one is free. To make room: in the Mac's list,
**⋯ → Stop this screen** for a PC that does not need its screen now (it connects again with Enter),
or quit the receiver on a PC; a PC that only watches another screen (F6) still holds its own. **One
PC at a time** in the Mac's window shows one screen in turn instead.

**My PC's screen is missing.** Look at the Mac's list of screens:
- *Not listed, the PC shows "… is showing all the screens it can"*: the Mac is full (above).
- *Not listed, the PC shows "… stopped this PC's screen"*: someone chose *Stop this screen* on the
  Mac; Enter on the PC connects again.
- *Listed, "starting…" for long*: the screen could not be made or captured; the window's line says
  why ("No screen for ‘…’: …"). Screen Recording must be on for the Mac app.
- *Not in System Settings → Displays*: the Mac makes a PC's screen only while that PC is connected
  (and keeps it 30 seconds after the PC lost its connection). *One PC at a time* makes one screen
  for all.
- *The picture froze*: this Mac's display went to sleep (it comes back when the display wakes), or
  the PC watches another screen (F6 → this PC's own screen).

**A PC says "Watching: ‘…’ uses the mouse and keyboard".** One PC at a time uses the Mac's mouse
and keyboard ([SCREENS.md](../SCREENS.md) S3). Press **F9** on this PC to ask for them. Its mouse
and keyboard do nothing on the Mac until then: that is on purpose.

**F9 does nothing, or the PC says something else.**
- "Asking …'s user …": that PC is set to **F9 asks me first** — answer on the Mac (*Give them*).
  No answer in a minute counts as *Keep them*.
- "…'s user kept the mouse and keyboard with ‘…’": they said no; F9 asks again.
- "View only": that PC is set to **never (view only)** in Paired PCs.
- "…'s app is older": update the Mac app; until then control moves only when the PC that has it
  leaves.
- Nothing at all: F9 counts only over a Mac's picture, and not in the first 0.75 s after control
  moved (so two people pressing F9 at once do not throw it back and forth).

**The other PC took the mouse and keyboard while I was typing.** It is set to **F9 takes them**.
On the Mac set it to **F9 asks me first** (Paired PCs), or press **F9** to ask for them back; the
Mac's notice also has **Give back**.

**Typing goes to the wrong window after F9.** The focus goes to the window in front on the screen
of the PC that has control — with Accessibility allowed for the Mac app. Without it only the
pointer moves: click the window you want.

**F6 shows the list of Macs, not the Mac's screens.** Watching other screens
([SCREENS.md](../SCREENS.md) S4) needs: *May watch other screens* for this PC on the Mac (Paired
PCs), *A screen for each PC* on the Mac, this PC showing a screen of its own (not waiting for
room), and both apps of this version or newer.

**The screen I want to watch is not in F6's list.** Only PCs whose app is of this version or newer
are listed (their users are told who watches), and not a PC set to show the Mac's screen (watch the
Mac's own screen instead). A PC that lost its connection is listed again when it is back.

**"This PC's connection is too slow for ‘…’'s screen".** That screen's bitrate follows the slowest
PC that shows it, but never below half of what its own PC's link carries: a watcher far below
that for 5 seconds goes back to its own screen, so that the others keep a good picture. Move
closer to the Wi-Fi, use a cable, or let the slower PC watch when fewer others do.

**"‘…’'s screen is gone".** The PC whose screen you watched left (or did not come back within 30
seconds). You see your own screen again; F6 lists what there is now.

**A PC watches my screen and I did not want that.** It is listed on your PC ("‘…’ is watching this
screen", F2) and in its security record, and on the Mac. On the Mac, switch off *May watch other
screens* for that PC (Paired PCs): it shows its own screen again at once.

**The Mac went to sleep while the PCs only watched.** Check the switch **Keep this Mac awake** in
Settings (⌘,; on by default). With it on, `pmset -g assertions` lists "External Display:
PCs connected" while a PC is connected. A closed lid still puts a MacBook to sleep: keep it open.

**The PCs' pictures froze when the Mac's screen went dark.** While this Mac's displays sleep, macOS
gives the PCs' screens no picture (measured: no frames at all). The app keeps the display on while
a PC shows a screen, unless *Keep this Mac awake* is off; the lock key, a hot corner or the lid
still put it to sleep. When the displays wake, every PC's picture comes back by itself within a
few seconds, on the same screen, with its windows (the log says "capturing … again").

**One PC's picture pauses for a moment when another PC leaves.** When a PC's screen goes, macOS
may stop the capture of another screen too, for no reason the app can see. The app starts that
capture again on the same screen within a moment (the log says "capturing again"); its windows
stay where they are.

**The Mac's screen no longer locks by itself.** While a PC shows a screen, the app keeps this
Mac's display on (see above), so the "after the display turns off" lock never starts. Lock it with
⌃⌘Q when you leave it, or switch off *Keep this Mac awake* in Settings (then the PCs' pictures stop
when the display sleeps).

**"Move the front window" moved nothing.** The window line says why: no window in front (click the
window first, then use the menu bar's External Display menu: it keeps that app in front), no
Accessibility for the app, or an app that does not let its window move (a full-screen window: leave
full screen first).

**A PC says "… stopped this PC's screen".** The Mac's user chose *Stop this screen*. Press Enter on
the PC to connect again. An older PC says "… did not allow this PC" instead (the same, Enter).

**A PC's screen has the wrong size.** The PC says its screen's size when it connects and when its
window moves to another monitor. A receiver older than S2 says none: its screen gets the size
chosen in the Mac's Settings (*Size for older PC apps*).

**Battery drains fast.**
- Use the **Battery Saver** preset (30 FPS, ≤ 12 Mbps).
- Keep "Preview while streaming" off.
- A static screen costs almost nothing on either side.
