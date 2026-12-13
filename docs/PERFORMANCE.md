# Performance

How the pipeline is measured, how to run a benchmark, and what has been measured so far.
Every number in this file and on the diagnostics overlay is a measurement. Nothing is estimated
or filled in.

## What is measured

Each video frame carries timestamps from capture on the Mac to scan-out on the PC.

| Stage    | From → to | Where |
|----------|-----------|-------|
| Capture  | frame on the Mac's screen (ScreenCaptureKit `displayTime`) → handed to VideoToolbox | Mac |
| Encode   | handed to VideoToolbox → encoder output callback | Mac |
| Send     | encoder output → UDP packetization starts (AVCC→Annex B, queue hop) | Mac |
| Network  | packetization starts → last fragment received | Mac→PC (clock-synced) |
| Queue    | frame complete → decode starts (waits for the render loop) | PC |
| Decode   | decode starts → NV12 picture out of Media Foundation | PC |
| Render   | NV12 out → `Present()` returned (CPU copy, texture upload, draw, present) | PC |
| Display  | `Present()` returned → vblank where the frame was scanned out (DXGI frame statistics) | PC |
| Total    | Mac `displayTime` → scan-out on the PC (to `Present()` if the driver gives no frame statistics) | clock-synced |

**Wire format.** Video packets have the `timing` flag (bit 1). The reassembled frame then starts
with a 40-byte `FrameTimingPrefix`: frame number, flags, capture, encode start, encode end and
send times, all in Mac host-clock µs. The receiver strips it before decoding. A receiver also
accepts frames without the prefix, so it still works with an older Mac build.

**Clock sync.** Network and Total compare Mac and PC timestamps. The receiver sends a PING once
per second (five at 200 ms intervals when a stream starts). The PING carries its QPC time; the
Mac's PONG returns the Mac clock and echoes the PING time. Of the last 8 round trips, the one with
the smallest RTT gives the offset, as in NTP's clock filter. The offset error is at most ±RTT/2
of that sample, and the overlay shows this bound as `clock sync ±x ms`.

**Rates and drops.**
- *Expected* frames come from the Mac's frame numbers, so frames whose every fragment was lost
  still count.
- *Dropped %* = (expected − shown) / expected over the last second.
- *Lost in network* = expected − received.
- *Skipped here* = received but never shown (decode queue trimmed, or a newer decoded frame
  replaced it before upload).

**Jitter.** RFC 3550 interarrival jitter, computed from Mac capture times and PC arrival times.
Clock offset cancels out, so it needs no sync.

**Process usage.**
- PC: CPU from `GetProcessTimes`, as % of all cores (Task Manager scale); working set and
  private bytes; GPU from the PDH `GPU Engine` counters for this PID (3D and VideoDecode engines,
  WDDM 2.x).
