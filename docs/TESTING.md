# Testing

## Automated tests

| Suite | Runs on | Covers |
|---|---|---|
| `mac-sender/Tests/ExternalDisplayTests` (XCTest, 95 tests) | Mac | wire layout and malformed input, CRC, version; crypto vectors shared with Windows, invalid keys, tampering, nonce counters; pairing storage (0600, reload, forget, v1 removal) and approval rules; adaptive quality (hysteresis, presets, clamping); rolling statistics; input mapping (clamping, key codes, live display bounds); hardware encoder (keyframes, SPS, timing prefix room, no periodic keyframes, full-range BT.709 output); capture settings (NV12, BT.709, queue depth); loss repair (parity bytes against vectors computed independently, every single loss rebuilt, parity header layout, pacing schedule); bitrate that follows the delay (cut to 85 % of what a full link carried, only after two overuse reports in a row, only 15 % of the target while the encoder sends little, only its video share, no cut for a queue that emptied again or a radio pause, the floor, slow and fast rises only while the encoder uses its bitrate, heavy loss, limits, the RATE_FEEDBACK layout shared with Windows, the switch from the tiers); frame rate (120 FPS only for High, a 120 Hz PC screen, a 120 Hz display and an encoder that keeps up; the window's reason; a slow encoder judged over two seconds with the M2's measured times; RECEIVER_CAPS bytes shared with Windows; an encoder switched to 120 without a new session); pointer: payload bytes shared with Windows, bitmaps from real macOS cursors (size, hot spot, orientation, premultiplied), size cap, which moves are reported (echoes, other displays); identity (D2): the extended HELLO and KEY_EXCHANGE bytes, their transcript, code and keys (shared with Windows, computed a third time independently), hostile records (cut, repeated, wrong lengths, bad UTF-8, random bytes), names cleaned of control and direction characters, this Mac's ID created once and kept when the computer is renamed, a chosen name, tags for paired PCs with the same name, a second copy's port, folder and log; who may connect (D4): 8 unproven connections at once, the oldest silent one making room, 100 half-open connections and then a real PC, 5 failures in a minute pausing that address for 30 s (and forgotten after a minute), the deadlines (HELLO 3 s, handshake 10 s, a pairing on screen 120 s), what a proven PC gets (show, replace itself, wait, busy), the DISPLAY_STATE bytes shared with Windows; pairing only when asked for (D5): closed until opened, 2 minutes, open until paired on a fresh Mac, closed by one pairing, by five failed attempts, by the user, opened again from scratch; the queue of new PCs (in order of arrival, also when a later one comes back first, a PC that does not come back loses its place, its address is part of its place, at most 4) |
| `PipelineMetricsTests` (102 checks) | any OS | clock sync, latency stages, percentiles, jitter, rates and drops, keyframe counters, queuing delay, benchmark files, overlay text (with the screen's refresh rate), payload layout |
| `AppLogicTests` (218 checks) | any OS | command line, status card texts (the list of Macs as rows, the countdown, F6 in every phase of a session), the list of Macs ([DEVICES.md](../DEVICES.md) D1: the Mac used last first, then by name; the highlight stays on its Mac while others come and go; one Mac chosen after 1 s; the last-used one among several after a 3 s countdown that any key stops; none used before: wait; after F6 nothing by itself; a mouse passing by does not stop a countdown, a click beside the rows does nothing; a number only chooses a Mac that has it, and is not kept for later; more than nine: scrolling, Page Up/Down, Home/End; one choice only; D2: the names chosen on the Macs, two with the same name tagged with the start of their IDs, the Mac used last found by its ID after it was renamed, another Mac with its old service name is not it, two answers claiming its ID shown with their addresses and not chosen by themselves, the highlight following a renamed Mac; D3: paired Macs first, the countdown only for a paired Mac, never by itself to a new Mac while a paired one is listed, Delete only for a paired Mac, the "pair again?" and "forget?" cards; D4: "… is showing on ‘Office PC’. Press Enter to move the display here.", "The display moved to ‘B’. Enter = bring it back.", the display free, a PC without a name, "busy pairing with another PC" only while connecting again; D5: "Pairing is closed on …" with Enter and F6), `address:port` on the command line, mouse mapping through letterbox/pillarbox, UTF-8, logging levels/file/rate limit, replay window, keyframe gate (hold, ask, retry, 300 ms limit, late/duplicate frames, renumbering) |
| `DiscoveryTests` (60 checks) | any OS | mDNS answers recorded from macOS (a D2 Mac's answer with its TXT record: ID, name, versions and port 9886; two Macs in one packet, an announcement with other services, goodbyes) and built ones: a Mac with two addresses, a Mac that moved, names with dots and apostrophes, names in other cases, other services ignored, a goodbye in the same answer, silence (gone after 10 s, back when it answers, only the silent one leaves); damaged and hostile packets (cut at every byte, pointer loops and forward pointers, label types, names over 255 bytes, odd record lengths, huge counts, 3000 random mutations): no crash, no loop, nothing invented |
| `IdentityTests` (57 checks) | any OS | handshake extensions (D2): the same bytes as the Mac's, hostile records (cut anywhere, repeated, wrong lengths, overlong UTF-8, surrogates, 5000 random inputs), names cleaned (control and direction characters, line breaks, length cut between characters, bad UTF-8 as U+FFFD, emoji kept), Mac IDs in hex; `receiver-settings.txt` (0.1.0's file, new keys, unknown lines kept, a value cannot add a line); `pairing.dat` text (a 0.1.0 file opens, 0.1.0 reads the new one) |
| `PairingTests` (54 checks) | any OS | every paired Mac (D3): the store written and read back, damaged records skipped and the rest kept, a newer version's file left alone, 50 Macs, the update from 0.1.0 and D2 (attached to the Mac it works with), device IDs per Mac, and every decision after KEY_EXCHANGE (stored key, ask first, no key here, reconnect once with the Mac's own device ID, Macs without an ID); deciding never changes the store |
| `SecureChannelTests` (100 checks) | Windows | CNG self-test, HKDF (RFC 5869), HMAC (RFC 4231), ECDH/key schedule/AES-GCM against the Mac's vectors, replay and forgery rejection, DPAPI; the extended handshake (D2): bytes, transcript, code and keys against the Mac's, a new Mac answering a 0.1.0 PC, one bit of the ID changed → other keys, the Mac's proof fails; `pairings.dat` (D3): 0.1.0's sealed `pairing.dat` brought over, attached, a second Mac, pairing again with its own device ID, sealed with DPAPI and read back, forgetting saved, a damaged file |
| `PointerTests` (71 checks) | any OS; Windows for the cursor part | pointer payloads (the Mac's bytes), hostile input, resampling, placement through the letterbox, which pointer shows when (F3, F4, Mac or PC moved last), building the Windows cursor |
| `NetworkTests` (116 checks) | any OS | DISPLAY_STATE and TAKE_DISPLAY (D4): the Mac's bytes; loss repair: parity bytes identical to the Mac's, frame assembly (any order, duplicates), repair of every single loss, bursts up to the group count, the last fragment, unrepairable groups, hostile headers, late frames, numbering restarts, the loss simulator; the delay monitor (queuing delay whatever the clock offset, overuse/normal/hold, a draining queue is not overuse, the link's capacity only while it was full, a keyframe's burst, spikes filtered, a lasting route change, the rate at a stream start, loss, the RATE_FEEDBACK layout); the link simulator (rate, queue, tail drop, packets held until they leave the link, in order, radio pauses) |
| `DisplayTests` (56 checks) | any OS; Windows for the DPI and refresh-rate part | swap chains tried per renderer mode (tearing, waitable, fallbacks), when a present may tear, per-monitor DPI awareness, scaled lengths/fonts/frames; stream colours: SPS parsing (the Mac encoder's real bytes and constructed variants), YCbCr→RGB per range and matrix |
| `tests/integration/run-loopback.sh` | Mac + MinGW + Wine | the real Mac sender (synthetic 720p60 frames, real VideoToolbox) ↔ the real Windows receiver networking (Windows build under Wine), on test ports: new pairing, paired reconnect, impostor key, wrong code, rejected pairing; encrypted streaming, timing, start codes, clock sync, statistics; pointer drawn by the receiver (real pointer image, a scripted path checked point by point, switched off and on, nothing sent unless asked); keyframes only on request (a frame dropped on purpose must be noticed and repaired by the Mac's keyframe within 300 ms; no periodic keyframes); colours (the harness feeds full-range NV12 like the app; every keyframe's SPS must say full-range BT.709); loss repair: `lossy` (1 % of the packets dropped on purpose; parity must rebuild ≥ 80 % of them and ≥ 97 % of the frames arrive) and `lossy-nofec` (the same without parity or pacing, for comparison); the Mac's pacing spread reported in SENDER_STATS; bitrate that follows the delay: `narrow` (an 8 Mbps link with a 200 ms queue in front of the receiver, the Mac starting at 20 Mbps: it must go below the link within 3 s, keep the queue under 40 ms on average and deliver ≥ 90 % of the frames) and `narrow-tiers` (the same with the old loss/RTT tiers, for comparison); `pauses` (a nearly idle desktop over a fast link that stops for 100 ms every second, like AWDL on a Mac: the bitrate must stay above 60 % of the start); frame rate: `fps120` (the receiver says its screen runs at 120 Hz: ~120 FPS, captured 7–9.5 ms apart, the Mac capturing and encoding at 100+ FPS), and every other run says 60 Hz and must stay at ~60 FPS; identity (D2): every session checks the Mac's ID and name, verified and stored with the pairing; through `mitm-proxy.py` the handshake is changed on the way — one bit of the Mac's ID (`tampered-id`), the identity removed and the flag cleared (`stripped`), the PC's HELLO extension removed (`stripped-hello`) — and no session may result; `EXDP_MAC_REF` / `EXDP_PC_REF` build one side from an old commit (67fa29b = 0.1.0) to check that old and new still pair and reconnect; every paired Mac (D3): two pretend Macs with different keys, A → B → A without a code, a pretend Mac with A's ID (no key; a wrong key) gets no code and no session and A's record stays, B forgotten while A stays, A forgetting the PC leads to a question and a new code; more than one PC (D4): "PC A" and "PC B" pair with a fresh Mac, then `d4-handoff` runs them in one process — while A shows the display, an empty connection, random bytes, a HELLO of random bytes, an unknown PC (gets a pairing request, never types the code; a second new PC meanwhile is told "busy" before any code and gets its code once the first has gone), 100 half-open connections and the paired PC B through them: no gap over 100 ms in A's frames, B connects and waits ("in use by PC A") with no video; B's Enter moves the display (A told "moved to PC B" and gets no more video), the Mac's Move back (the harness clicks it: `EXDP_MOVE_BACK=1`) and A's Enter bring it back; A's drop seen by the Mac (FIN) and not seen (a new connection while the old one looks alive) both show again within a second; `d4-reconnect` times the two drops five times each, also against the Mac before D4 (`EXDP_MAC_REF=9aedec7`); with `EXDP_OLD_PC_REF=67fa29b` an old receiver pairs (`d4-old-pair`), then is turned away as busy while A streams and retries quietly (`d4-old-busy`); the real pointer's image is only noted (it shows whatever the Mac's pointer looks like at that moment), the scripted arrow must arrive opaque |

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
EXDP_OLD_PC_REF=67fa29b EXDP_MODES="d5-old-closed" tests/integration/run-loopback.sh 15   # D5: a 0.1.0 PC and a closed Mac
# The update keeps the pairing: a 0.1.0 receiver pairs, this one reconnects in the same folder
EXDP_WORK=/tmp/up EXDP_PC_REF=67fa29b EXDP_MODES=pair tests/integration/run-loopback.sh 15
EXDP_WORK=/tmp/up EXDP_MODES=paired tests/integration/run-loopback.sh 15
EXDP_MODES="narrow narrow-tiers" tests/integration/run-loopback.sh 20   # only some runs
# Logs per run in the work directory it prints: harness-<n>-<mode>.log, client-…, sender-…
```
```bat
:: Windows
cd windows-receiver
cmake -B build -DEXDP_BUILD_TESTS=ON && cmake --build build --config Release && ctest --test-dir build -C Release
```

The portable C++ suites also build on macOS/Linux:
`c++ -std=c++17 -Isrc tests/AppLogicTests.cpp src/App/{Options,StatusText,MacChooser,Log}.cpp src/Decoder/KeyframeGate.cpp`, and
`c++ -std=c++17 -Isrc tests/DiscoveryTests.cpp src/Discovery/{MdnsMessage,ServiceTable}.cpp src/Network/HandshakeExtension.cpp`, and
`c++ -std=c++17 -Isrc tests/IdentityTests.cpp src/Network/HandshakeExtension.cpp src/App/Settings.cpp src/Security/PairingRecord.cpp`, and
`c++ -std=c++17 -Isrc tests/PairingTests.cpp src/Security/{PairingStore,PairingPolicy,PairingRecord}.cpp src/Network/HandshakeExtension.cpp`, and
`c++ -std=c++17 -Isrc tests/PointerTests.cpp src/Input/Pointer.cpp`, and
`c++ -std=c++17 -Isrc tests/DisplayTests.cpp src/Decoder/H264Sps.cpp`, and
`c++ -std=c++17 -Isrc tests/NetworkTests.cpp src/Network/{FrameAssembler,DelayMonitor}.cpp`.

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
10. **Names and a second Mac** (D2): on the Mac, click its name under the preview and rename it:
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
