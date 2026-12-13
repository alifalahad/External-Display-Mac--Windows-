# Testing

## Automated tests

| Suite | Runs on | Covers |
|---|---|---|
| `mac-sender/Tests/ExternalDisplayTests` (XCTest, 221 tests) | Mac | wire layout and malformed input, CRC, version; crypto vectors shared with Windows, invalid keys, tampering, nonce counters; pairing storage (0600, reload, forget, v1 removal) and approval rules; adaptive quality (hysteresis, presets, clamping); rolling statistics; input mapping (clamping, key codes, live display bounds); hardware encoder (keyframes, SPS, timing prefix room, no periodic keyframes, full-range BT.709 output, a frame after stop() dropped without making a new session, 1.1.2); capture settings (NV12, BT.709, queue depth); loss repair (parity bytes against vectors computed independently, every single loss rebuilt, parity header layout, pacing schedule); bitrate that follows the delay (cut to 85 % of what a full link carried, only after two overuse reports in a row, only 15 % of the target while the encoder sends little, only its video share, no cut for a queue that emptied again or a radio pause, the floor, slow and fast rises only while the encoder uses its bitrate, heavy loss, limits, the RATE_FEEDBACK layout shared with Windows, the switch from the tiers); frame rate (120 FPS only for High, a 120 Hz PC screen, a 120 Hz display and an encoder that keeps up; the virtual display at 120 Hz but on Battery Saver (R12); the window's reason; a slow encoder judged over two seconds with the M2's measured times; RECEIVER_CAPS bytes shared with Windows; an encoder switched to 120 without a new session); pointer: payload bytes shared with Windows, bitmaps from real macOS cursors (size, hot spot, orientation, premultiplied), size cap, drawn as large as macOS draws it (Accessibility's pointer size, a shaken pointer: 1.1.2), WindowServer's scale read, which moves are reported (echoes, other displays); identity (D2): the extended HELLO and KEY_EXCHANGE bytes, their transcript, code and keys (shared with Windows, computed a third time independently), hostile records (cut, repeated, wrong lengths, bad UTF-8, random bytes), names cleaned of control and direction characters, this Mac's ID created once and kept when the computer is renamed, a chosen name, tags for paired PCs with the same name, a second copy's port, folder and log; who may connect (D4): 8 unproven connections at once, the oldest silent one making room, 100 half-open connections and then a real PC, 5 failures in a minute pausing that address for 30 s (and forgotten after a minute), the deadlines (HELLO 3 s, handshake 10 s, a pairing on screen 120 s), what a proven PC gets (show, replace itself, wait, busy), the DISPLAY_STATE bytes shared with Windows; pairing only when asked for (D5): closed until opened, 2 minutes, open until paired on a fresh Mac, closed by one pairing, by five failed attempts, by the user, opened again from scratch; the queue of new PCs (in order of arrival, also when a later one comes back first, a PC that does not come back loses its place, its address is part of its place, at most 4); what each PC may do (D6): the file of D5 loads with today's behaviour, an older app still reads the new one, permissions, the Mac's name for a PC and its last connection survive a restart, renaming back to its own name, pairing again keeps them, the PERMISSIONS/ACCESS/DISPLAY_STATE bytes shared with Windows; what a PC can type when it cannot find the Mac (D7: its IPv4 addresses, link-local last, its .local name, the port of a second copy); several devices (D8): the display kept for the PC that lost its connection (it shows again, another PC waits, one before D4 is busy, nothing kept when someone shows it), two PCs with one name tagged in every message (the Mac's own name for a PC counts, a long name still fits 63 bytes with its tag) and in the pairing request, the port another program holds (on every address, on one address only, the holder named, the next of ten, never past the last port), the app started twice (a second start of the same copy is told the first one's process, a test copy has its own lock, the next start after the first quit runs), the wanted-Mac record's bytes shared with Windows; attacks (D9, `AttackTests`): only the handshake before the proof, both ways (every byte value); every bit of HELLO, KEY_EXCHANGE and KEY_REVEAL changes the transcript; nothing may follow KEY_REVEAL or PAIR_CONFIRM; failures from 20,000 addresses stay bounded and the pause still works; log files at their limit while running, the newest lines kept; the security record (a name cannot forge a line, one line a minute per address with the number held back, bounded keys, its size); a screen for each PC (SCREENS.md S2, `ScreenPlanTests`): a PC's logical size (pixels ÷ scale, within the virtual display's limits, aspect kept, even numbers; the Mac's size when it says none), serial numbers from device IDs (SHA-256 computed apart with `shasum`, never 0, never twice), the frame rate when screens share the encoder (S1's measurements: 2 × 1080p60, 3 × 1080p60, 4 × 1080p at 45, 120 FPS only alone), who gets a screen (room, the encoder, screens kept for PCs that dropped; with one screen exactly D4 and D8), where the windows of a screen that goes are put, the RECEIVER_CAPS and DISPLAY_STATE 7 and 8 bytes shared with Windows, the "shows this Mac's screen" setting in a D6 file; one PC controls (SCREENS.md S3, `ControlTests`): F9 at once, asking first, never (view only), with no screen; control free when nobody has it, when its PC lost its connection, after the time set without its input, never by time; who has control when the screens change (kept while its PC reconnects, passed on when it leaves for good or is made view only, view-only PCs never, one PC at a time: it follows the display); the CONTROL_REQUEST and CONTROL_STATE bytes shared with Windows; the new setting read from an older pairing file; which window gets the keyboard focus (the front normal window on that screen, not menu-bar items, tiny helpers, invisible windows or one mostly on another screen) and the middle of a screen; watching another screen (SCREENS.md S4, `WatchTests`): which screens a PC may choose (not its own, not one whose user cannot be told, not a PC that shows the Mac's screen; the Mac's own), every answer to a request (own, watch, refused without the right whatever it asks for, unavailable for an unknown number, one PC at a time or a PC without a screen of its own), the bitrate that follows the slowest watcher but never goes below half of the owner's (or of the fastest watcher without the owner), a watcher at 20 % loss reported too slow once after 5 s below that while another is not, a short trouble not reported, keyframes merged at 300 ms and never dropped (100 ms with one PC), the SCREEN_LIST, WATCH_REQUEST, WATCH_STATE and SCREEN_WATCHERS bytes shared with Windows (a newer kind ends the list, a list cut short, five watchers with four names), the setting off in an older pairing file; the hub (SCREENS.md S5, `HubTests`): when the Mac stays awake (a PC connected, a screen kept for one, the switch off) and when its display stays on too, the real IOKit assertions taken and let go by name (also when the object goes), where a window sent to a screen goes (the middle, made smaller to fit with a margin, negative coordinates), the list of screens drawn at the window's minimum width (two lines a screen, nothing squeezed; `TEST_RUNNER_EXDP_RENDER_DIR=<folder>` saves screens.png), the encoder's load, ACCESS 3 and feature bit 8 shared with Windows; two monitors on one PC (S6, `TwoMonitorTests`): screen keys, a second connection that replaces only its own, where the second screen goes and when both move together, the HELLO, KEY_EXCHANGE and RECEIVER_CAPS bytes (shared with Windows), neither of a PC's own screens in its list; pairing with a password (`PasswordTests`: RFC 9380's vectors, an independent script's values shared with Windows, both sides agreeing only with the same password, shares that are no point, the pause after five wrong ones growing to an hour, the verifier kept 0600 and never the password, letters typed in two forms); resolutions and the Dock (`DisplayFollowTests`: the sizes a PC's screen offers for each shape, a pointer at the Dock's edge held there about two seconds and glided along it, not one passing by, again once it left; the PC's pushes meanwhile move the glide instead of pulling the pointer back, a push after a glide starts another; 1.1.2: the pointer waits two points inside the edge until its screen is ready, then goes onto it as the PC's move would have (also on the left edge), and glides anyway if its screen never says so; the screen's capture paused for the Dock only when the Dock must come from another display — not when it is there, not when it hides itself, not with one Space across the displays, not while an app is full screen where the Dock is —, captured again 0.25 s after the pointer reached the edge or as soon as the Dock is there, a second pause not while it comes, a Dock that did not come within 1.5 s (or a capture that never stopped) meaning no pause for a minute, the pointer leaving the edge ending the pause; this Mac's Spaces read); Mirror as macOS mirrors (`MirrorTests`: who leads for each *Optimize for* — this Mac, a PC, a PC that left, any PC —, what to change from every state, off before on, this Mac's display let go only of a set with a PC's screen, never of a projector's; what System Settings mirrors read back as the app's settings — Mirror, Extend, one PC's own setting, *Optimize for*; this Mac's resolutions as System Settings lists them: a MacBook Air's measured modes, a monitor without HiDPI); permissions after an update (`PermissionRefreshTests`: an entry reset only when the code changed and that permission is not in effect, also after a version that never noted its code; the code hash is the running code's signature); sharp text (ROADMAP R12, `SharpTextTests`): which screens are drawn as Retina (1.1.2: every size up to what macOS takes — the PC's own, its pixels one to one, more space than its pixels; not 3840×2160, not for an older receiver), every resolution streamed at the PC's pixels, the size each streams at (the PC's pixels from a Retina picture, never more than the display has nor than the PC shows, Mirror's other shape fitted between bars, an older receiver's points), sharp only where it costs no frames (one screen at 60 FPS; not above 60, not on Battery Saver; four 1920×1080 PCs at 125 % light, three sharp; a large PC at 60), at most 1920×1200 worth of pixels and never fewer than light (2560×1440 at 150 %, 2880×1800 at 200 %, a 4K PC at 150 % light), which mode macOS gets (Retina when asked and offered, else 1×, else another rate), maxPixels made for the Retina sizes within the limit; clarity (1.1.3, `FrameScalerTests`): the Lanczos filter that makes a Retina picture as small as the PC's pixels — every pixel itself at the same size, widened by the ratio so that every source pixel counts (1.6, 2.67, 2 : 1), weights summing to one, brightness samples in their place and symmetric at 2 : 1, colour samples where H.264 and the PC expect them (beside every second brightness sample, between two rows); the weights as the shaders' half floats on every Mac (by hand, as Float16 is missing on Intel: exact values, rounding to even, the range's edges, and on Apple Silicon every weight and a sweep equal to Float16's); on the GPU: a flat picture stays flat, every plane within one level of the same filter in doubles on the CPU, the colours described as ScreenCaptureKit's frames are (BT.709, chroma location left), only shrinking is its job (no other size taken) |
| `PipelineMetricsTests` (102 checks) | any OS | clock sync, latency stages, percentiles, jitter, rates and drops, keyframe counters, queuing delay, benchmark files, overlay text (with the screen's refresh rate), payload layout |
| `AppLogicTests` (423 checks) | any OS | command line, status card texts (the list of Macs as rows, the countdown, F6 in every phase of a session), the list of Macs ([DEVICES.md](../DEVICES.md) D1: the Mac used last first, then by name; the highlight stays on its Mac while others come and go; one Mac chosen after 1 s; the last-used one among several after a 3 s countdown that any key stops; none used before: wait; after F6 nothing by itself; a mouse passing by does not stop a countdown, a click beside the rows does nothing; a number only chooses a Mac that has it, and is not kept for later; more than nine: scrolling, Page Up/Down, Home/End; one choice only; D2: the names chosen on the Macs, two with the same name tagged with the start of their IDs, the Mac used last found by its ID after it was renamed, another Mac with its old service name is not it, two answers claiming its ID shown with their addresses and not chosen by themselves, the highlight following a renamed Mac; D3: paired Macs first, the countdown only for a paired Mac, never by itself to a new Mac while a paired one is listed, Delete only for a paired Mac, the "pair again?" and "forget?" cards; D4: "… is showing on ‘Office PC’. Press Enter to move the display here.", "The display moved to ‘B’. Enter = bring it back.", the display free, a PC without a name, "busy pairing with another PC" only while connecting again; D5: "Pairing is closed on …" with Enter and F6; D6: waiting for Allow, not allowed, removed, asking for and kept display, Paired Macs (F8) with last used and "on this network", the view-only notice; D7: typed addresses (IPv4, name.local, a port) and their mistakes, the PC's own networks first, remembered addresses (newest first, at most four), a paired Mac listed by its last known address, the exact help for no network, a Public network, a firewall rule (1.1.1: and what Tailscale on this PC still needs for a Mac on another network: install, sign in, connect, or a Mac signed in to it); D8: the Macs that answer on this network first, at the office the office Mac chosen (with a countdown of its own) and never home's last address, at home home's, both on: the one used last, discovery blocked: home by its address, then without it the office Mac, every one tried: the user chooses until one answers, a friend's Mac never by itself, the list's tag kept for the chosen Mac, "another PC named ‘PC A’ (3f2a)", "‘PC A’ lost its connection"; S2: "… is showing all the screens it can" without a key to press, the watching notice, the mouse and keyboard back when the PC that had them left; S3: every notice about the Mac's mouse and keyboard — watching with "F9 = ask for them", taken from this PC, asking the Mac's user, kept with another PC, its PC lost its connection, nobody, already here, a Mac whose app is older, without a Mac name); S4: F6's list of screens (this PC's own, another PC's with its size, control and watchers, the Mac's own, other Macs; the highlight; "they work on the screen it shows" for the PC in control), every notice about watching (showing a screen, the Mac's own, its own again, refused, switched off, gone, too slow, unavailable, without a Mac name), who watches this screen (nobody, one, two, three, four named and more), F2's line; S5: "… stopped this PC's screen" with Enter (and D6's card as before, without a Mac name), `address:port` on the command line, mouse mapping through letterbox/pillarbox, a picture of the window's own size drawn 1:1 on whole pixels and a scaled one on whole-pixel edges (R12), UTF-8, logging levels/file/rate limit, replay window, keyframe gate (hold, ask, retry, 300 ms limit, late/duplicate frames, renumbering); the second monitor (S6): which monitor, its side and offset in the first's points (scaled laptops, corners, three monitors), when the second screen opens and closes, F10's notices, its card; log lines tagged per screen |
| `DiscoveryTests` (77 checks) | any OS | mDNS answers recorded from macOS (a D2 Mac's answer with its TXT record: ID, name, versions and port 9886; two Macs in one packet, an announcement with other services, goodbyes) and built ones: a Mac with two addresses, a Mac that moved, names with dots and apostrophes, names in other cases, other services ignored, a goodbye in the same answer, silence (gone after 10 s, back when it answers, only the silent one leaves); damaged and hostile packets (cut at every byte, pointer loops and forward pointers, label types, names over 255 bytes, odd record lengths, huge counts, 3000 random mutations): no crash, no loop, nothing invented |
| `IdentityTests` (84 checks) | any OS | handshake extensions (D2, and D8's wanted Mac): the same bytes as the Mac's, hostile records (cut anywhere, repeated, wrong lengths, overlong UTF-8, surrogates, 5000 random inputs), names cleaned (control and direction characters, line breaks, length cut between characters, bad UTF-8 as U+FFFD, emoji kept), Mac IDs in hex; `receiver-settings.txt` (0.1.0's file, new keys, unknown lines kept, a value cannot add a line); `pairing.dat` text (a 0.1.0 file opens, 0.1.0 reads the new one); S6's monitor and macFeatures records (the Mac's bytes, wrong lengths) and `second_screen=1` |
| `PairingTests` (64 checks) | any OS | every paired Mac (D3): the store written and read back, damaged records skipped and the rest kept, a newer version's file left alone, 50 Macs, the update from 0.1.0 and D2 (attached to the Mac it works with), device IDs per Mac, and every decision after KEY_EXCHANGE (stored key, ask first, no key here, reconnect once with the Mac's own device ID, Macs without an ID); deciding never changes the store |
| `SecureChannelTests` (124 checks) | Windows | CNG self-test, HKDF (RFC 5869), HMAC (RFC 4231), ECDH/key schedule/AES-GCM against the Mac's vectors, replay and forgery rejection, DPAPI; the extended handshake (D2): bytes, transcript, code and keys against the Mac's, a new Mac answering a 0.1.0 PC, one bit of the ID changed → other keys, the Mac's proof fails; `pairings.dat` (D3): 0.1.0's sealed `pairing.dat` brought over, attached, a second Mac, pairing again with its own device ID, sealed with DPAPI and read back, forgetting saved, a damaged file |
| `PointerTests` (82 checks) | any OS; Windows for the cursor part | pointer payloads and RECEIVER_CAPS with the PC's screen (S2) and a second monitor's place (S6) (the Mac's bytes), hostile input, resampling, placement through the letterbox, which pointer shows when (F3, F4, Mac or PC moved last), building the Windows cursor |
| `NetworkTests` (154 checks) | any OS | DISPLAY_STATE and TAKE_DISPLAY (D4), PERMISSIONS, ACCESS and FORGOTTEN (D6), DISPLAY_STATE 7 and 8 (S2), CONTROL_REQUEST and CONTROL_STATE (S3, never before the proof or in plaintext), SCREEN_LIST, WATCH_REQUEST, WATCH_STATE and SCREEN_WATCHERS (S4, the same), ACCESS 3 (S5): the Mac's bytes; loss repair: parity bytes identical to the Mac's, frame assembly (any order, duplicates), repair of every single loss, bursts up to the group count, the last fragment, unrepairable groups, hostile headers, late frames, numbering restarts, the loss simulator; the delay monitor (queuing delay whatever the clock offset, overuse/normal/hold, a draining queue is not overuse, the link's capacity only while it was full, a keyframe's burst, spikes filtered, a lasting route change, the rate at a stream start, loss, the RATE_FEEDBACK layout); the link simulator (rate, queue, tail drop, packets held until they leave the link, in order, radio pauses) |
| `SecurityTests` (160 checks) | Windows | D9, the threat table's rows a unit test can settle: only the eight handshake types before the proof, both ways, the mirror of the Mac's rules (every byte value); every bit of the handshake changes the transcript; bytes moved from HELLO to KEY_EXCHANGE hash the same but are refused (the flag and the Mac's key out of place, for every length); `receiver.log` at its limit while running (newest lines kept, a file too large at start rotated); `security.log` (no forged lines, one line a minute per address with the number held back, 5,000 addresses bounded, its size, off when not set); a flood of 3,000 made-up Macs and 2,000 hosts: at most 64 and 256, and a Mac that keeps answering stays |
| `SystemTests` (13 checks) | Windows | D8: one receiver per Windows session (the first runs, a second start is told, the next runs once the first is gone), the video port (the usual one when free, the next one beside another receiver, never a share with a program holding it the old way, any port when all ten are taken, the note names the holder) |
| `DisplayTests` (97 checks) | any OS; Windows for the DPI, refresh-rate, screen-size and shader part | swap chains tried per renderer mode (tearing, waitable, fallbacks), when a present may tear, per-monitor DPI awareness, scaled lengths/fonts/frames; stream colours: SPS parsing (the Mac encoder's real bytes and constructed variants), YCbCr→RGB per range and matrix; where the colour samples sit (R12: H.264's chroma location from the SPS, 0 when not said, and the shader's shift for each); colour from brightness (1.1.3, `ChromaFromLuma.h`): text of one colour on another gets each pixel's own colour back exactly, flat brightness or two colours of one brightness or colour that does not follow brightness leave the bilinear colour, blue on black (the steepest real line) kept, steeper ones limited, the result always a colour; every video shader (1:1, bicubic, the line-fitting pass, both with colour from brightness) compiled with D3DCompile for every feature level (Windows) |
| `tests/integration/run-loopback.sh` | Mac + MinGW + Wine | the real Mac sender (synthetic 720p60 frames, real VideoToolbox) ↔ the real Windows receiver networking (Windows build under Wine), on test ports: new pairing, paired reconnect, impostor key, wrong code, rejected pairing; encrypted streaming, timing, start codes, clock sync, statistics; pointer drawn by the receiver (real pointer image, a scripted path checked point by point, switched off and on, nothing sent unless asked); keyframes only on request (a frame dropped on purpose must be noticed and repaired by the Mac's keyframe within 300 ms; no periodic keyframes); colours (the harness feeds full-range NV12 like the app; every keyframe's SPS must say full-range BT.709); loss repair: `lossy` (1 % of the packets dropped on purpose; parity must rebuild ≥ 80 % of them and ≥ 97 % of the frames arrive) and `lossy-nofec` (the same without parity or pacing, for comparison); the Mac's pacing spread reported in SENDER_STATS; bitrate that follows the delay: `narrow` (an 8 Mbps link with a 200 ms queue in front of the receiver, the Mac starting at 20 Mbps: it must go below the link within 3 s, keep the queue under 40 ms on average and deliver ≥ 90 % of the frames) and `narrow-tiers` (the same with the old loss/RTT tiers, for comparison); `pauses` (a nearly idle desktop over a fast link that stops for 100 ms every second, like AWDL on a Mac: the bitrate must stay above 60 % of the start); frame rate: `fps120` (the receiver says its screen runs at 120 Hz: ~120 FPS, captured 7–9.5 ms apart, the Mac capturing and encoding at 100+ FPS), and every other run says 60 Hz and must stay at ~60 FPS; identity (D2): every session checks the Mac's ID and name, verified and stored with the pairing; through `mitm-proxy.py` the handshake is changed on the way — one bit of the Mac's ID (`tampered-id`), the identity removed and the flag cleared (`stripped`), the PC's HELLO extension removed (`stripped-hello`) — and no session may result; `EXDP_MAC_REF` / `EXDP_PC_REF` build one side from an old commit (67fa29b = 0.1.0) to check that old and new still pair and reconnect; every paired Mac (D3): two pretend Macs with different keys, A → B → A without a code, a pretend Mac with A's ID (no key; a wrong key) gets no code and no session and A's record stays, B forgotten while A stays, A forgetting the PC leads to a question and a new code; more than one PC (D4): "PC A" and "PC B" pair with a fresh Mac, then `d4-handoff` runs them in one process — while A shows the display, an empty connection, random bytes, a HELLO of random bytes, an unknown PC (gets a pairing request, never types the code; a second new PC meanwhile is told "busy" before any code and gets its code once the first has gone), 100 half-open connections and the paired PC B through them: no gap over 100 ms in A's frames, B connects and waits ("in use by PC A") with no video; B's Enter moves the display (A told "moved to PC B" and gets no more video), the Mac's Move back (the harness clicks it: `EXDP_MOVE_BACK=1`) and A's Enter bring it back; A's drop seen by the Mac (FIN) and not seen (a new connection while the old one looks alive) both show again within a second; `d4-reconnect` times the two drops five times each, also against the Mac before D4 (`EXDP_MAC_REF=9aedec7`); with `EXDP_OLD_PC_REF=67fa29b` an old receiver pairs (`d4-old-pair`), then is turned away as busy while A streams and retries quietly (`d4-old-busy`); pairing only when asked for (D5, `d5-pairing`): on a fresh Mac the first PC pairs without a click, then an unknown PC gets no request and waits for Enter, "Pair a new PC…" and Enter pair it, two unknown PCs at once get one request at a time in order ("Not my PC" for the first, the second cannot use its code), five wrong codes close pairing and so does its time; with `EXDP_OLD_PC_REF` a 0.1.0 receiver retries quietly while pairing is closed and pairs once it opens (`d5-old-closed`); what each PC may do (D6, `d6-rights`, the test acting as the Mac's user through a command file): an allowed PC's clicks and clipboard arrive, a view-only one's are dropped and counted (nothing arrives), "ask each time" (waits, Not now, waits for Enter, Allow), "ask before it takes the display" (kept, then moved), forgotten on the Mac (told and disconnected within a second, it forgets the Mac too), a PC that forgets the Mac (a goodbye removes it there), the connection notice; `d6-restart`: both lists after both apps start again; when the PC cannot find the Mac (D7, `d7-address`; discovery is off in every run): a typed address pairs and streams and is remembered with the pairing, the next start connects on it without typing or a code, a Mac with an address that never answers listed first is reached on the other within 3 s, a name is resolved; several devices (D8): `d8-ports` (another program holds the Mac's TCP port and the PC's UDP port: the Mac moves on and names the holder, the video comes on another UDP port, a second receiver gets its own) and `d8-two-by-two` (two Macs and two PCs: pairing all four ways, two pictures at once, each PC to the other Mac without a code, both PCs vanishing at once with the other one back first, a PC whose user quits, the kept display running out, the Mac sleeping with two PCs waiting, two PCs named alike, an address that is the other Mac's now, waiting for a closed, a busy and a missing Mac counted); attacks (D9, `d9-attacks`): every row of the threat table that two apps on one computer can play, with a relay in the middle and a pretend Mac (the table below); afterwards no log may hold the clipboard text, a code or a key; a screen for each PC (SCREENS.md S2; every run before has one PC at a time, `EXDP_MAX_SCREENS=1`, and must behave exactly as before): `s2-screens` (three PCs pair, each gets a screen of its own at its size — B's logical size, drawn as Retina and streamed at its 1920×1200 pixels (R12), C before S2 the Mac's size — only A's input reaches the Mac, the others' is dropped and counted; C behind a link that loses a fifth of its packets causes no gap over 100 ms for A or B; A drops: its screen and (S3) the mouse and keyboard are kept for it; A comes back to its screen with them; A leaves: its screen goes at once and B gets the mouse and keyboard) and `s2-full` (two screens at most: a new PC is told the Mac is full, one before S2 "in use by PC A, PC B", Enter moves nobody, and when A leaves the PC that waited first gets a screen); one PC controls (SCREENS.md S3, `s3-control`, control free after 3 s): A and B take control at once with F9, C asks first; only the PC in control has its input and clipboard taken, the others' are dropped and counted; F9 on B moves control within 50 ms (about 11 ms here) and the Mac's notice offers Give back, which works; the Mac's user keeps control from C, then gives it; free after a pause (A, set to ask first, takes it without a question); kept for A while it reconnects (nobody's input taken meanwhile) and A has it again; A drops again and C, set to ask first, takes it at once; C leaves: the PC that has shown its screen longest, B, gets it; B made view only: A gets it, B's F9 changes nothing and the refusal is in the security record; every move in the security record; no PC's frames show a gap over 100 ms (26–28 ms here); watching another screen (SCREENS.md S4, `s4-watch`, four PCs): B without the right asks anyway and is refused (in the security record, nothing made); B, C and D may watch: their lists hold A's screen (its size, that A has control), each other's and the Mac's own, never their own; B, C and D watch A's screen: its size, then its frames within 500 ms (12–32 ms here), A told who watches, the Mac's window and security record too; for 8 s B and C get every frame A gets (480–481) with no gap over 100 ms (at most 34 ms here) while D loses a fifth of its packets; A's screen streams at no less than half of A's own bitrate meanwhile (exactly half here, 12.3 of 24.5 Mbps), D is told it is too slow (after 10 s here) and shows its own screen, and the bitrate is A's again; B takes control while it watches: its input lands on A's screen, then back on its own screen on its own; C watches the Mac's own screen, made for it and stopped after; A leaves for good while C watches it: C is told and shows its own screen; A's frames never show a gap over 100 ms (at most 51 ms here); the Mac as a hub (SCREENS.md S5, `s5-hub`, three PCs, C before S5): the Mac holds its power assertion by name while PCs are connected, lists every PC's round trip and loss, and its list matches the PCs' screens; "Give the mouse and keyboard to ‘PC C’" moves them (in the security record); "Stop this screen" for B: B is told, disconnected, does not come back by itself for 5 s, its screen is gone, and Enter brings it back with its screen; for C (before S5): "not allowed", control passes on, Enter brings it back; nobody else's frames show a gap over 100 ms; everyone leaves: the assertion is let go; `s5-awake` (not in the default list; run it without caffeinate, `EXDP_AWAKE_MINUTES=30`): two PCs only watch, no input, and the Mac must hold its assertion at every 5-second check, never sleep (the wall clock against the process's), and keep sending both their frames every minute; reliability (SCREENS.md S7, `s7-soak`, 3 minutes by default, `EXDP_SOAK_MINUTES=30` for the long run): three PCs round and round through every S2–S5 event, a PC connected twice at once holds one screen, no PC's events pause another's frames over 100 ms and the Mac holds up none (a pause of the test's own Wine process, every PC at once with the frames sent on time, is listed, not counted), and neither the Mac's memory nor the receivers' grows; real mode `f1-follow` (1.1): PC A (1920 × 1080 at 125 %) gets a Retina screen of 1536 × 864 points streamed at 1920 × 1080 (R12); its screen at another resolution chosen in the Mac's window (1920 × 1080, one pixel a point) and in System Settings (1280 × 720, made Retina by the app), and its own again — each reaches the PC with frames within about 1.5 s, on the same display; System Settings mirroring it to this Mac's screen (the Mac's screen is captured, fitted to the PC's pixels: 1670 × 1080 for 1920 × 1243) and back, which the app takes over as Mirror and Extend; Mirror in the Mac's window as macOS mirrors (1.1.1): A's own screen stays, in this Mac's mirror set (`mac<PC A`); optimized for PC A, this Mac's display mirrors A's screen, which streams at its own size and at 1920 × 1080 chosen meanwhile; optimized for this Mac again, this Mac's display at its own resolution again; this Mac's resolution from the screen's menu (as System Settings lists them) reaches the PC, and back; Extend: no PC's screen in the set; the Dock: A's pointer rests at the bottom and the Dock must come to A's screen, counted while this Mac's screen shows a desktop (1.1.2: A's capture pauses for it; up to 1.1.1 it never came) and only noted while an app is full screen there (macOS keeps the Dock then); A's picture must go on afterwards and stand still less than a second (332–361 ms here); `p1-password`: pairing closed without a password; with one, a new PC is asked for it and nothing shows on the Mac, a wrong one is refused, the right one pairs and streams, the PC comes back without it, a PC before passwords still hears "closed", *Pair a new PC…* still means a code, WHO answers with the Mac's name and ID (the app's own WHO code), five wrong ones close the gate even for the right one, the password removed brings "closed" back, the password is in no log or file, and PC A's picture never waits 100 ms; the real pointer's image is only noted (it shows whatever the Mac's pointer looks like at that moment), the scripted arrow must arrive opaque |

```bash
# Mac
cd mac-sender && xcodebuild test -scheme ExternalDisplay -destination 'platform=macOS'
# Integration (needs: brew install mingw-w64 wine-stable)
tests/integration/run-loopback.sh 20 x86_64      # or i686 for the 32-bit receiver
EXDP_MODES="tampered-id stripped stripped-hello" tests/integration/run-loopback.sh 15   # someone in the middle (D2)
EXDP_MAC_REF=67fa29b EXDP_MODES="pair paired" tests/integration/run-loopback.sh 15     # a 0.1.0 Mac, this PC
EXDP_PC_REF=67fa29b EXDP_MODES="pair paired" tests/integration/run-loopback.sh 15      # a 0.1.0 PC, this Mac
EXDP_MODES="d3-pair-a d3-pair-b d3-paired-a d3-paired-b d3-pretend-new d3-pretend-key d3-paired-a2 d3-forget-b d3-mac-forgot" tests/integration/run-loopback.sh 20   # D3
EXDP_MODES="d4-pair-a d4-pair-b d4-handoff" tests/integration/run-loopback.sh 15   # D4: several PCs
EXDP_OLD_PC_REF=67fa29b EXDP_MODES="d4-pair-a d4-old-pair d4-old-busy" tests/integration/run-loopback.sh 15   # D4: a 0.1.0 PC meets a busy Mac
EXDP_MAC_REF=9aedec7 EXDP_EXPECT_MAC_ID=1 EXDP_MODES="d4-pair-a d4-reconnect" tests/integration/run-loopback.sh 15   # reconnect times before D4
EXDP_MODES="d5-pairing" tests/integration/run-loopback.sh 15   # D5: pairing only when asked for
EXDP_MODES="d6-rights d6-restart" tests/integration/run-loopback.sh 15   # D6: what each PC may do
EXDP_MODES="d7-address" tests/integration/run-loopback.sh 15   # D7: when the PC cannot find the Mac
EXDP_MODES="d8-ports d8-two-by-two" tests/integration/run-loopback.sh 15   # D8: several devices
EXDP_MODES="d9-attacks" tests/integration/run-loopback.sh 15   # D9: the threat table, attacked (64-bit; on i686 Wine crashes in half the runs)
EXDP_WINEDEBUG=+seh EXDP_MODES="d6-rights" tests/integration/run-loopback.sh 15 i686   # a crash: its address in client-*.err
EXDP_OLD_PC_REF=67fa29b EXDP_MODES="d5-old-closed" tests/integration/run-loopback.sh 15   # D5: a 0.1.0 PC and a closed Mac
# The update keeps the pairing: a 0.1.0 receiver pairs, this one reconnects in the same folder
EXDP_WORK=/tmp/up EXDP_PC_REF=67fa29b EXDP_MODES=pair tests/integration/run-loopback.sh 15
EXDP_WORK=/tmp/up EXDP_MODES=paired tests/integration/run-loopback.sh 15
EXDP_MODES="narrow narrow-tiers" tests/integration/run-loopback.sh 20   # only some runs
# Logs per run in the work directory it prints: harness-<n>-<mode>.log, client-…, sender-…, security-…
# A crash under Wine goes to client-<n>-<mode>.err, never to a dialog on the screen (ShowCrashDialog=0)
```
```bat
:: Windows
cd windows-receiver
cmake -B build -DEXDP_BUILD_TESTS=ON && cmake --build build --config Release && ctest --test-dir build -C Release
```

The portable C++ suites also build on macOS/Linux:
`c++ -std=c++17 -Isrc tests/AppLogicTests.cpp src/App/{Options,StatusText,MacAddress,MacChooser,Log}.cpp src/Decoder/KeyframeGate.cpp`, and
`c++ -std=c++17 -Isrc tests/DiscoveryTests.cpp src/Discovery/{MdnsMessage,ServiceTable}.cpp src/Network/HandshakeExtension.cpp`, and
`c++ -std=c++17 -Isrc tests/IdentityTests.cpp src/Network/HandshakeExtension.cpp src/App/Settings.cpp src/Security/PairingRecord.cpp`, and
`c++ -std=c++17 -Isrc tests/PairingTests.cpp src/Security/{PairingStore,PairingPolicy,PairingRecord}.cpp src/Network/HandshakeExtension.cpp`, and
`c++ -std=c++17 -Isrc tests/PointerTests.cpp src/Input/Pointer.cpp`, and
`c++ -std=c++17 -Isrc tests/DisplayTests.cpp src/Decoder/H264Sps.cpp`, and
`c++ -std=c++17 -Isrc tests/NetworkTests.cpp src/Network/{FrameAssembler,DelayMonitor}.cpp`.
(`SecurityTests` needs Windows: CNG for the hashes and keys.)

## What only real hardware can check

Graphics drivers, hardware decoding, Wi-Fi behaviour, input feel and long runs. Per release, on
each Windows laptop:

1. **Start-up:** the receiver finds the Mac, pairs (code → Pair), and shows the picture.
   `receiver.log` shows `Decoder ... (hardware ...)` and `Frame latency: 1 frame (waitable ...)`.
2. **Reconnect:** quit and restart the receiver: it connects without a code. Restart the Mac app;
   put the PC to sleep and wake it; switch Wi-Fi off and on. Each time the picture returns
   without user action.
3. **Input:** move the mouse to all four corners of the picture (also in a window, F11) and click
   small targets near the edges. Type in a text field, including Shift/Ctrl/Alt combinations.
4. **Pointer** (F3 on): it follows the mouse with no delay and changes shape over text, links and
   window edges. Move it with the Mac's trackpad: it shows on the PC. F4 switches to the pointer
   in the video for comparison. Details: [SMOOTHNESS.md](SMOOTHNESS.md#checklist-for-step-1-on-each-laptop).
5. **Clipboard:** copy text each way. Then turn "Share clipboard" off and check nothing crosses.
6. **Quality presets:** switch Battery Saver / Balanced / High while streaming. FPS and bitrate
   follow (F2).
7. **Benchmark:** `--bench=60` with moving content; keep `bench-*-summary.txt`
   ([PERFORMANCE.md](PERFORMANCE.md)).
8. **Network:** on the Mac, `tests/network/ping-spikes.sh` (p95 close to the median, no spikes
   1 s apart). If not, see [NETWORK.md](NETWORK.md).
9. **Several Macs** ([DEVICES.md](../DEVICES.md#testing-with-what-you-have), pretend Macs from
   `dns-sd`): every Mac is listed with its address, the last used first; ↑ ↓ Enter, a click and
   the numbers choose; the last-used Mac's countdown stops on a key; F6 comes back from
   connecting, pairing, waiting and streaming; a pretend Mac stopped with Ctrl+C leaves the list
   at once, one on an address nobody uses can be chosen and F6 leaves it.
10. **Names and a second Mac** (D2): on the Mac, rename it in Settings (⌘,):
    the PC's list shows the new name within seconds, and it is still the Mac used last.
    `tools/second-mac.sh` starts "(copy 2)": the PC lists both, pairs with the copy separately
    (its own code), and F6 switches. Two copies with the same name get tags. F7 on the PC renames
    it; the Mac shows the new name in its pairing request, and for a paired PC after the next
    connection.
11. **Every paired Mac** (D3): pair with the Mac and with `tools/second-mac.sh`'s copy; switch
    with F6 several times: no code. Delete on the copy in the list, Enter: the Mac stays paired,
    the copy asks for a code next time. On the Mac, forget the PC: the PC asks "Pair again?";
    Enter shows a new code. `receiver.log` at start lists the paired Macs.
12. **Two PCs** (D4): PC A shows the display; start the receiver on PC B and choose the same Mac.
    A's picture must not flicker. B shows "… is showing on ‘A’. Press Enter to move the display
    here." Enter on B: the picture moves; A shows "The display moved to ‘B’. Enter = bring it
    back."; the Mac shows a notice with *Move back*. Click it, then press Enter on A: each time
    the picture comes back at once. Quit the receiver on A: B shows "… is not showing on any PC";
    Enter shows it on B. Pull A's network cable (or turn its Wi-Fi off) while it shows the
    display and plug it back in: A shows it again without anyone pressing a key.
13. **Pairing only when you ask** (D5): with the Mac paired to one PC, start a receiver on a PC
    it does not know (or forget that PC on the Mac first). The Mac shows no request, only "An
    unknown PC (…) tried to connect"; the PC says "Pairing is closed on …". Click **Pair a new
    PC…**, press Enter on the PC: the code appears, large, with the PC's name and address; type
    it, click Pair. Pairing closes by itself. Open it again and click **Not my PC** on a request:
    that PC is told it was rejected.
14. **What each PC may do** (D6): open **Paired PCs…**. Uncheck *Mouse and keyboard* for the PC
    that shows the display: it says "View only"; clicks and keys on it do nothing on the Mac.
    Uncheck *Clipboard*: copy and paste stop for it. Uncheck *Connects on its own*, restart the
    receiver: the PC says "Waiting for …" and the Mac asks; try *Not now* (Enter on the PC asks
    again) and *Allow*. Check *Ask before it takes the display* for the second PC and press
    Enter there: the Mac asks. *Forget…* a connected PC: it says "… removed this PC" within a
    second. Restart both apps: both lists are as you left them. On the PC, F8 lists the Macs;
    Delete one that runs: it disappears from that Mac's Paired PCs too.
15. **When the PC cannot find the Mac** (D7): set the PC's network to *Public* (or put it on a
    guest Wi-Fi): after 10 s the card names the network and says where to make it Private.
    Press A and type the address the Mac shows while it waits for PCs: it pairs
    and streams. Quit and start the receiver again: the Mac is listed at once ("last known
    address") and connects. Then: the PC on Ethernet and the Mac on Wi-Fi; both on a phone's
    hotspot; a direct cable between them (169.254.x.x addresses).
16. **Several devices** (D8): the boxes in the table below, and once with a friend the
    checklist after it.

## A screen for each PC (SCREENS.md S2)

One Mac and two PCs, all three on this version. The Mac app: **A screen for each PC**.

1. ☐ Press Start on the Mac. Connect PC A, then PC B. Each shows a screen of its own within a few
   seconds; the Mac lists both (size, FPS, who has the mouse and keyboard).
2. ☐ System Settings → Displays shows two new displays named after the PCs. Drag one to the left
   of the Mac's screen.
3. ☐ Each PC's screen has that PC's size: a laptop at 150 % shows a Mac screen two thirds of its
   pixels, with text as large as on its own desktop.
4. ☐ Drag a window onto PC A's screen: it appears on A only. Another onto B's: on B only.
5. ☐ A's mouse and keyboard work on the Mac. On B: "Watching: ‘PC A’ uses the mouse and keyboard
   on …", and B's mouse and keyboard do nothing on the Mac.
6. ☐ Quit the receiver on A (Esc): within a second B has the mouse and keyboard, A's screen goes,
   and its windows are on the Mac's screen (in view, not on another desktop).
7. ☐ Start A again: it gets its screen back where you put it in step 2 (the same place), watching.
8. ☐ Put PC B to sleep, wake it within 30 s: its screen and windows are still there.
9. ☐ On the Mac, Paired PCs → PC A → **Shows this Mac's screen**: A shows the Mac's own screen
   (mirror); off again: its own screen.
10. ☐ One PC at a time: switch the Mac to **One PC at a time**. The PCs reconnect; one shows the
    screen, the other waits with "… is showing on …" and takes it with Enter, as before.
11. ☐ Remove (stop sharing) on the Mac: every PC screen goes, and no invisible display stays
    behind (the pointer does not disappear off any edge).

## One PC controls, the others watch (SCREENS.md S3)

**On the Mac alone** (Accessibility for "Screens Bench", asked the first time):
`tools/screens-bench.sh control` makes two PCs' screens with a window of a helper app on each and
runs the app's own code: the pointer to the middle of each screen, the keyboard focus to the front
window there (between two apps), typing from the PC in control landing only in the focused window
(it types only after checking that a helper window has the focus), held keys and buttons let go,
a click from a PC focusing the window under it on that PC's screen, and the windows of a screen
that goes back on the Mac's screen. About 15 s; do not touch the Mac meanwhile.

**The app's own engine against the receivers** (Screen Recording and Accessibility for "Loopback
Mac", asked the first time): `EXDP_REAL_CAPTURE=1 tests/integration/run-loopback.sh 20` runs
`s2-screens` and `s3-control` with the app's `ScreenCaptureEngine` instead of synthetic frames:
a real virtual display for each receiver at its size, captured with ScreenCaptureKit and encoded as
in the app, the real pointer moved by the PC in control, the focus following control. A separate
program scrolls a page on every PC's screen (the app leaves its own windows out of the picture).
A few minutes; do not use the Mac meanwhile.

**One Mac and two PCs**, all three on this version, *A screen for each PC*. On the Mac, open
TextEdit with a window on each PC's screen first.

1. ☐ Connect A, then B. A has the mouse and keyboard; B says "Watching: ‘PC A’ uses the mouse and
   keyboard on …. F9 = ask for them."
2. ☐ On B, press F9: B's mouse and keyboard work on the Mac at once; the pointer jumps to the
   middle of B's screen and typing goes to the TextEdit window there. A says "‘PC B’ has the mouse
   and keyboard on … now. F9 = ask for them back." The Mac shows "‘PC B’ has the mouse and
   keyboard now (from ‘PC A’; F9 on that PC)" with **Give back to ‘PC A’**.
3. ☐ Click **Give back**: A has them again, B watches.
4. ☐ Paired PCs → PC B → *Mouse and keyboard*: **F9 asks me first**. F9 on B: B says "Asking …'s
   user …", the Mac asks. **Keep them**: B says "…'s user kept the mouse and keyboard with ‘PC A’".
   F9 again, **Give them**: B has them.
5. ☐ Free after a pause: set A to **F9 asks me first** too and leave B's mouse and keyboard alone
   for 2 minutes. F9 on A: A has them, without a question on the Mac.
6. ☐ Turn off Wi-Fi on the PC that has control for 10 s: the other says "‘…’ lost its
   connection to …. F9 = take the mouse and keyboard." Turn Wi-Fi on: it has them again. Again,
   and this time press F9 on the other PC while it is off: it takes them at once.
7. ☐ On A, hold a key down in TextEdit (or drag a window) and press F9 on B meanwhile: nothing
   stays pressed on the Mac (the key stops repeating, the window drops).
8. ☐ Paired PCs → PC B → **never (view only)**: B says "View only"; F9 on B says it again; B's
   mouse does nothing on the Mac.
9. ☐ A Mac with the app before S3 (e.g. the commit before this step) and this PC: F9 says "…'s app
   is older: update it to move the mouse and keyboard with F9"; everything else as in S2.

## Watching another screen (SCREENS.md S4)

**One Mac and two PCs**, all three on this version, *A screen for each PC*. On the Mac, open
TextEdit with a window on each PC's screen first, and type something different in each.

1. ☐ Connect A, then B. F6 on B shows the list of Macs, as before: B may not watch yet.
2. ☐ Paired PCs → PC B → **May watch other screens**. F6 on B now shows "Screens on …": this PC's
   own screen (shown now), ‘PC A’ (its size, "has the mouse and keyboard") and the Mac's own screen,
   then "Other Macs…". Enter on the highlighted row keeps what is shown; a second F6 would end the
   session and show the list of Macs.
3. ☐ On B, choose ‘PC A’: within a second B shows A's TextEdit window, at A's size (letterboxed if
   the shapes differ). A says "‘PC B’ is watching this screen." The Mac's window lists A's screen
   "watched by ‘PC B’".
4. ☐ Move a window on A's screen: B shows it moving, smoothly. B's own screen stays on the Mac
   (System Settings → Displays still lists it).
5. ☐ F9 on B: B has the mouse and keyboard, and they work on A's screen: the pointer is in the
   middle of A's screen, typing goes to A's TextEdit window. (Helping.)
6. ☐ F6 on B → this PC's own screen: B shows its own TextEdit window again, its typing goes there.
   A says "Nobody watches this screen now."
7. ☐ F6 on B → the Mac's own screen: B shows the Mac's screen; the Mac's window lists "This Mac's
   screen, watched by ‘PC B’". Back to its own: the Mac's screen stops streaming.
8. ☐ B watches A; on the Mac switch *May watch other screens* off for B: B says "…'s user
   switched off watching for this PC: its own screen again".
9. ☐ B watches A; A quits: B says "‘PC A’'s screen is gone: this PC's own screen again".
10. ☐ A Mac with the app before S4 (e.g. the commit before this step): F6 on B shows the list of
    Macs as before; everything else as in S3.

## The Mac as a hub (SCREENS.md S5)

**On the Mac alone:**
- `tools/screens-bench.sh windows` (Accessibility for "Screens Bench"; about 10 s, two temporary
  PC screens appear): the app's `WindowMover` sends a helper app's window from this Mac's screen
  to the middle of a PC's screen (below its menu bar), a window too large for a PC's screen is made
  smaller to fit, with this program in front the previous app's window is the one sent, and a
  window comes back to this Mac's screen.
- `tools/screens-bench.sh sleep [seconds]` (Screen Recording for "Screens Bench"; this Mac's
  screen goes dark that long, 15 s by default): a PC's screen captured while this Mac's display
  sleeps and after it wakes. Measured 2026-12-10: no frames while it sleeps (ScreenCaptureKit stops
  the capture: "no capture source"), and none after the wake until the capture is started again,
  then 57 FPS.
- `tools/screens-bench.sh peek`: whether "Screens Bench" has Screen Recording and Accessibility,
  without asking.
- Sharp text (ROADMAP R12; results and enlarged pictures in `tools/screens-bench/.build/results/`,
  the numbers in [PERFORMANCE.md](PERFORMANCE.md#sharp-text-roadmap-r12)):
  - `tools/screens-bench.sh sharpness codec` and `sharpness speed`: offline, nothing on screen, no
    permission. A page of text drawn as macOS draws it, taken to a 1920×1080 PC at 125 % each way,
    through the app's encoder and a decoder, against the best picture at the PC's pixels. Encode
    times of both sizes, and VideoToolbox properties the low-latency encoder accepts.
  - `tools/screens-bench.sh sharpness screen` (Screen Recording for "Screens Bench"; temporary
    displays for about a minute): which modes macOS offers a virtual display with hiDPI, the page
    drawn live on a Retina screen and captured at the PC's pixels, at the full Retina pixels and
    at 1×.
  - `tools/screens-bench.sh sharpness latency` (the same): the largest Retina screens macOS
    switches to, and the time from a change on a PC's screen to its captured frame, Retina or 1×,
    at 60 or 120 Hz, and for a 2560×1440 screen (Retina 5120×2880) captured at 1920×1080.
- Clarity (1.1.3; the numbers in [PERFORMANCE.md](PERFORMANCE.md#clarity-113)):
  - `tools/screens-bench.sh clarity codec`: offline, nothing on screen, no permission. The page
    drawn at 2× for 1536×864, 1920×1080 and 2560×1440 points and made 1920×1080 by the app's
    FrameScaler (Lanczos-3 and -2) and by a plain bilinear scaler, against Core Image's Lanczos;
    the GPU's time a frame at 60 FPS, in parts; then through the app's encoder and back to RGB as
    the PC does it, with bilinear colour and with colour from brightness (2×2 and 4×4).
  - `tools/screens-bench.sh clarity screen` (Screen Recording; a temporary display for about two
    minutes): the page drawn live on a Retina screen at 1536×864 and 2560×1440 points, captured as
    up to 1.1.2 (ScreenCaptureKit scales) and whole with FrameScaler, against the whole capture
    scaled with Lanczos, and the time from a change until the frame is ready for the encoder.
- `tools/screens-bench.sh dockfull` (Accessibility for "Screens Bench"; about a minute; a
  temporary PC's screen, the pointer moves, a full-screen window covers this Mac's screen for a
  moment): whether WindowServer's pointer scale follows a shaken pointer, and whether the app's way
  to the Dock (the PC's pointer resting at the bottom: EdgeHold) brings it to a PC's screen with
  this Mac's desktop showing, with windows over the PC's screen, while that screen is being
  captured (as the app, with the pointer in the picture, without the Dock's windows), after Mirror
  and Extend, with a full-screen app in front on this Mac's screen, and after a click on the PC's
  screen; with full screen, other motions if needed.
- `tools/screens-bench.sh dockpause` (Accessibility and Screen Recording for "Screens Bench";
  about 30 s; a temporary PC's screen, the pointer moves; it waits up to 2 minutes for this Mac's
  screen to show a desktop): the capture of a PC's screen paused so that the Dock can come (1.1.2,
  DockPause) — no capture, captured all along, stopped as the pointer reaches the bottom, stopped
  during the glide, started again as soon as the Dock comes, stopped for 0.3 s only, and moves
  posted like a mouse's while captured — with how long the picture stood still, whether the Dock
  stays once the capture runs again, and which display the Dock's own window covers.
- `tools/screens-bench.sh dockhid` (Accessibility, Screen Recording for its last case; about 30 s;
  three temporary PC's screens one after another, the pointer moves): with this Mac's screen as it
  is (a full-screen app or a desktop), the app's glide against moves posted like a mouse's
  (IOHIDPostEvent), with and without the PC's screen being captured.

**The app's own engine** (`EXDP_REAL_CAPTURE=1 tests/integration/run-loopback.sh 20`, now
`s2-screens`, `s3-control`, `s4-watch`, `s5-hub` and `s5-display-sleep`; Screen Recording and
Accessibility for "Loopback Mac", built at `tests/integration/.build/Loopback Mac.app` so that
macOS keeps what it allowed; on a macOS that does not list it by itself, add it with + in Privacy &
Security). `s5-display-sleep`: two PCs' screens made and captured by the app; this Mac's displays
sleep for 8 s (`pmset displaysleepnow`), wake, and both pictures must come back within 3 s on the
same screens; meanwhile the Mac holds both of its assertions. First run (2026-12-10, on battery):
`s5-display-sleep` passed — no frames while the displays slept, both pictures back 1.1 s after the
wake on the same screens. In the other four every check of what happens passed (sizes, control
moves, every frame to every watcher, the lossy watcher sent back after 13 s, stop and give), but
the gap checks did not: up to 450 ms with real capture on battery, against 100 ms. One cause found
and fixed: when one PC's screen goes, macOS may stop another screen's capture too; that capture now
starts again after a quarter of a second, on the same display (before S5 the screen was made
again).

Run again 2026-12-12 with sharp text (ROADMAP R12), on mains power: `f1-follow`, `s2-screens`,
`s3-control`, `s4-watch`, `s5-hub` and `s6-two-monitors`.
- Every check of what happens passed. `s4-watch` passed whole.
- `f1-follow` passed every Retina step: 1536 × 864 Retina streamed at 1920 × 1080, 1920 × 1080 at
  one pixel a point, System Settings' 1280 × 720 made Retina, mirroring fitted to 1670 × 1080, and
  Optimize for both ways.
- Two `f1-follow` steps capture this Mac's own display and waited for 20 frames there. Only
  something that happens to move on that display makes frames, so they now wait for the first
  frame of the new capture; they have not been run again yet.
- Gap checks failed where a screen comes or goes: s3 235 ms, s5 198 ms, s6 135–579 ms. All of
  those screens are at 100 % (no Retina), so it is macOS reconfiguring its displays, as before.
  It is the same pattern as with 1.1.1.

**One Mac and two PCs**, all on this version, *A screen for each PC*:

1. ☐ Connect A and B. The Mac's window lists both screens: size, frame rate, what the encoder
   sends, each PC's delay and round trip, who has the mouse and keyboard, and "2 of 4 screens ·
   encoder up to …% · this Mac and its screen stay awake for its PCs".
2. ☐ Open TextEdit on the Mac and click its window. In the menu bar's External Display menu (the
   screen icon), choose **Move the front window to ‘PC B’**: the window appears in the middle of
   B's screen, on PC B. **… to this Mac's screen** brings it back.
3. ☐ A screen's **⋯** → **Give the mouse and keyboard to ‘PC B’**: B has them; A says so.
4. ☐ B's **⋯** → **Stop this screen…** → Stop: B's windows come to the Mac's screen; PC B says "…
   stopped this PC's screen" and does not reconnect by itself. Enter on B: it connects again and
   gets its screen.
5. ☐ Leave both PCs only watching (no input) for 30 minutes on mains power, the lid open, the Mac
   untouched: the Mac stays awake, its display on, and both PCs keep a live picture (something
   moving on each screen, e.g. a clock with seconds). `pmset -g assertions` lists "External Display:
   PCs connected" and "… PCs show screens".
6. ☐ Press the lock key (or a hot corner set to "Put Display to Sleep") on the Mac: the PCs'
   pictures freeze. Wake the Mac: within a few seconds both pictures are live again, the windows
   still on their PC's screens.
7. ☐ Switch off **Keep this Mac awake** (Settings): the line in the window says the Mac may sleep;
   after its display's idle time (System Settings → Lock Screen) the PCs' pictures freeze, and come
   back when you wake the Mac.
8. ☐ Disconnect both PCs: `pmset -g assertions` no longer lists External Display.
9. ☐ On battery: the window says "On battery: staying awake drains it".

## Two monitors on one PC (SCREENS.md S6)

**On the Mac alone:** `EXDP_MODES=s6-two-monitors tests/integration/run-loopback.sh 20` (part of
the default suite). PC A shows its first monitor and then its second (HELLO monitor = 1, with A's
pairing: no code), left of the first; PC B its own. Checked: A's second monitor is a screen of its
own at its size and A's first keeps its connection (no flapping) and its frames (no gap over 100
ms); the Mac knows where it is; the mouse and keyboard are A's on both screens and each screen's
input lands on it (B's is dropped); F9 on B, then on A's second monitor; B may watch both of A's
screens, A neither of its own; the second monitor moves (the Mac hears it), drops and comes back
(kept meanwhile), closes (its screen goes at once); the Mac goes to one PC at a time: A's second
monitor hears DISCONNECT and stays away, A's first keeps the display; a second monitor that tries
anyway is sent DISCONNECT after its proof, once, without touching A's first; A's next connection
hears that the Mac takes no second monitor, and after "a screen for each PC" again that it does.
With the app's own engine (`EXDP_REAL_CAPTURE=1 EXDP_MODES=s6-two-monitors …`) it also checks
where macOS really put the second screen (left of the first, 120 points up; then above, 40 along).
First run (2026-12-11, mains power): every check of behaviour passed, both places exact; the gap
checks did not at the moments a display was added or removed (347–437 ms, macOS pausing every
capture while it rearranges its displays, no capture restarted).

**One Mac and a PC with two monitors** (a laptop with an external monitor counts), both on this
version, *A screen for each PC* on the Mac, mains power. In Windows (Settings → System → Display)
the monitors are *extended* (Windows key + P → Extend), not duplicated.

1. ☐ Start the receiver on the PC (it opens on the main monitor) and connect to the Mac. When the
   picture appears, a notice says "This PC has a second monitor: F10 shows a second screen…".
2. ☐ Press **F10**: the other monitor shows a second screen of the Mac within a few seconds; the
   Mac's window lists "‘PC name · 2’" with that monitor's size. The first screen keeps its picture
   without a hiccup.
3. ☐ On the Mac, System Settings → Displays: the second screen sits beside the first on the same
   side as the monitors on the PC.
4. ☐ With the PC's mouse and keyboard on (F3), move the pointer from the first monitor to the
   second and back: the Mac's pointer goes across between the two screens at the same place, as
   between any two displays.
5. ☐ Drag a Mac window (e.g. TextEdit) by its title bar from the first monitor to the second, and
   let go there: it stays on the second screen. Drag it back.
6. ☐ Click into a text field on the second screen and type: the text arrives there. F9 and F3
   work on either monitor.
7. ☐ In Windows, move the second monitor to the other side (Rearrange your displays → Apply):
   within a second or two the Mac moves the second screen to that side.
8. ☐ Press **F10** (on either monitor): the second screen closes; its windows come to the Mac's
   screen. **F10** again opens it. Quit the receiver (Esc) and start it again: the second screen
   opens by itself once connected.
9. ☐ Unplug the second monitor: the second screen closes; plug it in again: it comes back.
10. ☐ On the Mac switch to **One PC at a time**: the second screen closes, the first stays; F10
    says why. Back to **A screen for each PC**, then F10 twice (off and on): it opens again.
11. ☐ `receiver.log` (next to the .exe): lines with `/2` (e.g. `[Net/2]`) are the second screen's;
    "Monitors: 2; the second screen's is … left of this one" says what the PC told the Mac. The
    Mac's `sender.log` says "‘… · 2’ placed left of ‘…’".

## Several PCs at once, end to end (SCREENS.md S7)

**On the Mac alone:** `EXDP_MODES=s7-soak EXDP_SOAK_MINUTES=30 tests/integration/run-loopback.sh 20`
on mains power (half an hour; the default suite runs it for 3 minutes). Three PCs that may all
watch go round and round: F9, input, watching another PC's screen and the Mac's own, a drop and its
return, *Give the mouse and keyboard* on the Mac, *Stop this screen* and Enter, leaving and coming
back; first, one PC connected twice at once must hold one screen. Each event belongs to one PC,
whose own frames may pause meanwhile. Every other pause over 100 ms is listed with the event it
came during and how far apart the Mac encoded and sent those frames; it counts when the Mac sent
them 100 ms apart or more, or when that PC alone paused. Every test PC pausing at once while the
Mac sent on time is the test's own process (all test PCs share one Wine process): listed, not
counted. Not run by default with the 32-bit receiver: Wine's 32-bit layer crashed in it at a
reconnect (as in `d9-attacks`). The Mac's memory and the receivers' must not grow after the first rounds. Results
(2026-12-10, mains power, 30 minutes, 866 events): memory flat; on a quiet Mac the Mac held up no
frame, one pause of the test process (111–133 ms, all three at once); with the Mac in use and 2 GB
swapped, one pause of the whole machine (frames encoded 140–170 ms late for two screens at once).

**One Mac and two PCs** (A, B), all on this version, *A screen for each PC*, on mains power, for
about an hour. The steps of S2–S5 above in one go:

1. ☐ Connect A, then B: two screens, each at its PC's size, in the Mac's list with their numbers;
   arrange them in System Settings → Displays. A has the mouse and keyboard; B watches.
2. ☐ F9 on B: control moves; the pointer and keyboard focus follow; *Give back* on the Mac.
3. ☐ Paired PCs → B → *May watch other screens*; F6 on B → ‘PC A’: B shows A's screen, A is told;
   F6 → this PC's own.
4. ☐ From the menu bar's External Display menu: move a TextEdit window to ‘PC B’, and back.
5. ☐ Turn off A's Wi-Fi for 10 s: A's screen and windows wait for it; B is not disturbed.
6. ☐ ⋯ → *Stop this screen* for B: B is told; Enter on B brings it back.
7. ☐ Leave both PCs only watching for 30 minutes: the Mac stays awake and both pictures stay live.
8. ☐ The lock key on the Mac (display sleep): both pictures freeze and come back on wake.
9. ☐ Quit A: its screen goes and its windows come to the Mac's screen; B keeps its picture.
10. ☐ Both PCs' and the Mac's security records list what happened: control moves, watching, the
    stop, the connections.

## Several devices (DEVICES.md D8)

Each case, what should happen, and how it is checked. Tick the boxes on real devices.

| Case | What should happen | Automated | Real devices |
|---|---|---|---|
| The Mac app started twice (the Xcode build and the installed app, a second double click) | The second start brings the first one's window to the front and ends at once, before it writes anything. The test copy (`tools/second-mac.sh`) still runs beside it | `SeveralDevicesTests` (the lock; a copy has its own) | ☐ start it twice, also after closing its window |
| The receiver started twice (a second double click, the built and the downloaded copy) | The second start brings the first window to the front (restored if minimized) and ends | `SystemTests` (the session mutex) | ☐ start it twice, also with the first minimized |
| Another program holds the Mac's port (9876) | The Mac listens on the next free port (9877…), says which program holds 9876 (an orange line), and announces the new port: PCs find it by themselves, the address line shows `:9877` | `SeveralDevicesTests`; loopback `d8-ports` | ☐ `nc -l 9876` in Terminal, then Start Capture |
| Another program holds the PC's video port (UDP 9877) | The video comes in on another port; HELLO tells the Mac; no program can share the port | `SystemTests`; loopback `d8-ports` | — |
| Two PCs, or two Macs, with one name | Told apart everywhere by the start of their IDs ("Office PC · 3f2a"): the Mac's Paired PCs, notices, questions, the pairing request (with a hint), what other PCs are told ("another PC named ‘Office PC’ (3f2a)"), the log; on the PC the list, F8, the code prompt and the cards | `SeveralDevicesTests`, `AppLogicTests`; loopback `d8-two-by-two` (two PCs named "PC A") | ☐ (checklist, step 7) |
| Both PCs wake together | The PC that showed the display shows it again, whichever is back first; the other one says "‘…’ lost its connection" and then "… is showing on ‘…’" | `SeveralDevicesTests` (the rule); loopback `d8-two-by-two` | ☐ (checklist, step 5) |
| The Mac sleeps and wakes with two PCs waiting | The display comes back on the PC that had it | loopback `d8-two-by-two` (a simulated sleep: every connection fails, nothing listens for 3 s) | ☐ (checklist, step 6) |
| A PC paired with two Macs finds both on | The one used last, after a 3 s countdown that any key stops | `AppLogicTests` | ☐ (checklist, step 9) |
| Moving around: home and office, a different Mac in each | At each place the Mac that answers there is chosen by itself; the other place's Mac is listed by its last address and never chosen over it. With discovery blocked, the Mac used last is tried by its address; if nobody answers there, the next paired Mac. An address that is another Mac's by now is not used, and that Mac shows nothing | `AppLogicTests` (home, office, blocked, every one tried, a friend's Mac); loopback `d8-two-by-two` (an address that is the other Mac's now) | ☐ (checklist, step 9) |
| Waiting quietly | Pairing closed: nothing until Enter. Busy (another PC pairs): back every 1.7–2.3 s. The Mac gone: 1, 2, 4, 8 s (±20 %, so PCs do not come together). Waiting for the display: no new connections | loopback `d8-two-by-two` (1 attempt in 16 s; 4 in 10 s; 4–5 in 16 s; 0 in 4 s) | ☐ (checklist, step 12) |
| A PC whose user quits while it shows the display | Nothing is kept: the waiting PCs are told "free" at once | loopback `d8-two-by-two` | ☐ (checklist, step 8) |
| The PC that lost its connection does not come back | After 30 s the waiting PCs are told "free"; Enter takes it earlier | `SeveralDevicesTests`; loopback `d8-two-by-two` (6 s there) | — |
| 2 Macs × 2 PCs, the whole sequence | All of the above in one run | loopback `d8-two-by-two` | ☐ the checklist |

### With your friend: two Macs and two PCs

Your Mac and PC (M1, P1) and your friend's (M2, P2) on one network, all four on this version.
About 30 minutes. Note what you see when a box fails, and the times; keep `receiver.log` and
`sender.log` from the devices involved.

1. ☐ Each PC lists both Macs by their names. Give M2 the same name as M1 (click the name under
   the preview): both PCs show two entries with tags.
2. ☐ P1 pairs with M1, P2 with M2 (the first PC on a fresh Mac needs no click). Then each PC pairs
   with the other Mac after *Pair a new PC…* there; without that click no request appears.
3. ☐ P1 shows M1 while P2 shows M2: both pictures smooth (F2: about 60 FPS each).
4. ☐ P2 chooses M1 (F6): "M1 is showing on ‘P1’". Enter moves the display; P1 says it moved; M1's
   *Move back* brings it back.
5. ☐ Both PCs to sleep for a minute (lids closed); wake P2 first, then P1: P1 shows M1 again, and
   P2 says "‘P1’ lost its connection…" before "… is showing on ‘P1’".
6. ☐ Close M1's lid for a minute while both PCs are connected to it; open it: the picture returns
   on the PC that had it.
7. ☐ Rename P2 to P1's name (F7 on P2): M1's Paired PCs shows both with tags; P2's card says
   "another PC named ‘…’".
8. ☐ Quit the receiver on P1 (Esc) while it shows M1: P2 says "M1 is not showing on any PC" at
   once; Enter shows it on P2.
9. ☐ P1, paired with both: quit the app on M1, restart P1's receiver: it counts down for M2 and
   connects. Start M1's app again; restart P1: it chooses M1 again (used last before).
10. ☐ Start the receiver twice on P1, and the Mac app twice on M1 (Finder, then the Xcode build if
    you have it): one window each, in front.
11. ☐ On M1, `nc -l 9876` in Terminal, then Start Capture: the orange line names `nc`, and both
    PCs still connect. Quit `nc` (Ctrl+C) and restart the app: back on 9876.
12. ☐ P2 waits on a closed M1 ("Pairing is closed", after forgetting P2 there) for a minute: M1
    shows a single quiet line, and P2's `receiver.log` shows no new attempts until Enter.

## Attacks (DEVICES.md D9)

The rows of [the threat table](SECURITY.md#who-can-do-what-devicesmd-d9) and how each is checked.
Loopback `d9-attacks` plays them in one run while PC A shows the display; it may not stop for
more than 100 ms.

| Row | The attack | What must happen | Automated | Real devices |
|---|---|---|---|---|
| 1 | Record a whole session (a relay in the middle) | The clipboard text and the pairing key are not in the recording; only handshake messages are plaintext, both ways | `d9-attacks` | ☐ optional: Wireshark on the PC, copy a text on the Mac, search the capture for it |
| 2 | Play the recorded session again | No session; no click, no clipboard | `d9-attacks`; `SecureChannelTests` (video replay) | — |
| 3 | A stranger sends a click, clipboard, "move the display here", an unknown type, a fake encrypted message, 2 GB, another protocol, a click after HELLO, HELLO twice | Each connection ends at its first message; five failures make the address wait; 2,000 messages add no log lines | `d9-attacks`; `AttackTests`, `ConnectionPolicyTests` | — |
| 3 | A stranger connects while a PC shows the display | No gap in the picture | `d4-handoff` | ☐ (DEVICES.md D4) |
| 4 | Strangers during pairing time | One request at a time, another's code refused, five failures close pairing | `d5-pairing` | ☐ (DEVICES.md D5) |
| 5 | Someone in the middle changes HELLO, flips PAIR_ACCEPT's flag, changes an encrypted message, adds a plaintext click; removes the identity or the extension | No session, or the connection ends; nothing moves; the PC keeps the key it proved | `d9-attacks`, `tampered-id`, `stripped`, `stripped-hello`; `AttackTests`, `SecurityTests` | — |
| 6 | A pretend Mac: FORGOTTEN and others in plaintext, a key that is no key, every refusal; one with the Mac's ID and no key | The PC's record intact; no session | `d9-attacks`, `d3-pretend-new`, `d3-pretend-key` | — |
| 6 | A flood of made-up Macs | The PC's list holds at most 64; a real Mac stays | `SecurityTests` | — |
| 7 | A view-only PC sends clicks and clipboard | All dropped and counted | `d6-rights` | ☐ (DEVICES.md D6) |
| 8 | A paired PC with every right | Announced on the Mac; *Forget…* disconnects it at once | `d6-rights` | ☐ (DEVICES.md D6) |
| 9 | A paired PC with another's device ID | Refused | `impostor` | — |
| 10 | A forgotten PC uses its old key | "Pairing closed", no request; with pairing open: asked, no session | `d9-attacks`, `d6-rights` | ☐ forget a PC on the Mac while it is off; start it: "Pairing is closed" |
| 11 | A goodbye in a PC's name without its key | Nothing removed | `d9-attacks` | — |
| 12 | Another Mac the PC is paired with, at the first one's address or with its ID | Not used; no session | `d3-pretend-key`, `d8-two-by-two` | ☐ (checklist above, step 9) |
| 13 | A program holds the Mac's port | The Mac moves on, names it | `d8-ports` | ☐ (DEVICES.md D8) |
| 14 | A program on the PC, as another Windows user | Cannot unseal the keys, cannot share the video port | `SecureChannelTests` (DPAPI), `SystemTests` | — |
| 15 | A lost PC or Mac | Forgotten on the other side, its key is worth nothing | `d6-rights`, `d9-attacks` (forgotten, then the old key) | ☐ as row 10 |
| 16 | Made-up video packets at the PC's port | Rejected; the picture goes on | `d9-attacks` | — |
| — | Logs | No clipboard text, code or key in any log; each log at most 5 MB (records 256 KB), then `.1` | `d9-attacks` (searches every log); `AttackTests`, `SecurityTests` | — |
| — | The security events | Both sides name what happened | `d9-attacks` (11 Mac events, 8 PC events) | ☐ pair a PC, forget it, move the display: 🔍 → Show Security Events on the Mac, `security.log` on the PC |

What each row cannot prevent is stated in [SECURITY.md](SECURITY.md#limitations-known-accepted-for-now).

## Stress (30 min / 1 h / 4 h)

Play a video on the virtual display, then on the PC:
```bat
.\build\ExternalDisplayReceiver.exe --bench=1800     :: 30 min (3600 = 1 h, 14400 = 4 h)
```

`bench-*-seconds.csv` has one row per second. Look for:

| Problem | Column(s) | Sign |
|---|---|---|
| memory leak | `pc_ram_mb`, `mac_ram_mb` | steady growth (the summary prints start → end) |
| latency creep | `total_avg_ms`, `total_p95_ms` | trend upward |
| FPS degradation | `presented_fps` | trend downward |
| thermal throttling | `presented_fps` falling with `pc_cpu_pct` / `mac_cpu_pct` rising | late in the run |
| crashes | `receiver-crash.txt`; the run ends early | — |

The benchmark's histograms use fixed memory, so the recorder itself does not grow.

### Results so far

| Date | Run | Result |
|---|---|---|
| 2026-10-23 | Localhost soak, 10 min, encrypted 720p60 (Mac harness ↔ receiver under Wine) passed: 35,986/35,986 frames, 0 lost; Mac memory flat at 16–23 MB (see "Soak" in [PERFORMANCE.md](PERFORMANCE.md)) |
| — | Real hardware 30 min / 1 h / 4 h | not run yet |