- Mac: CPU from `getrusage`, as % of all cores (multiply by the core count for Activity
  Monitor's scale); memory is `phys_footprint`.
- macOS has no public per-process GPU utilization API, so Mac GPU % is not reported.

## Where to see it

- **Windows overlay (F2).** FPS at every stage (capture, encode, receive, decode, shown), whether
  decoding runs on the GPU or CPU, presents per second and render CPU time, bitrate, RTT, jitter,
  drops, packet loss and lost packets rebuilt from parity, the Mac's pacing spread, how long
  packets waited in queues on the way (`Net wait`, with the verdict the Mac's bitrate follows),
  keyframes (received / asked for / frames held waiting for one), per-stage
  latency (avg / p95 / max over the last ~2 s), Mac and PC CPU/RAM, and GPU usage.
- **Windows console.** A two-line summary every 5 s.
- **Mac window.** Capture FPS and latency, encoder FPS, latency and bitrate (actual / target),
  send rate, RTT, end-to-end latency, packet loss, and this process's CPU and memory. Updated once
  per second; the RTT, end-to-end latency and loss come from the receiver.

## Running a benchmark

```powershell
cd windows-receiver
cmake -B build
cmake --build build --config Release
.\build\ExternalDisplayReceiver.exe --bench=60
```

Recording starts with the first displayed frame and runs for 60 s. The receiver then prints a
summary and exits; ESC stops early and keeps what was recorded. Files are written to the current
directory:

| File | Content |
|------|---------|
| `bench-<time>-frames.csv`  | one row per displayed frame: every stage in ms (empty = not measurable) |
| `bench-<time>-seconds.csv` | one row per second: FPS per stage, bitrate, loss, drops, jitter, RTT, PC CPU/RAM/GPU, Mac CPU/RAM/FPS, keyframes / keyframe requests / frames held / packets rebuilt, the queuing delay on the way and its verdict (normal / hold / overuse) in that second |
| `bench-<time>-summary.txt` | avg / p50 / p95 / p99 / max per stage, averages of the per-second values, RAM start → end |

Percentiles come from fixed-size histograms (0.1 ms bins), so memory stays flat even in
multi-hour runs. The seconds file shows leaks (RAM trend) and slow FPS or latency degradation.

For comparable numbers:
- Build the Mac app in **Release** (Xcode: Product → Scheme → Edit Scheme → Run → Build
  Configuration → Release). Debug Swift is several times slower in tight loops.
- Show moving content (a video, or a 60 FPS animation such as https://www.testufo.com). A static
  screen produces no frames, since ScreenCaptureKit only delivers changes.
- Record which network you used (5 GHz Wi-Fi, 2.4 GHz, Ethernet) and the distance to the access
  point.

## Unit tests

The latency arithmetic, clock sync, percentiles, jitter, rates, benchmark files and payload
layout are tested by `PipelineMetricsTests` (plain C++, any OS). The full test list is in
[TESTING.md](TESTING.md).

## Results so far

### Sharp text (ROADMAP R12)

Measured 2026-12-12 on the development MacBook Air (M2, 8 GB, macOS 27.2.1, on mains power) with
`tools/screens-bench.sh sharpness …`. The case is a 1920×1080 PC at 125 %, whose logical size is
1536×864. Results go to `tools/screens-bench/.build/results/sharpness-*`, with enlarged pictures.

**Why text was soft.** Up to here, the PC's screen had one pixel a point (1536×864), and the PC
stretched it to 1920×1080 with a bilinear filter. `sharpness codec` draws a page of text (body
text, 10–11 pt grey text, coloured text, code, a table) as macOS draws it and takes it to the PC
each way. The reference is the best picture at the PC's pixels: the page drawn at 2× and scaled
with Lanczos. PSNR is in dB; higher is closer.

| Way | Scaling alone | Through the encoder (first frame after the whole page changed) |
|---|---|---|
| 1× at 1536×864, stretched by the PC (up to 1.1.1) | 29.4 | 29.3 |
| 1× stretched with a bicubic filter | 31.0 | 30.9 |
| Retina (3072×1728) scaled to 1920×1080 on the Mac, shown 1:1 (now) | 39.6 (bilinear) to 99 (Lanczos) | 50.1 |

- The encoder is not what softened the text. At 25 Mbps the low-latency rate control gives the
  first frame after a whole new page 94–133 KB and about 50 dB, even at 8 Mbps.
- A page that scrolls and stops is about 57–60 dB.
- Encoding the same picture again ("sharpen when still") adds only about 1.5 dB, so it was not
  built.

**On the screen** (`sharpness screen`): a real virtual display, the page drawn live by AppKit,
captured by ScreenCaptureKit as the app captures it.
- With hiDPI on, macOS offers each size handed to it (in points) both at 1× and as Retina, when
  the Retina pixels fit the descriptor's maxPixels. It lists the Retina modes only with
  `kCGDisplayShowDuplicateLowResolutionModes`. It switched to a Retina 1920×1080 (3840×2160
  pixels) but refused a Retina 3840×2160.
- Enlarged 8×, ScreenCaptureKit's own scaling of the Retina picture to 1920×1080 shows clearly
  sharper text than the 1× picture stretched (mean edge strength 6.3 against 5.5, Lanczos 7.3).
  It is a little less smooth than Lanczos. `captureResolution = .best` made no difference.
- ScreenCaptureKit tags its frames' colour samples as "left" (H.264's location 0). The PC now
  reads them there.

**The cost** (`sharpness speed`): encode time, submit to output, of a page scrolling 4 px a
frame, the app's session settings, interleaved runs.

| | 60 FPS average / p95 | 120 FPS average / p95 |
|---|---|---|
| 1536×864 (light) | 5.0 / 6.7 ms | 5.6 / 6.6 ms |
| 1536×864, one reference frame | 4.8 / 5.8 ms | 5.0 / 5.6 ms |
| 1920×1080 (sharp) | 8.6 / 9.7 ms | 8.6 / 9.4 ms |
| 1920×1080, one reference frame (now) | 8.6 / 9.5 ms | 8.2 / 9.2 ms |

- Sharp costs the encoder about 3 ms a frame at this size: about 4 ms for each million pixels.
  So a sharp stream has at most 1920×1200 worth of pixels (about 9 ms). A larger PC gets that
  many, never fewer than light, and stretches the rest.
- At 120 FPS that would leave no room (8.3 ms a frame), so a screen streams light above 60 FPS.

**Won back** (`sharpness latency`): the time from a change on a PC's screen (a colour that changes
at a random moment) until its captured frame is in the app, with capture at 60 FPS, 40 changes
each.

| PC's screen | at 60 Hz: average / median / p95 | at 120 Hz: average / median / p95 |
|---|---|---|
| 1×, captured at 1536×864 | 20.7 / 18.4 / 38.8 ms | 13.0 / 11.3 / 23.6 ms |
| Retina, captured at 1920×1080 | 23.2 / 21.6 / 38.7 ms | 13.6 / 13.6 / 24.2 ms |

- A Retina screen scaled to the PC's pixels costs the capture 0.6–2.5 ms.
- Running the screen at 120 Hz saves 8–10 ms, also for a stream at 60 FPS: a change waits half as
  long for the next refresh.
- High always did this. Balanced now does it too, so Balanced is quicker than before even with
  sharp text. Only Battery Saver keeps 60 Hz, since macOS then draws the screen half as often.
- macOS switched to Retina screens of 1706×960, 2048×1152 and 2560×1440 points (3412×1920 up to
  5120×2880 pixels) and refused a Retina 3840×2160, so the app asks for Retina pixels up to
  5120×2880.
- Since 1.1.2 every resolution in a PC's menu is Retina, not only the first. The largest case
  (2026-12-13, same Mac, 120 Hz, 40 changes each): a 2560×1440 screen for a 1920×1080 PC,
  captured at 1920×1080, takes 16.5 ms average, median 17.2, p95 23.0 as Retina (5120×2880
  pixels) and 14.9 / 12.4 / 22.2 ms at 1×. That is about 1.6 ms more on average, within one
  refresh. The encoder's time does not change: it always gets the PC's pixels.
- Apple's `PrioritizeEncodingSpeedOverQuality` and `MaxH264SliceBytes` are refused by the
  low-latency encoder (−12900). One reference frame is accepted and a little faster.

### Clarity (1.1.3)

Measured 2026-12-13 on the development MacBook Air (M2, 8 GB, macOS 27.2.1, on mains power) with
`tools/screens-bench.sh clarity codec` (offline) and `clarity screen` (a temporary Retina display at
120 Hz, the page drawn live by AppKit, capture at 60 FPS). The PC is 1920×1080. "Small text" is
the page's 13 pt body text and its 11 pt grey line. PSNR is in dB against the Retina picture made
small with Lanczos (the best picture at the PC's pixels); higher is closer.

**Why text was still soft.** Since R12 a PC's Retina screen was made as small as the PC's pixels
by ScreenCaptureKit's own scaling. Enlarged, its letters are bold and uneven, and blotchy at
2560×1440 on a 1920×1080 PC.

| PC's screen, Retina picture → the PC's pixels | ScreenCaptureKit scales (up to 1.1.2) | FrameScaler, Lanczos-3 (now) |
|---|---|---|
| 1536×864 points: 3072×1728 → 1920×1080 (1.6 : 1) | 27.2 dB | 55.1 dB |
| 2560×1440 points: 5120×2880 → 1920×1080 (2.67 : 1) | 27.2 dB | 45.4 dB |

- Small text, live capture. Over the whole page every way scores about 30 dB: the menu bar's
  clock differs between captures.
- Offline, against a plain bilinear scaler (a GPU's sampler without a filter): 33.3 → 55.3 dB at
  1.6 : 1, 36.0 → 55.1 dB at 2 : 1, 24.9 → 45.3 dB at 2.67 : 1.
- Through the encoder (40 Mbps), the first frame after the whole page changed keeps 47.7–48.9 dB of
  brightness.
- The real app (`f1-follow`) made every step smaller on the GPU: 3072×1728, 3840×2160 and
  2560×1440 to 1920×1080, and this Mac's 3840×2486 to 1670×1080 for Mirror.

**The cost** (live, 40 changes each):

| | Ready for the encoder: ScreenCaptureKit scales | Captured whole + FrameScaler | The scaling alone |
|---|---|---|---|
| 1536×864 | 15.1 / 15.8 ms average (median 13.7 / 15.3), two runs | 18.9 ms (median 18.3) | 1.40 ms, p95 1.88 |
| 2560×1440 | 16.7 / 15.7 ms (median 15.6 / 15.2) | 19.6 ms (median 20.0) | 2.77 ms, p95 4.59 |

- About 3–4 ms more for a change of the whole screen: the scaling, and ScreenCaptureKit delivering
  the larger whole picture 0.6–2 ms later. The two runs of the old way differ by up to 1.6 ms.
- The GPU idles between frames at a low clock, so a frame costs about three times its back-to-back
  time. Measure paced at the frame rate, not back to back.
- The GPU's own time a frame at 60 FPS, 1.6 / 2.67 : 1, offline:

  | Version | GPU time a frame |
  |---|---|
  | First version | 5.2 / 8.2 ms |
  | Unrolled, taps fixed when made | 2.8 / 5.9 ms |
  | Reading four bytes a texel (four brightness pixels, two colour samples), down first | 1.3 / 2.5 ms |
  | A thread four rows or four columns from one window (now) | 0.9 / 1.6 ms |

  Each frame adds about 0.7 ms more: 0.2 ms getting the commands ready, 0.3 ms for the GPU to
  start, and 0.2 ms to wake after it.
- Lanczos-2 is no quicker now (texture reads, not taps, cost the time) and softer (38.8 dB small
  text). An 8-bit picture between the passes saves 6 % and costs 3 dB.
- Tried and left:
  - VideoToolbox's pixel transfer (the hardware scaler): 21–25 dB on small text, 3–6 ms.
  - Metal Performance Shaders' Lanczos: the same quality, 3.6–6.3 ms.

**Colour from brightness on the PC** (offline, through the encoder, R, G and B):

| | Bilinear colour (up to 1.1.2) | From brightness, 2×2 window | From brightness, 4×4 (now) |
|---|---|---|---|
| Coloured text on white, 1536×864 | 30.2 dB | 38.7 dB | 42.4 dB |
| Dark code (a code editor's theme), 1536×864 | 39.2 dB | 44.4 dB | 46.1 dB |
| Coloured text, 2560×1440 | 32.3 dB | 39.3 dB | 44.4 dB |

- It costs the Mac and the network nothing.
- The PC fits the lines in a pass at the colour's resolution: 960×540 for 1080p, 32 texture reads
  each. The picture's pass reads two texels more a pixel.
- Not yet timed on a PC's GPU. The compile tests ran under Wine, not on a real PC.

### The Dock on a PC's screen (1.1.2)

Measured 2026-12-13 on the development MacBook Air (M2, macOS 27.2.1, on battery) with
`tools/screens-bench.sh dockfull`, `dockpause` and `dockhid`, and in the app's own engine with
`EXDP_REAL_CAPTURE=1 EXDP_MODES=f1-follow tests/integration/run-loopback.sh`. A temporary PC's
screen of 1536×864 points, the Dock at the bottom.

**Why it never came.** The glide at the bottom edge (EdgeHold) brought the Dock to a PC's screen
with this Mac's desktop showing, with windows over the PC's screen, and after Mirror and Extend.
It did not bring it while that screen was being captured, whichever way: as the app captures it,
with the pointer in the picture, or with the Dock's own windows left out. A PC's screen is
captured all the time its PC shows it.

**When macOS decides** (`dockpause`, this Mac's screen on a desktop; the time is from the pointer
reaching the bottom):

| The capture of the PC's screen | The Dock | Picture still |
|---|---|---|
| none | came after 457 ms | — |
| running all along (the app up to 1.1.1) | did not come | — |
| stopped before the pointer reached the edge, started after the glide | came after 455 ms | 2.4 s |
| stopped 0.3 s after the pointer reached the edge | did not come | — |
| stopped before, started again as soon as the Dock came | came after 453 ms | 738 ms |
| stopped for 0.3 s only, around the pointer's arrival | came after 447 ms | 360 ms |
| running, moves posted like a mouse's (IOHIDPostEvent) | did not come | — |

- macOS decides as the pointer reaches the edge. The capture only has to be stopped then; running
  again 0.1 s later, the Dock still came, at the usual time.
- So the app (DockPause) keeps the pointer two points inside the edge until the capture has
  stopped, then glides it onto the edge, and captures again 0.25 s later. In the app's engine
  (f1-follow): the capture stopped in 13 ms, ran again after 332 ms, and the PC's picture stood
  still at most 361 ms. The Dock came, and the frames went on. Starting a capture again takes
  40–60 ms to its first frame.
- With an app full screen on this Mac's own screen, nothing brought the Dock to the PC's
  screen. That includes the glide, seven other motions and moves posted like a mouse's
  (IOHIDPostEvent, `dockhid`), captured or not, and after a click on the PC's screen. The app
  then does not pause the picture.

### Several screens at once (SCREENS.md S1)

Measured 2026-12-04 on the development MacBook Air (M2, 8 GB, macOS 27.2.1) with
`tools/screens-bench.sh`. It uses the app's own encoder code and the app's way of making virtual
displays, and it does not touch the app's settings, pairings or log. Results go to
`tools/screens-bench/.build/results/`.

**Encoders.** The app's settings (hardware, low-latency rate control, Constrained High).
Synthetic frames scroll like a web page. Each row: 1.5 s of warm-up, then 8 s measured, on mains
power (`encode-20261204-165240`):

| Screens | Size | FPS | Frames out (slowest) | Encode avg | Encode p95 | Slower than a frame | Verdict |
|---|---|---|---|---|---|---|---|
| 1 | 1920×1080 | 60 | 59.6 | 7.5 ms | 9.0 ms | 0 % | fine |
| 2 | 1920×1080 | 60 | 59.9 | 10.2 ms | 13.6 ms | 1 % | fine |
| 3 | 1920×1080 | 60 | 59.4 | 14.5 ms | 20.7 ms | 40 % | at the limit |
| 4 | 1920×1080 | 60 | 48.2 | 101.9 ms | 106.4 ms | 100 % | too much |
| 1 | 1920×1080 | 120 | 117.8 | 8.0 ms | 11.8 ms | 13 % | fine |
| 2 | 1920×1080 | 120 | 98.0 | 50.3 ms | 54.9 ms | 100 % | too much |
| 1 | 2560×1440 | 60 | 59.9 | 10.1 ms | 10.8 ms | 2 % | fine |
| 2 | 2560×1440 | 60 | 58.5 | 16.8 ms | 18.5 ms | 35 % | at the limit |
| 3 | 2560×1440 | 60 | 38.1 | 25.9 ms | 34.0 ms | 100 % | too much |
| 4 | 2560×1440 | 60 | 28.9 | 34.3 ms | 42.7 ms | 100 % | too much |

What it means:
- All screens share one hardware encoder. It carries about **400 million pixels a second** at
  most (width × height × FPS, added up over the screens). Over that, every screen slows down
  together: 4 × 1080p60 gets 48 FPS each, 2 × 1080p120 gets 98, 3 × 1440p60 gets 38.
- Up to about **250 million** (2 × 1080p60, 1 × 1440p60, 1 × 1080p120), a frame takes about as
  long as with one screen. 3 × 1080p60 (373 million) still keeps 60 FPS, but adds about 7 ms on
  average and 12 ms at p95.
- An overloaded encoder queues frames: 4 × 1080p60 waits 100 ms per frame. Lowering the frame
  rate of every screen to stay under the limit is better than letting frames queue.
- The processor is not the limit: under 3 % of all cores. (The memory column of the raw results
  is the bench's own frames.)

**Ten minutes warm** (`soak-20261204-165449`: 3 × 1080p60, the most that kept 60 FPS, on mains
power). There was no slowdown: every 30 s, the slowest encoder gave 59.1–60.0 FPS, 14.2–15.8 ms on
average and 20.4–22.8 ms at p95. The heat state stayed "nominal" for all 10 minutes, and memory
stayed flat (220 MB, the bench's frames). The fanless Air carries this load without throttling.

**Virtual displays** (`displays-20261204-165002`, and two follow-up checks):
- **Four at once work.** This M2 supports one physical external display, but that limit does not
  apply to virtual ones. Each display is there 0.4–0.5 s after it is created and goes 26–82 ms
  after it is released. They hold no power assertion.
- **A new display starts at 120 Hz,** even when 60 Hz is listed first. The app switches it
  afterwards (`VirtualDisplayManager.switchRefresh`).
- **Identity.** macOS refuses a second display with the same vendor, product and serial number:
  `initWithDescriptor:` returns nil. The same product with another serial number works. Today the
  app uses serial number 0 and a product number made from the width. So two copies of the app at
  the same width (1920×1080 and 1920×1200 count as the same) cannot both make a display.
- **Place.** A display moved with `CGConfigureDisplayOrigin` (kept permanently, as System Settings
  does), then removed and created again with the same serial number, comes back in the same
  place. Another serial number goes to the default place, to the right of the built-in display.
- **Windows.** When a display goes, its windows move to the built-in display, but onto a Space
  that is not showing (once, parked off-screen at (−4467, 316)). They disappear from view. When
  the same display comes back, macOS moves them back to it.
- **Removal.** A display goes when its `CGVirtualDisplay` object is freed. Two things keep it
  alive:
  - the private classes hand out autoreleased references, which need an autorelease pool that
    drains. The app's main run loop has one; a command-line tool needs its own;
  - `VirtualDisplayManager` keeps one more reference (`takeUnretainedValue` after alloc/init
    through `perform`). Its display stays until the app quits, so *Remove* and `stopAll()` leave
    an invisible display behind, with any windows on it. To fix in SCREENS.md S2.
- **Don't block the main thread.** macOS changes displays in a transaction that waits for every
  app's main thread. A main thread that sleeps while it waits for its display stalls the change:
  in the bench's first run, 3 of 4 displays appeared only once the main thread was free.

**Sleep.** On mains power this Mac's screen sleeps after 3 minutes without input, and the system
after 1 minute (`pmset -g custom`). The app allows idle system sleep, and only input from the PC
counts as activity. Virtual displays hold no power assertion. So with PCs that only watch, the
Mac should go to sleep after about 3 minutes. The `capture` run below shows whether capturing
changes that.

**Still to measure** (needs Screen Recording and the PCs, see SCREENS.md S1): capturing and
encoding 2–3 screens together, the screen asleep and the lid closed while capturing, and two PCs
on Wi-Fi at once.

### Localhost loopback (synthetic frames, no network hardware)

Run during development on an Apple M2 (2026-10-13). This used the real Mac `StreamSender` and
VideoToolbox encoder (1280×720 synthetic frames at 60 FPS), and the real C++ `StreamReceiver`
(MinGW build under Wine) over 127.0.0.1. It validates the protocol and the measurements; it is
**not** a LAN result.

| | |
|---|---|
| Frames | 1,192 received / 1,192 expected, 0 packets lost, all with timing prefix |
| Encode (VideoToolbox, 720p) | avg 6.0 ms, p95 7.3 ms |
| Send | avg 0.07 ms |
| Network (localhost + Wine) | avg 2.2 ms, p95 2.7 ms |
| Clock sync | RTT ≈ 0.7–1.4 ms, offset error bound ±0.25 ms |

### Watching another screen (SCREENS.md S4)

A PC that watches another screen costs no capture and no encoding: the screen's one encoder
serves every PC that shows it. Each watcher costs one more copy of that screen's stream on the
network (and one more encryption of each packet, a few µs). The limits are rules, not
measurements: the bitrate follows the slowest PC that shows a screen but never goes below half
of what its own PC's link carries (without its own PC: the fastest watcher's); a watcher below
that for 5 s goes back to its own screen; keyframes at most every 300 ms while several PCs show a
screen. The Mac's own screen is captured and encoded only while somebody watches it, and counts
against the encoder's budget like any screen (S1).

In the loopback test (`s4-watch`, 2026-12-05, this Mac, localhost, four runs with the 64- and the
32-bit receiver): three PCs watched a 1280×720 screen. A watcher showed it 12–32 ms after asking.
In 8 s the screen's PC and the two good watchers each got all 480–481 frames, with no gap over
34 ms, while the third lost a fifth of its packets. The screen's bitrate stayed at exactly half of
its own PC's (about 12.3 of 24.5 Mbps) until the lossy watcher was sent back after 10 s, then went
back to its own PC's at once.

### This Mac's display asleep, and staying awake (SCREENS.md S5)

Measured 2026-12-10 on the development MacBook Air (M2, on battery) with
`tools/screens-bench.sh sleep`: one virtual display with a page scrolling on it, captured as the
app does, while `pmset displaysleepnow` put the displays to sleep (`sleep-20261210-191047`,
`sleep-20261210-191219`):

| Phase | Frames a second |
|---|---|
| before | 55–56 |
| this Mac's display asleep (the PC's screen too) | 0 — ScreenCaptureKit stops the capture: "Failed to find any displays or windows to capture" (-3815) |
| after the wake | 0 — the stopped capture does not start again by itself |
| after starting the capture again | 57 |

So while a PC shows a screen the app keeps this Mac's display on (an assertion against idle
display sleep, besides the one against idle system sleep while a PC is connected), and a capture
stopped while the displays slept starts again when they wake, on the same screen.

The Mac's sleep settings here: system sleep after 1 minute and the display after 10 minutes on
battery (3 on mains), the lock 5 minutes after the display turns off. Before S5, PCs that only
watched lost their pictures when the display slept, and the Mac slept a minute later.

With S5, two PCs that only watched for 30 minutes (loopback `s5-awake`, 2026-12-10, on battery,
without caffeinate): the Mac held its assertion at all 361 checks (every 5 s), never slept, and sent
each PC 3,390–3,600 frames every minute (the lowest while the window and sleep benches ran beside
it; the longest pause 0.9 s). With the app's own engine (`s5-display-sleep`): while the displays
slept, no frames; 1.1 s after they woke, both PCs' pictures were back on the same screens.

The app's engine also showed that removing one PC's virtual display can make macOS stop another
screen's capture ("no capture source") while that display stays. That capture is started again
after 0.25 s on the same display (before S5 the screen was made again, its windows moved).

### Three PCs for 30 minutes (SCREENS.md S7)

Loopback `s7-soak`, 2026-12-10, this Mac on mains power, synthetic frames: three receivers go round
and round through every S2–S5 event (173 rounds, 866 events in 30 minutes; about 86,000–98,000
frames per PC).

| Run | Memory, the Mac (after round 2 → end) | Memory, the 3 receivers | The Mac held up a frame 100 ms or more | Pauses over 100 ms at the PCs |
|---|---|---|---|---|
| The Mac in use, 2.2 GB swapped | 20 → 21 MB | 21 → 13 MB | once: two screens encoded 140–170 ms late at the same moment (the machine) | 3 (440, 439, 109 ms) |
| A quiet Mac | 20 → 20 MB | 22 → 13 MB | never | 1 moment, all three PCs at once (111–133 ms), frames sent on time: the test process |

Before the run found it, a PC connecting again and again held every other PC's video up 40–70 ms:
the pairings file was written on the network queue.

### Mac sender optimizations (Phase 16)

Same synthetic 60 FPS stream (~22 Mbps), measured before/after on an M2:

| Change | Before | After |
|--------|--------|-------|
| Sender process, Debug build, 26 s run | 8.56 s CPU (≈ 5.3 % of all cores) | 7.60 s CPU (≈ 3.4–4.1 %) |
| CRC-32 per UDP packet, 1 s of 40 Mbps (Debug / Release) | 69 / 19 ms CPU | 24 / 2.4 ms CPU (slicing-by-8) |
| Preview, 2560×1600 source | full size, 30 FPS: 78 ms CPU/s, 492 MB/s GPU→CPU readback | 960 px, ≤ 10 FPS: 12 ms CPU/s, 23 MB/s (0 with Preview off) |

Other changes (not separately benchmarked):
- Network counters are no longer pushed to the main thread per UDP packet (~3,600 dispatches/s at
  40 Mbps, each one a SwiftUI update). The UI now pulls them once per second.
- The capture callback no longer publishes stats to SwiftUI on every frame.
- TCP_NODELAY on the Mac control socket.
- QUALITY_REPORT carries the real RTT. It used to be 0, which kept adaptive bitrate from ever
  reacting to queueing delay.

### Real LAN results

#### Phase 16 baseline — 2026-10-14, Wi-Fi, 60 s (`bench-20261014-103135`)

| Stage | avg | p50 | p95 | p99 | max (ms) |
|-------|----:|----:|----:|----:|----:|
| Capture | 1.0 | 0.05 | 2.2 | 21.2 | 171 |
| Encode | 8.3 | 7.4 | 13.1 | 15.8 | 71 |
| Send | 0.4 | 0.2 | 0.7 | 3.8 | 107 |
| Network | 10.3 | 4.5 | 58.3 | 80.5 | 169 |
| Queue | 15.6 | 11.5 | 45.3 | 58.3 | 79 |
| **Decode** | **102.0** | 74.5 | 178.1 | 554.5 | 2635 |
| Render | 6.8 | 7.2 | 11.1 | 11.8 | 24 |
| **Display** | **45.2** | 49.5 | 49.7 | 49.8 | 50 |
| **Total** | **188.5** | 157.6 | 259.6 | 648.1 | 2698 |

Other numbers from the same run:
- 30.6 FPS shown of 39.9 received; 20.6 % of frames dropped, 564 of them on the PC.
- 8.6 Mbps, RTT 9.7 ms, jitter 9.1 ms, packet loss 0.011 %.
- PC CPU 9.5 %, GPU 3D 8.5 %, **GPU video decode 0.0 %**. Mac CPU 3.8 %.

What it showed:
1. **Decoding ran in software on the CPU.** The GPU's video engine sat at 0 %. Decoded pictures
   were also only collected when the *next* frame was submitted, so each picture waited for the
   frame behind it. When the decoder was full, the input frame was thrown away, corrupting the
   picture until the next keyframe.
2. **Display ≈ 3 refreshes** (49.5 ms, nearly constant): DXGI's default queue of up to 3
   presented frames.
3. **Queue**: frames waited for the vsync-paced render loop before decoding started.

#### Phase 17 / version 2 — awaiting measurement

Same benchmark after the changes below. Compare against the table above. The benchmark summary
now records the decoder (hardware/software), the renderer mode and 32/64-bit, so runs on
different laptops can be compared.

### 120 Hz (smoothness step 7)

The encoder on an M2, 2026-11-05: the app's VideoEncoder settings (hardware, low-latency rate
control), synthetic content scrolling like a web page, 6 s per row:

| Size | 60 FPS: per frame | 120 FPS: per frame | 120 FPS: frames a second |
|---|---|---|---|
| 1920×1080 | 8.3–8.5 ms | 8.1–8.2 ms | 119.7 |
| 1920×1200 | 7.3 ms | 7.0 ms | 118.8 |
| 2560×1440 | 10.2–10.4 ms | 9.8–10.0 ms | 92–95 (too slow: 60 FPS) |
| 2560×1600 | 10.7–11.2 ms | 10.6–10.8 ms | 85–87 (too slow: 60 FPS) |

At 1920×1080 the encode call returns at once; from 1920×1200 up it blocks until the frame is
done. A frame does not take longer at 120 FPS, but at 1920×1080 the encoder is busy nearly all
the time, so the Mac uses more power on High at 120 FPS.

What 120 Hz should save on a 120 Hz screen: about 4 ms of waiting before capture and 4 ms before
the frame shows, on average. That is not measured yet (it needs the real app and a 120 Hz PC).
Compare `--bench=60` with `--bench=60 --max-fps=60` on the same laptop. The summary records the
screen's refresh rate.

### Bitrate that follows the delay (smoothness step 6)

Loopback, 2026-11-03: the real Mac sender and VideoToolbox encoder against the real Windows
receiver networking (64- and 32-bit), 720p60, 20 s per run. The Mac starts at 20 Mbps, behind
an 8 Mbps link with a 200 ms queue (`--simulate-link=8000`):

| | Follows the delay | Loss/RTT tiers (`--adapt=tiers`) |
|---|---|---|
| Below the link after | under 1 s (first cut at 0.1 s) | 12.4–12.7 s |
| Queue on the link, last 10 s, average | 2.4–3.2 ms | 32–77 ms |
| Frames that arrived | 99.4–99.5 % | 16.6–19.5 % |
| Packets lost after the first 2 s | 0 | ~8,700–8,900 |

Cost: one 16-byte message every 100 ms from the PC. The video bitrate settles at 5.5–6.5 Mbps on
the 8 Mbps link (with parity and headers, about 80–90 % of it). It rises slowly until a small
queue appears, then cuts by 15 %.

On Wi-Fi, compare `--bench=60` with `--bench=60 --adapt=tiers`. The summary's `Net wait` line
gives the time spent in overuse.

### Loss repair and pacing (smoothness step 5)

Loopback, 2026-11-03: the real Mac sender and VideoToolbox encoder against the real Windows
receiver networking (64- and 32-bit), 720p60, 20 s per run, 1 % of the packets dropped on
purpose (`--simulate-loss=1`):

| | Parity + pacing | Neither (as before) |
|---|---|---|
| Frames that arrived | 98.7 % | 73.5–74.2 % |
| Lost packets rebuilt | 329–336 | 0 |
| Keyframes | 22 | 117 |

Cost:
- About 3 parity packets per frame at this size (≈10 % more data).
- Pacing spreads a large frame's datagrams over about 1.05 ms (measured on the Mac, up to about
  2 ms when it is busy). Frames of up to 8 packets are not paced.

On Wi-Fi, compare `--bench=60` with `--pacing=off` and `--fec=off`.

### Capture in the encoder's format (smoothness step 4)

M2, synthetic 1080p at 60 FPS, the app's encoder settings (2026-11-03):

| Encoder input | Stream says | Encode avg | Encode p95 |
|---|---|---|---|
| BGRA (before) | video range, colours unspecified | 7.95 ms | 10.77 ms |
| `420f` + BT.709 tags (now) | full range, BT.709 | 8.32 ms | 9.27 ms |

The average is unchanged; the slow frames are about 1.5 ms faster. The capture side (one
conversion instead of two) shows in the benchmark's Capture/Encode stages on real hardware. The
larger effect of this step is correct colours.

### Display path (smoothness step 3) — awaiting measurement

Per-monitor DPI awareness and the optional present-at-once mode change the Display stage.
Compare `--bench=60` with `--bench=60 --present=immediate` on each laptop; the summary records
window size, scale and present mode. DXGI's frame statistics are tied to refreshes, so with
tearing the Display stage may not show the whole gain. PresentMon shows the real present mode.

### Keyframes only on request (smoothness step 2)

Loopback, 2026-11-03 (real VideoToolbox encoder, 720p60, 64- and 32-bit receiver):

| | Before | After |
|---|---|---|
| Keyframes in a 20 s stream | ~20 (one per second) | 2 (stream start, one repair) |
| A frame missing (dropped on purpose in the test) | decoded damaged until a keyframe: the requested one after packet loss, or the next periodic one (≤ 1 s) when the frame went missing on the PC | noticed at once, the picture held; keyframe 8–27 ms after the request; 1–3 frames held |

On real Wi-Fi the benchmark's Network p95/p99 and frame drops show the effect of the missing
bursts (step 0 vs. step 2 runs).

### Encryption cost (protocol v2)

AES-256-GCM over every video packet, measured on an M2 with CryptoKit (Release build). Packets
are 1,348-byte payloads:

| Stream | Packets/s | CPU for encryption |
|---|---:|---:|
| 25 Mbps | 2,250 | 4.2 ms/s (0.4 % of one core) |
| 40 Mbps | 3,600 | 8.0 ms/s (0.8 % of one core) |

Adds 24 bytes per datagram (8-byte counter + 16-byte tag): 1.7 % of a full packet. Windows
decryption uses CNG (AES-NI); it is not measured here, because Wine's numbers would not represent
real Windows. The benchmark's PC CPU column shows it on real hardware.

### Soak: 10 minutes, encrypted, localhost

2026-10-23, Apple M2: the Mac sender harness (real StreamSender, VideoToolbox, AES-GCM; 720p60
synthetic frames) streamed to the Windows receiver networking code (MinGW build under Wine)
for 10 minutes. The Mac sender's memory was sampled every 30 s:

| Time | 0 s | 1 min | 2 min | 3 min | 4 min | 5 min | 6 min | 7 min | 8 min | 9 min | 10 min |
|---|---|---|---|---|---|---|---|---|---|---|---|
| Mac RSS (MB) | 47.2 (start-up) | 22.5 | 22.1 | 18.7 | 22.1 | 17.7 | 21.2 | 16.3 | 16.2 | 16.3 | 19.8 |
| Mac CPU (% of one core) | 26 | 23 | 25 | 18 | 13 | 16 | 23 | 25 | 24 | 28 | 29 |

Result: **35,986 of 35,986 frames received, 0 lost, 0 bad start codes, 600 keyframes**, every
frame with timing. Encode 5.8 ms avg, network 1.1 ms avg, RTT 0.7 ms, clock sync ± 0.23 ms.
Memory stays between 16 and 23 MB after start-up with no upward trend: no leak in the sender,
encryption or statistics paths. Most of the CPU is the harness drawing its synthetic frames.

This covers the code, not the hardware: the GPU, decoder and Wi-Fi need the real-hardware
stress runs in [TESTING.md](TESTING.md#stress-30-min--1-h--4-h).

### Phase 17 changes (power and latency)

| Change | Why (from the baseline) |
|--------|-------------------------|
| Hardware H.264 decoding: the decoder gets the renderer's D3D11 device (`IMFDXGIDeviceManager`); pictures stay on the GPU and are copied GPU→GPU into an NV12 texture sampled as R8 + R8G8. Software decoding is the automatic fallback. | Decode 102 ms avg on the CPU, video engine 0 %. Also removes the per-frame CPU copy and texture upload. |
| Decoder: full output drained after every input and when frames are pending; on `MF_E_NOTACCEPTING` the input is resubmitted, not dropped. | Pictures waited for the next frame; dropped inputs corrupted the picture. |
| Swap chain: frame-latency waitable object, maximum frame latency 1. The loop waits for the slot, *then* decodes whatever arrived and presents the newest picture. | Display ≈ 49.5 ms (3-frame queue). |
| Event-driven render loop: sleeps in `MsgWaitForMultipleObjectsEx` until a frame arrives (event set by the network thread), a window message, or a timer. It renders only when the picture or overlay changed. | Rendered 60× per second even on a static screen; frames waited for the next vsync before decoding. |
| Mac: VideoToolbox low-latency rate control with the Constrained High profile, hardware required (falls back to the normal encoder if refused). | Measured on M2 at 1080p: 9.2 → 6.7 ms avg, p95 12.3 → 7.0 ms, same bitrate, same CPU. Forced keyframes verified. |
| Mac: preview paused while streaming (toggle to keep it). | Each preview is a GPU→CPU readback; the picture is on the PC anyway. |
| Mac: `ProcessInfo.beginActivity(.userInitiatedAllowingIdleSystemSleep)` while capturing. | App Nap would throttle the sender while its window is hidden, which is exactly when the PC display is in use. Idle sleep stays allowed. |

## Known limitations

- **Capture** starts at ScreenCaptureKit's `displayTime`, so WindowServer compositing before that
  moment is not included.
- **Display** needs DXGI frame statistics for the flip-model swap chain. If the driver doesn't
  provide them (or numbers them differently), the receiver logs it once; Display then shows
  `n/a` and Total ends at `Present()`. The vblank wait (0–16.7 ms at 60 Hz) is then missing from
  Total.
- **Network and Total** are accurate to ± the clock sync bound shown on the overlay. A sample
  slightly below zero (within the bound) is shown as 0; one further below is discarded.
- **Mac GPU %** is not available (no public API).
- **Software decoding fallback**: used when the GPU has no D3D11 video support, cannot sample
  NV12, or rejects the stream. The console says `Decoder ... (SOFTWARE — CPU decoding)` and the
  overlay shows `decode ... (CPU)`. Benchmark summaries record which decoder ran.
- **Rendered FPS** (overlay, `rendered_fps` column) counts presents. A static screen with the
  overlay hidden presents nothing, which is the intended power saving, not a stall.
