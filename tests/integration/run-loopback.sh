#!/bin/bash
# =============================================================================
# run-loopback.sh — End-to-end test: real Mac sender ↔ real Windows receiver
# =============================================================================
# On a Mac with Xcode, mingw-w64 and Wine (brew install mingw-w64 wine-stable):
#   tests/integration/run-loopback.sh [seconds] [x86_64|i686]
#
# Builds copies of both apps' networking/crypto code on test ports 19876/19877
# (a running External Display app on 9876 is left alone), then:
#   pair       new pairing — code shown on the "Mac", typed on "Windows", approved
#   paired     reconnect with the stored key, no code
#   impostor   wrong key for a known device ID → refused → pairs again
#   wrongcode  wrong code typed → refused, new code → pairs
#   rejected   the Mac user rejects → no session, no video, no retries
# Streaming runs send encrypted synthetic 720p60 video and check frames,
# timing, H.264 start codes, clock sync and statistics, and the pointer drawn
# by the receiver (RECEIVER_CAPS → CURSOR_SHAPE / CURSOR_POSITION; switched
# off and on again in the paired run, never asked for in the wrongcode run), and
#   lossy      paired, 1 % of the packets dropped on purpose: parity rebuilds them
#   lossy-nofec the same without parity or pacing, for comparison
#   narrow     an 8 Mbps link with a 200 ms queue: the bitrate follows the delay
#   narrow-tiers the same with the old loss/RTT tiers, for comparison
#   pauses     a nearly idle desktop over a fast link that stops for 100 ms
#              every second (AWDL on a Mac): the bitrate must not collapse
#   fps120     paired, the receiver says its screen runs at 120 Hz: the Mac
#              must stream ~120 FPS (every other run says 60 Hz: ~60 FPS)
# keyframes only on request: one frame is dropped on purpose and must be
# repaired by a keyframe within 300 ms. The harness feeds full-range NV12 like
# the app's capture, and the stream must say full-range BT.709 in its SPS.
# Every session also checks the Mac's ID and name (DEVICES.md D2), and through
# mitm-proxy.py (port 19878) the handshake is changed on the way and must fail:
#   tampered-id    one bit of the Mac's ID
#   stripped       the Mac's identity removed and its flag cleared (a fake 0.1.0 Mac)
#   stripped-hello the receiver's HELLO extension removed
# Every paired Mac (DEVICES.md D3), in this order, with a second Mac on port
# 19886 (EXDP_INSTANCE=2) and pretenders using Mac A's ID:
#   d3-pair-a, d3-pair-b      a fresh PC pairs with A, then B: A's pairing stays
#   d3-paired-a, d3-paired-b  switching A → B → A without a code
#   d3-pretend-new            A's ID, none of A's keys, asks for a new pairing:
#                             the user is asked, no code, A's key untouched
#   d3-pretend-key            A's ID and a wrong key: this PC's key is refused,
#                             the user is asked, nothing deleted
#   d3-paired-a2              the real A still connects without a code
#   d3-forget-b               B forgotten on the PC: A untouched
#   d3-mac-forgot             A forgot this PC: asked, yes, a new code
# More than one PC (DEVICES.md D4), each with its own pairings, name and UDP port:
#   d4-pair-a, d4-pair-b      "PC A" and "PC B" pair with a fresh Mac
#   d4-handoff                A shows the display; an empty connection, random
#                             bytes, an unknown PC (a second new one meanwhile is
#                             told "busy"), 100 half-open connections and
#                             B must not interrupt it (no gap over 100 ms); B
#                             waits until Enter; the Mac's Move back; A's Enter;
#                             A's drops: back within a second
#   d4-reconnect (not in the default list) A's two kinds of drop, timed; with
#                             EXDP_MAC_REF=9aedec7 the same against the Mac
#                             before D4, for comparison:
#     EXDP_MAC_REF=9aedec7 EXDP_EXPECT_MAC_ID=1 EXDP_MODES="d4-pair-a d4-reconnect" tests/integration/run-loopback.sh 15
# Pairing only when you ask for it (DEVICES.md D5). Every other run opens
# pairing at the start (EXDP_PAIRING=open), as if "Pair a new PC…" was clicked.
#   d5-pairing                a fresh Mac: the first PC pairs without a click;
#                             then closed: an unknown PC gets no request and
#                             waits for Enter; "Pair a new PC…" and Enter: it
#                             pairs; two unknown PCs at once: one request at a
#                             time, in order ("Not my PC" for the first), the
#                             second cannot use the first one's code; five
#                             failed attempts close pairing; so does its time
# What each PC may do (DEVICES.md D6), the test acting as the Mac's user:
#   d6-rights                 three PCs pair; view only: input and clipboard are
#                             dropped and counted on the Mac; "ask each time";
#                             "ask before it takes the display"; forgotten on the
#                             Mac: told and disconnected within a second; a PC
#                             forgets the Mac and tells it (a goodbye)
#   d6-restart                both apps started again: both lists as left
# When the PC cannot find the Mac (DEVICES.md D7; discovery is off in every run):
#   d7-address                a typed address pairs and streams and is remembered;
#                             the next start uses it without typing or a code; a
#                             Mac with a dead address listed first is reached on
#                             the other within 3 s; a name is resolved
# Several devices (DEVICES.md D8):
#   d8-ports                  another program holds TCP 19876 (here) and UDP
#                             19877 (the client): the Mac listens on 19877 and
#                             says who holds 19876, the video comes on another
#                             UDP port; a second receiver gets its own
#   d8-two-by-two             two Macs (the second on 19886) and two PCs, the
#                             whole sequence (ReceiverClient.cpp): pairing all
#                             four ways, two pictures at once, switching, both
#                             PCs waking together, quitting, the kept display
#                             running out, the Mac sleeping with two PCs
#                             waiting, two PCs with one name, an old address
#                             that is the other Mac's now, waiting quietly
# Attacks (DEVICES.md D9, the threat table in docs/SECURITY.md):
#   d9-attacks                PC A pairs, then goes through someone in the
#                             middle who records it: clicks and clipboard pass,
#                             nothing readable crosses, only the handshake is
#                             plaintext; the recording played again gets no
#                             session; strangers' messages out of turn end
#                             their connection, five failures make the address
#                             wait, a flood does not flood the log; a goodbye
#                             in A's name without its key removes nothing; PC C
#                             through someone who changes HELLO, PAIR_ACCEPT's
#                             flag, an encrypted message, or adds a plaintext
#                             click; C forgotten, then its old key: nothing; a
#                             pretend Mac's every refusal and FORGOTTEN in
#                             plaintext delete nothing; made-up video packets
#                             are rejected; A is never interrupted; both
#                             security records name it all. Then no log holds
#                             the clipboard text, a code or a key
# A screen for each PC (SCREENS.md S2; every run above has one PC at a time,
# EXDP_MAX_SCREENS=1, and checks that it is exactly as before):
#   s2-screens                up to 4 screens: three PCs pair; each gets a screen
#                             of its own at its size (B's logical size, C before
#                             S2 the Mac's size); only A's input reaches the Mac;
#                             C behind a link that loses a fifth of its packets
#                             causes no gap over 100 ms for A or B; A drops: its
#                             screen and (S3) the mouse and keyboard are kept
#                             for it; A is back on its screen with them; A
#                             leaves: its screen goes at once, B gets them
#   s2-full                   up to 2 screens: A and B show; C waits ("full"), D
#                             before S2 waits ("in use by PC A, PC B") and its
#                             Enter moves nobody; A leaves: C gets a screen
# One PC controls, the others watch (SCREENS.md S3):
#   s3-control                up to 4 screens, control free after 3 s: A, B (F9
#                             at once) and C (F9 asks first); only the PC in
#                             control has its input and clipboard taken; F9 on B
#                             moves control within 50 ms; Give back; the Mac's
#                             user keeps it from C, then gives it; free after a
#                             pause; kept for A while it reconnects, taken at
#                             once by C then; C leaves: B gets it; B view only:
#                             A gets it, B's F9 refused; no gap over 100 ms in
#                             anyone's frames
# Watching another screen (SCREENS.md S4):
#   s4-watch                  up to 4 screens, four PCs: B without the right is
#                             refused (in the security record); B, C and D may
#                             watch and watch A's screen (its size, then its
#                             frames; A told who watches); B and C get every
#                             frame A gets for 8 s, no gap over 100 ms; D at
#                             20 % loss lowers the bitrate at most to half of
#                             A's, is too slow and shows its own screen again;
#                             B takes control while watching: its input lands on
#                             A's screen, then on its own; C watches the Mac's
#                             own screen (made while watched); A leaves: C's
#                             watching ends ("gone")
# The Mac as a hub (SCREENS.md S5):
#   s5-hub                    three PCs (C before S5): the Mac holds its power
#                             assertion while PCs are connected and lists each
#                             PC's numbers; "Give the mouse and keyboard" to C;
#                             "Stop this screen" for B: told, disconnected, does
#                             not come back by itself, Enter brings it back; the
#                             same for C, which hears "not allowed"; no gap over
#                             100 ms for the others; all leave: assertion let go
#   s5-awake                  two PCs only watch for EXDP_AWAKE_MINUTES (default
#                             2; SCREENS.md asks for 30): the assertion held all
#                             the time, the Mac never slept, frames all along.
#                             Not in the default list; run it without caffeinate
# Two monitors on one PC (SCREENS.md S6):
#   s6-two-monitors           up to 4 screens: A shows its first monitor, then
#                             its second (the Mac said it takes one; A's pairing,
#                             no code; left of the first), B its own: a screen
#                             more, A's first never replaced and without a gap;
#                             the mouse and keyboard are A's on both of its
#                             screens (B's input dropped); F9 on B, then on A's
#                             second monitor; B may watch both of A's screens,
#                             A neither of its own; the second monitor moves,
#                             drops and comes back (kept), closes (gone at once);
#                             one PC at a time: A's second monitor hears
#                             DISCONNECT and stays away, A's first keeps the
#                             display, a second monitor trying anyway is turned
#                             away after its proof; A's next connection hears
#                             no second monitor, and with several screens again
#                             it does
# Pairing with the Mac's password:
#   p1-password               pairing closed: without a password on the Mac a new
#                             PC hears so; with one it is asked for it (no request
#                             on the Mac); a wrong one; the right one pairs it and
#                             it streams, and comes back without it; a PC before
#                             passwords still hears "closed"; "Pair a new PC…"
#                             still shows a code; five wrong ones close the gate;
#                             WHO is answered with the Mac's name and ID and
#                             nothing shows; the password is in no log; PC A's
#                             picture never waits 100 ms for any of it
# Reliability (SCREENS.md S7):
#   s7-soak                   three PCs that may all watch, round and round for
#                             EXDP_SOAK_MINUTES (default 3; SCREENS.md asks for
#                             30 on mains power): F9, input, watching a PC's and
#                             the Mac's screen, a drop and return, Give, Stop
#                             this screen and Enter, leaving and coming back; a
#                             PC connected twice at once gets one screen; no
#                             PC's events pause another's frames over 100 ms
#                             and the Mac holds up none (every test PC pausing
#                             at once with the frames sent on time is the test's
#                             own Wine process: listed, not counted); memory
#                             (the Mac's and the receivers') does not grow.
#                             Not in the 32-bit default list (as d9-attacks)
#   f1-follow                 real mode only (1.1): PC A's screen (1536×864): another
#                             resolution chosen in the Mac's window, then in System
#                             Settings, then its own again; System Settings mirrors
#                             it to this Mac's screen and back; Mirror and Extend in
#                             the Mac's window. Each time the PC gets the new size
#                             and frames, on the same display; then A's pointer goes
#                             to the bottom of its screen and stays: where the Dock
#                             goes is noted, not counted (in this setup it stays;
#                             tools/screens-bench.sh dockhold is the Dock's check)
#   s5-display-sleep          real mode only (below): two PCs' screens; this
#                             Mac's displays sleep 8 s (pmset displaysleepnow)
#                             and wake: both pictures back within 3 s, on the
#                             same screens; both power assertions held meanwhile
# The app's own engine (EXDP_REAL_CAPTURE=1; runs s2-screens, s3-control,
# s4-watch, s5-hub, s5-display-sleep and s6-two-monitors — where macOS really
# puts a PC's second screen — unless EXDP_MODES says otherwise): the harness is
# built with every file of the
# Mac app except its windows, as "Loopback Mac.app" (signed with this Mac's
# Apple Development certificate when there is one, so macOS remembers what it
# allowed), and started through `open`: ScreenCaptureEngine makes real virtual
# displays, captures them with ScreenCaptureKit, moves the real pointer and the
# keyboard focus. Needs Screen Recording and Accessibility for "Loopback Mac":
# the first run asks for both and stops; allow them, run again. A separate
# program (screen-content) scrolls a page on every PC's screen, since the app
# leaves its own windows out of the picture. Do not use the Mac meanwhile.
# With EXDP_OLD_PC_REF=<commit> (e.g. 67fa29b, version 0.1.0) also:
#   d4-old-pair               that old receiver pairs with the same Mac
#   d4-old-busy               while A shows the display, the old receiver is
#                             turned away ("busy"), retries quietly, never shows
#   d5-old-closed             pairing closed: that old receiver is turned away
#                             and retries quietly; "Pair a new PC…" 5 s later:
#                             it pairs
# Old versions (DEVICES.md rule 3): EXDP_MAC_REF=<commit> or EXDP_PC_REF=<commit>
# builds that side from git instead of this tree, e.g. 67fa29b (version 0.1.0):
#   EXDP_MAC_REF=67fa29b EXDP_MODES="pair paired" tests/integration/run-loopback.sh 15
# EXDP_WORK=<folder> keeps the pairings between invocations, e.g. a 0.1.0
# receiver pairs, then this one must connect without a code (the update):
#   EXDP_WORK=/tmp/up EXDP_PC_REF=67fa29b EXDP_MODES=pair tests/integration/run-loopback.sh 15
#   EXDP_WORK=/tmp/up EXDP_MODES=paired tests/integration/run-loopback.sh 15
# The client's error output is kept beside its log (client-<n>-<mode>.err);
# EXDP_WINEDEBUG=+seh logs every crash there with its address (the client is
# built with -g). Nothing is advertised on the network (Bonjour stripped, localhost only).
# =============================================================================
set -euo pipefail
SECONDS_PER_RUN=${1:-20}
ARCH=${2:-x86_64}
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="${EXDP_WORK:-$(mktemp -d "${TMPDIR:-/tmp}/exdp-loopback.XXXXXX")}"
mkdir -p "$WORK"
rm -rf "$WORK/src" "$WORK/mac" "$WORK/old-pc" "$WORK/old-mac" "$WORK/old-pc2"   # build copies; pairings and logs stay
MAC="$ROOT/mac-sender/ExternalDisplay"
WIN="$ROOT/windows-receiver/src"
HARNESS_SRC="$ROOT/tests/integration/MacSenderHarness.swift"
CLIENT_SRC="$ROOT/tests/integration/ReceiverClient.cpp"
echo "Work directory: $WORK"

for port in 19876 19878; do
    if lsof -nP -iTCP:$port -sTCP:LISTEN >/dev/null 2>&1; then
        echo "Port $port is in use — stop the other test first"; exit 1
    fi
done

# An old version of one side, from git (DEVICES.md rule 3)
if [ -n "${EXDP_MAC_REF:-}" ]; then
    mkdir -p "$WORK/old-mac"
    git -C "$ROOT" archive "$EXDP_MAC_REF" mac-sender/ExternalDisplay tests/integration/MacSenderHarness.swift | tar -x -C "$WORK/old-mac"
    MAC="$WORK/old-mac/mac-sender/ExternalDisplay"
    HARNESS_SRC="$WORK/old-mac/tests/integration/MacSenderHarness.swift"
    export EXDP_EXPECT_MAC_ID=${EXDP_EXPECT_MAC_ID:-0}   # a Mac from before D2 has no ID
    echo "Mac side from $EXDP_MAC_REF"
fi
if [ -n "${EXDP_PC_REF:-}" ]; then
    mkdir -p "$WORK/old-pc"
    git -C "$ROOT" archive "$EXDP_PC_REF" windows-receiver/src tests/integration/ReceiverClient.cpp | tar -x -C "$WORK/old-pc"
    WIN="$WORK/old-pc/windows-receiver/src"
    CLIENT_SRC="$WORK/old-pc/tests/integration/ReceiverClient.cpp"
    echo "Windows side from $EXDP_PC_REF"
fi

# ── Mac side (Swift) ──
mkdir -p "$WORK/mac" "$WORK/home" "$WORK/pairings"
for f in Network/Protocol.swift Network/FrameParity.swift Security/PairingManager.swift Security/SecureChannel.swift \
         Security/MacIdentity.swift Input/PointerMonitor.swift Encoder/VideoEncoder.swift Encoder/EncoderConfig.swift \
         Encoder/H264Converter.swift Encoder/DelayRateController.swift Encoder/AdaptiveQuality.swift \
         Encoder/QualityPreset.swift Encoder/FrameRate.swift Performance/HostClock.swift Performance/RollingWindow.swift \
         Performance/ProcessMetrics.swift App/Log.swift App/AppInstance.swift Network/ConnectionPolicy.swift \
         Security/PairingWindow.swift Network/ListeningPort.swift App/SecurityLog.swift Display/ScreenPlan.swift \
         Network/ControlPolicy.swift Network/WatchPolicy.swift Encoder/ViewerRates.swift App/KeepAwake.swift \
         Security/P256Map.swift Security/PasswordPairing.swift; do
    if [ -f "$MAC/$f" ]; then cp "$MAC/$f" "$WORK/mac/"; fi   # an old version has fewer files
done
sed -i '' -e 's/tcpPort: UInt16 = 9876/tcpPort: UInt16 = 19876/' -e 's/udpPort: UInt16 = 9877/udpPort: UInt16 = 19877/' "$WORK/mac/Protocol.swift"
sed -e 's/            listener.service = NWListener.Service(/            _ = NWListener.Service(/' \
    -e 's/            listener.service = makeService()/            listener.service = nil/' \
    -e 's/params.acceptLocalOnly = false/params.acceptLocalOnly = true/' "$MAC/Network/StreamSender.swift" > "$WORK/mac/StreamSender.swift"
REAL="${EXDP_REAL_CAPTURE:-0}"
if [ "$REAL" = 1 ]; then
    # Every file of the app but its windows: the engine, capture, displays, input
    for f in $(cd "$MAC" && find . -name '*.swift' ! -name ExternalDisplayApp.swift ! -name ContentView.swift ! -path './UI/*'); do
        base=$(basename "$f")
        [ -f "$WORK/mac/$base" ] || cp "$MAC/$f" "$WORK/mac/$base"   # the patched copies above stay
    done
fi
cp "$HARNESS_SRC" "$WORK/mac/main.swift"   # top-level code needs main.swift
SDK="$(xcrun --sdk macosx --show-sdk-path)"
xcrun swiftc -sdk "$SDK" -swift-version 5 -O $([ "$REAL" = 1 ] && echo "-D REAL_CAPTURE") -o "$WORK/harness" "$WORK"/mac/*.swift
if [ "$REAL" = 1 ]; then
    # In one place for every run (git ignores .build): macOS keeps what it allowed for this copy
    APP="$ROOT/tests/integration/.build/Loopback Mac.app"
    rm -rf "${APP:?}"; mkdir -p "$APP/Contents/MacOS"
    cp "$WORK/harness" "$APP/Contents/MacOS/harness"
    cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>com.externaldisplay.loopback-mac</string>
    <key>CFBundleName</key><string>Loopback Mac</string>
    <key>CFBundleExecutable</key><string>harness</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
    IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null | grep -o '"Apple Development[^"]*"' | head -1 | tr -d '"')
    if [ -n "$IDENTITY" ] && codesign --force --sign "$IDENTITY" "$APP" >/dev/null 2>&1; then
        echo "Loopback Mac.app signed with this Mac's Apple Development certificate"
    else
        codesign --force --sign - "$APP" >/dev/null 2>&1
        echo "Loopback Mac.app signed ad hoc: macOS asks for its permissions again after every build"
    fi
    xcrun swiftc -sdk "$SDK" -swift-version 5 -O -o "$WORK/screen-content" "$ROOT/tests/integration/ScreenContent.swift"
    # Screen Recording and Accessibility, asked for once
    rm -f "$WORK/permissions.txt"
    # It asks, and stays open until Accessibility is switched on (at most 10 minutes): an app that
    # quits at once is not listed in System Settings. Screen Recording counts from its next start.
    permitted() { grep -q "screen-recording=1 accessibility=1" "$WORK/permissions.txt" 2>/dev/null; }
    rm -f "$WORK/permissions.txt"
    echo "Loopback Mac asks for Screen Recording and Accessibility; waiting up to 10 minutes for them…"
    open -W -n --stdout "$WORK/permissions.txt" --stderr /dev/null "$APP" --args --check-permissions --wait
    for _ in $(seq 1 20); do [ -s "$WORK/permissions.txt" ] && break; sleep 0.25; done
    if ! permitted; then
        rm -f "$WORK/permissions.txt"
        open -W -n --stdout "$WORK/permissions.txt" --stderr /dev/null "$APP" --args --peek-permissions
        for _ in $(seq 1 20); do [ -s "$WORK/permissions.txt" ] && break; sleep 0.25; done
    fi
    if ! permitted; then
        echo "Loopback Mac needs Screen Recording and Accessibility ($(cat "$WORK/permissions.txt" 2>/dev/null)):"
        echo "  System Settings → Privacy & Security → Screen & System Audio Recording → Loopback Mac on"
        echo "  System Settings → Privacy & Security → Accessibility → Loopback Mac on"
        echo "  (on a macOS that lists them together: Device Control and Data Access → Loopback Mac on)"
        echo "Then run this again."
        exit 2
    fi
    echo "Loopback Mac may record the screen and use Accessibility"
fi

# ── Windows side (C++, MinGW) ──
cp -R "$WIN" "$WORK/src"
sed -i '' -e 's/TCP_PORT         = 9876/TCP_PORT         = 19876/' -e 's/UDP_PORT         = 9877/UDP_PORT         = 19877/' "$WORK/src/Network/Protocol.h"
build_client() {   # <source folder> <client source> <exe>
    local sources=()
    for f in Network/StreamReceiver.cpp Network/HandshakeExtension.cpp Network/FrameAssembler.cpp Network/DelayMonitor.cpp \
             Security/PairingManager.cpp Security/PairingRecord.cpp Security/PairingStore.cpp Security/PairingPolicy.cpp \
             Security/Crypto.cpp Security/SecureChannel.cpp Security/P256Map.cpp Security/PasswordPairing.cpp Network/WhoProbe.cpp \
             Input/Pointer.cpp Decoder/KeyframeGate.cpp Decoder/H264Sps.cpp Performance/ClockSync.cpp \
             Performance/PipelineMetrics.cpp App/Log.cpp Network/UdpPort.cpp App/SecurityLog.cpp; do
        if [ -f "$1/$f" ]; then sources+=("$1/$f"); fi   # an old version has fewer files
    done
    "$ARCH-w64-mingw32-g++" -std=c++17 -O2 -g -DUNICODE -D_UNICODE -DWIN32_LEAN_AND_MEAN -DNOMINMAX -D_WIN32_WINNT=0x0A00 \
        -Wno-unknown-pragmas -I"$1" "$2" "${sources[@]}" -o "$3" -static -lws2_32 -lbcrypt -lcrypt32 -liphlpapi -lpsapi
}
build_client "$WORK/src" "$CLIENT_SRC" "$WORK/client.exe"
# D4: an old receiver beside this one (its own folder and UDP port 19882)
if [ -n "${EXDP_OLD_PC_REF:-}" ]; then
    mkdir -p "$WORK/old-pc2" "$WORK/old-pc-run"
    git -C "$ROOT" archive "$EXDP_OLD_PC_REF" windows-receiver/src tests/integration/ReceiverClient.cpp | tar -x -C "$WORK/old-pc2"
    sed -i '' -e 's/TCP_PORT         = 9876/TCP_PORT         = 19876/' -e 's/UDP_PORT         = 9877/UDP_PORT         = 19882/' \
        "$WORK/old-pc2/windows-receiver/src/Network/Protocol.h"
    build_client "$WORK/old-pc2/windows-receiver/src" "$WORK/old-pc2/tests/integration/ReceiverClient.cpp" "$WORK/old-pc-run/client.exe"
    echo "Old receiver for d4-old-*: $EXDP_OLD_PC_REF"
fi

export WINEPREFIX="${WINEPREFIX:-$WORK/wineprefix}" WINEDEBUG="${EXDP_WINEDEBUG:--all}"   # e.g. +seh: crashes in client-*.err
# A fresh Wine prefix takes up to ~30 s to set up on its first start. Do it now:
# otherwise the first run's client connects late and the harness ends mid-run.
wine cmd /c exit >/dev/null 2>&1 || true
# A crash under Wine must not put a dialog ("client.exe has encountered a serious
# problem") on the screen of whoever runs this: Wine's debugger writes to
# client-*.err only
wine reg add 'HKCU\Software\Wine\WineDbg' /v ShowCrashDialog /t REG_DWORD /d 0 /f >/dev/null 2>&1 || true
win() { echo "Z:$(echo "$1" | tr / '\\')"; }   # a Unix path as Wine sees it
CODEFILE_WIN="$(win "$WORK/code.txt")"
result=0
HARNESS=""; HARNESS2=""; SQUATTER=""
cleanup() {
    for p in $HARNESS $HARNESS2 $SQUATTER ${CONTENT:-}; do kill "$p" 2>/dev/null || true; done
    [ "${REAL:-0}" = 1 ] && pkill -f "Loopback Mac.app/Contents/MacOS/harness" 2>/dev/null || true
}
trap cleanup EXIT
# EXDP_MODES="narrow narrow-tiers" runs only those; logs: <work>/{harness,client,sender}-<n>-<mode>.log
run=0
D3_RUNS="d3-pair-a d3-pair-b d3-paired-a d3-paired-b d3-pretend-new d3-pretend-key d3-paired-a2 d3-forget-b d3-mac-forgot"
D4_RUNS="d4-pair-a d4-pair-b d4-handoff"
[ -n "${EXDP_OLD_PC_REF:-}" ] && D4_RUNS="$D4_RUNS d4-old-pair d4-old-busy"
D6_RUNS="d6-rights d6-restart"
D7_RUNS="d7-address"
D8_RUNS="d8-ports d8-two-by-two"
D9_RUNS="d9-attacks"
S2_RUNS="s2-screens s2-full"
S3_RUNS="s3-control"
S4_RUNS="s4-watch"
S5_RUNS="s5-hub"
S6_RUNS="s6-two-monitors"
S7_RUNS="s7-soak"
P1_RUNS="p1-password"
# Not by default for the 32-bit receiver: under Wine (WoW64 on Rosetta) Wine
# itself crashes in about half of these runs, inside its 32-bit layer (a page
# fault at an address in no module, never in this code), during the relay steps.
# EXDP_MODES=d9-attacks still runs it there.
[ "$ARCH" = i686 ] && D9_RUNS=""
# The same for the long run: it reconnects dozens of times, and the 32-bit receiver under Wine
# (WoW64 on Rosetta) crashed in Wine's own exception handling at a reconnect, an address in no
# module (2026-12-10, EXDP_WINEDEBUG=+seh). EXDP_MODES=s7-soak still runs it there.
[ "$ARCH" = i686 ] && S7_RUNS=""
D5_RUNS="d5-pairing"
[ -n "${EXDP_OLD_PC_REF:-}" ] && D5_RUNS="$D5_RUNS d5-old-closed"
FRESH_PC=("$WORK/pairings.dat" "$WORK/pairing.dat" "$WORK/device_id.dat")   # D3 file, 0.1.0/D2 file, device ID
if [ "$REAL" = 1 ]; then
    EXDP_MODES="${EXDP_MODES:-s2-screens s3-control s4-watch s5-hub s5-display-sleep s6-two-monitors f1-follow}"
    "$WORK/screen-content" > "$WORK/screen-content.log" 2>&1 &
    CONTENT=$!
fi
for name in ${EXDP_MODES:-pair paired lossy lossy-nofec fps120 narrow narrow-tiers pauses impostor wrongcode rejected tampered-id stripped stripped-hello $D3_RUNS $D4_RUNS $D5_RUNS $D6_RUNS $D7_RUNS $D8_RUNS $D9_RUNS $S2_RUNS $S3_RUNS $S4_RUNS $S5_RUNS $S6_RUNS $P1_RUNS $S7_RUNS}; do
    run=$((run + 1))
    echo; echo "=== Run: $name ==="
    rm -f "$WORK/code.txt"
    mode=$name                      # what the client checks
    duration=$SECONDS_PER_RUN
    target=127.0.0.1
    port=19876
    macdir="$WORK/pairings"
    PROXY=""
    unset EXDP_INSTANCE EXDP_MAC_NAME EXDP_FORGET_PCS EXDP_EXPECT_MAC_NAME EXDP_EXPECT_RECORDS EXDP_FORGET_NAME
    unset EXDP_PC_DIR EXDP_PC_NAME EXDP_UDP_PORT EXDP_PC_B_DIR EXDP_PC_C_DIR EXDP_PC_D_DIR EXDP_MOVE_BACK
    unset EXDP_PAIRING_SECONDS EXDP_OPEN_PAIRING_FILE EXDP_OPEN_PAIRING_FILE_WIN EXDP_NOT_MY_PC EXDP_PAIRING_OPEN_AFTER
    unset EXDP_PC_X_DIR EXDP_PC_Y_DIR EXDP_PC_Z_DIR EXDP_PC_W_DIR
    unset EXDP_ASK_GRACE EXDP_MAC_COMMAND_FILE EXDP_MAC_COMMAND_FILE_WIN EXDP_MAC_REPORT_FILE EXDP_MAC_REPORT_FILE_WIN
    unset EXDP_PORT_FILE EXDP_KEEP_SECONDS EXDP_MAC2_PORT EXDP_CODE_FILE_2_WIN EXDP_OPEN_PAIRING_FILE_2_WIN \
          EXDP_MAC2_COMMAND_FILE_WIN EXDP_MAC2_REPORT_FILE_WIN EXDP_PC_E_DIR EXDP_PC_F_DIR EXDP_MAC_NAME_1
    unset EXDP_FAILURE_PAUSE EXDP_PC_SECURITY_LOG_WIN EXDP_SECRETS_FILE_WIN EXDP_CONTROL_FREE_AFTER
    export EXDP_MAX_SCREENS=1   # S2: one PC at a time, as before; the s2 runs say otherwise
    MAC2DIR=""; HARNESS2=""; SQUATTER=""
    export EXDP_PAIRING=open   # D5: as if "Pair a new PC…" was clicked; the D5 runs say otherwise
    [ "$mode" = wrongcode ] || [ "$mode" = rejected ] && rm -f "${FRESH_PC[@]}"
    [ "$mode" = rejected ] && duration=8
    case "$mode" in tampered-id|stripped|stripped-hello)
        # A fresh receiver pairs through someone in the middle (DEVICES.md D2)
        rm -f "${FRESH_PC[@]}"
        python3 -I "$ROOT/tests/integration/mitm-proxy.py" 19878 19876 "$mode" > "$WORK/proxy-$run-$mode.log" 2>&1 &
        PROXY=$!
        target=127.0.0.1:19878
        duration=12 ;;
    esac
    case "$name" in   # D3: which Mac, and what the PC must hold afterwards
        d3-pair-a)
            rm -f "${FRESH_PC[@]}"
            mode=pair; export EXDP_EXPECT_RECORDS=1 ;;
        d3-pair-b|d3-paired-b)
            macdir="$WORK/pairings-b"; port=19886; target=127.0.0.1:19886
            export EXDP_INSTANCE=2 EXDP_MAC_NAME="Loopback Mac B" EXDP_EXPECT_MAC_NAME="Loopback Mac B" EXDP_EXPECT_RECORDS=2
            [ "$name" = d3-pair-b ] && mode=pair || mode=paired ;;
        d3-paired-a|d3-paired-a2)
            mode=paired; export EXDP_EXPECT_RECORDS=2 ;;
        d3-pretend-new)
            # A's ID and name, none of A's keys
            macdir="$WORK/pretend-new"; rm -rf "$macdir"; mkdir -p "$macdir"
            cp "$WORK/pairings/identity.json" "$macdir/"
            mode=pretend-new; duration=12; export EXDP_EXPECT_RECORDS=2 ;;
        d3-pretend-key)
            # A's ID, and this PC's device ID with a wrong key
            macdir="$WORK/pretend-key"; rm -rf "$macdir"; mkdir -p "$macdir"
            cp "$WORK/pairings/identity.json" "$macdir/"
            python3 -I - "$WORK/pairings/pairings-v2.json" "$macdir/pairings-v2.json" <<'PY'
import base64, json, sys
devices = json.load(open(sys.argv[1]))
for device in devices.values():
    device["pairingKey"] = base64.b64encode(bytes([0x42] * 32)).decode()
json.dump(devices, open(sys.argv[2], "w"))
PY
            mode=pretend-key; duration=12; export EXDP_EXPECT_RECORDS=2 ;;
        d3-forget-b)
            mode=forget-paired; export EXDP_FORGET_NAME="Loopback Mac B" EXDP_EXPECT_RECORDS=1 ;;
        d3-mac-forgot)
            mode=mac-forgot; export EXDP_FORGET_PCS=1 EXDP_EXPECT_RECORDS=1 ;;
    esac
    case "$name" in   # D4: one Mac, several PCs, each in its own folder
        d4-pair-a)
            rm -rf "$WORK/pairings-d4" "$WORK/pc-a"; mkdir -p "$WORK/pc-a"
            macdir="$WORK/pairings-d4"; mode=pair
            export EXDP_PC_DIR="$(win "$WORK/pc-a")" EXDP_PC_NAME="PC A" ;;
        d4-pair-b)
            rm -rf "$WORK/pc-b"; mkdir -p "$WORK/pc-b"
            macdir="$WORK/pairings-d4"; mode=pair
            export EXDP_PC_DIR="$(win "$WORK/pc-b")" EXDP_PC_NAME="PC B" EXDP_UDP_PORT=19879 ;;
        d4-handoff)
            rm -rf "$WORK/pc-c" "$WORK/pc-d"; mkdir -p "$WORK/pc-c" "$WORK/pc-d"
            macdir="$WORK/pairings-d4"; duration=45
            export EXDP_PC_DIR="$(win "$WORK/pc-a")" EXDP_PC_B_DIR="$(win "$WORK/pc-b")" \
                   EXDP_PC_C_DIR="$(win "$WORK/pc-c")" EXDP_PC_D_DIR="$(win "$WORK/pc-d")" EXDP_MOVE_BACK=1 ;;
        d4-old-pair)
            rm -f "$WORK"/old-pc-run/*.dat
            macdir="$WORK/pairings-d4"; mode=pair ;;
        d4-old-busy)
            macdir="$WORK/pairings-d4"; duration=20
            export EXDP_PC_DIR="$(win "$WORK/pc-a")" ;;
        d4-reconnect)
            macdir="$WORK/pairings-d4"; mode=d4-reconnect; duration=30
            export EXDP_PC_DIR="$(win "$WORK/pc-a")" ;;
    esac
    case "$name" in   # D5: when unknown PCs may pair
        d5-pairing)
            rm -rf "$WORK/pairings-d5" "$WORK"/pc5-*; rm -f "$WORK/open-pairing"
            for pc in a b x y z w; do mkdir -p "$WORK/pc5-$pc"; done
            macdir="$WORK/pairings-d5"; duration=75
            unset EXDP_PAIRING   # the app's own rule: a fresh Mac opens pairing until a PC is paired
            export EXDP_PAIRING_SECONDS=15 EXDP_OPEN_PAIRING_FILE="$WORK/open-pairing" \
                   EXDP_OPEN_PAIRING_FILE_WIN="$(win "$WORK/open-pairing")" EXDP_NOT_MY_PC="PC X" \
                   EXDP_PC_DIR="$(win "$WORK/pc5-a")" EXDP_PC_B_DIR="$(win "$WORK/pc5-b")" \
                   EXDP_PC_X_DIR="$(win "$WORK/pc5-x")" EXDP_PC_Y_DIR="$(win "$WORK/pc5-y")" \
                   EXDP_PC_Z_DIR="$(win "$WORK/pc5-z")" EXDP_PC_W_DIR="$(win "$WORK/pc5-w")" ;;
        d6-rights|d6-restart)
            macdir="$WORK/pairings-d6"
            rm -f "$WORK/mac-command" "$WORK/mac-command.done" "$WORK/mac-report"
            export EXDP_MAC_COMMAND_FILE="$WORK/mac-command" EXDP_MAC_COMMAND_FILE_WIN="$(win "$WORK/mac-command")" \
                   EXDP_MAC_REPORT_FILE="$WORK/mac-report" EXDP_MAC_REPORT_FILE_WIN="$(win "$WORK/mac-report")" \
                   EXDP_PC_DIR="$(win "$WORK/pc6-a")" EXDP_PC_B_DIR="$(win "$WORK/pc6-b")" EXDP_PC_C_DIR="$(win "$WORK/pc6-c")"
            if [ "$name" = d6-rights ]; then
                rm -rf "$WORK/pairings-d6" "$WORK/pc6-a" "$WORK/pc6-b" "$WORK/pc6-c"; rm -f "$WORK/open-pairing"
                mkdir -p "$WORK/pc6-a" "$WORK/pc6-b" "$WORK/pc6-c"
                duration=90
                unset EXDP_PAIRING   # a fresh Mac: open until the first PC pairs
                export EXDP_ASK_GRACE=0 EXDP_PAIRING_SECONDS=30 EXDP_OPEN_PAIRING_FILE="$WORK/open-pairing" \
                       EXDP_OPEN_PAIRING_FILE_WIN="$(win "$WORK/open-pairing")"
            else
                duration=30
                export EXDP_PAIRING=closed
            fi ;;
        d7-address)
            rm -rf "$WORK/pairings-d7" "$WORK/pc7-a"; mkdir -p "$WORK/pc7-a"
            macdir="$WORK/pairings-d7"; duration=40
            export EXDP_PC_DIR="$(win "$WORK/pc7-a")" ;;
        d8-ports)
            # Another program holds the Mac's usual port (every address): the Mac moves on
            rm -rf "$WORK/pairings-d8p" "$WORK/pc8p-a" "$WORK/pc8p-b"; mkdir -p "$WORK/pc8p-a" "$WORK/pc8p-b"
            rm -f "$WORK/port-file"
            macdir="$WORK/pairings-d8p"; duration=25
            unset EXDP_PAIRING   # a fresh Mac: open until the first PC pairs
            # SO_REUSEADDR as servers do: the run before leaves connections on 19876 in TIME_WAIT
            python3 -I -c "import socket, time; s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(('0.0.0.0', 19876)); s.listen(1); time.sleep(600)" &
            SQUATTER=$!
            for _ in $(seq 1 50); do
                lsof -nP -a -p "$SQUATTER" -iTCP:19876 -sTCP:LISTEN >/dev/null 2>&1 && break
                sleep 0.1
            done
            export EXDP_PORT_FILE="$WORK/port-file" EXDP_PC_DIR="$(win "$WORK/pc8p-a")" EXDP_PC_B_DIR="$(win "$WORK/pc8p-b")" ;;
        d8-two-by-two)
            rm -rf "$WORK/pairings-d8-1" "$WORK/pairings-d8-2" "$WORK"/pc8-?
            for pc in a b c d e f; do mkdir -p "$WORK/pc8-$pc"; done
            rm -f "$WORK/open-pairing" "$WORK/open-pairing-2" "$WORK/mac-command" "$WORK/mac-command.done" \
                  "$WORK/mac2-command" "$WORK/mac2-command.done" "$WORK/mac-report" "$WORK/mac2-report" "$WORK/code-2.txt"
            macdir="$WORK/pairings-d8-1"; MAC2DIR="$WORK/pairings-d8-2"; duration=150
            unset EXDP_PAIRING   # fresh Macs: open until the first PC pairs; then "Pair a new PC…" (the files)
            export EXDP_MAC_NAME="Loopback Mac 1" EXDP_MAC_NAME_1="Loopback Mac 1" EXDP_KEEP_SECONDS=6 \
                   EXDP_PAIRING_SECONDS=30 EXDP_OPEN_PAIRING_FILE="$WORK/open-pairing" \
                   EXDP_OPEN_PAIRING_FILE_WIN="$(win "$WORK/open-pairing")" \
                   EXDP_OPEN_PAIRING_FILE_2_WIN="$(win "$WORK/open-pairing-2")" \
                   EXDP_MAC_COMMAND_FILE="$WORK/mac-command" EXDP_MAC_COMMAND_FILE_WIN="$(win "$WORK/mac-command")" \
                   EXDP_MAC_REPORT_FILE="$WORK/mac-report" EXDP_MAC_REPORT_FILE_WIN="$(win "$WORK/mac-report")" \
                   EXDP_MAC2_COMMAND_FILE_WIN="$(win "$WORK/mac2-command")" EXDP_MAC2_REPORT_FILE_WIN="$(win "$WORK/mac2-report")" \
                   EXDP_MAC2_PORT=19886 EXDP_CODE_FILE_2_WIN="$(win "$WORK/code-2.txt")" \
                   EXDP_PC_DIR="$(win "$WORK/pc8-a")" EXDP_PC_B_DIR="$(win "$WORK/pc8-b")" EXDP_PC_C_DIR="$(win "$WORK/pc8-c")" \
                   EXDP_PC_D_DIR="$(win "$WORK/pc8-d")" EXDP_PC_E_DIR="$(win "$WORK/pc8-e")" EXDP_PC_F_DIR="$(win "$WORK/pc8-f")" ;;
        d9-attacks)
            rm -rf "$WORK/pairings-d9" "$WORK/pc9-a" "$WORK/pc9-c" "$WORK/pc9-s" "$WORK/pc9-f" "$WORK/pc9-e"
            for pc in a c s f e; do mkdir -p "$WORK/pc9-$pc"; done
            rm -f "$WORK/open-pairing" "$WORK/mac-command" "$WORK/mac-command.done" "$WORK/mac-report" \
                  "$WORK/secrets.txt" "$WORK/pc9-security.log"
            macdir="$WORK/pairings-d9"; duration=150
            unset EXDP_PAIRING   # a fresh Mac: open until the first PC pairs
            export EXDP_FAILURE_PAUSE=2 EXDP_PAIRING_SECONDS=20 \
                   EXDP_OPEN_PAIRING_FILE="$WORK/open-pairing" EXDP_OPEN_PAIRING_FILE_WIN="$(win "$WORK/open-pairing")" \
                   EXDP_MAC_COMMAND_FILE="$WORK/mac-command" EXDP_MAC_COMMAND_FILE_WIN="$(win "$WORK/mac-command")" \
                   EXDP_MAC_REPORT_FILE="$WORK/mac-report" EXDP_MAC_REPORT_FILE_WIN="$(win "$WORK/mac-report")" \
                   EXDP_PC_DIR="$(win "$WORK/pc9-a")" EXDP_PC_B_DIR="$(win "$WORK/pc9-c")" EXDP_PC_C_DIR="$(win "$WORK/pc9-s")" \
                   EXDP_PC_D_DIR="$(win "$WORK/pc9-f")" EXDP_PC_E_DIR="$(win "$WORK/pc9-e")" \
                   EXDP_PC_SECURITY_LOG_WIN="$(win "$WORK/pc9-security.log")" \
                   EXDP_SECRETS_FILE_WIN="$(win "$WORK/secrets.txt")" ;;
        p1-password)
            rm -rf "$WORK/pairings-p1" "$WORK"/pcp-?
            for pc in a b c d; do mkdir -p "$WORK/pcp-$pc"; done
            rm -f "$WORK/open-pairing" "$WORK/mac-command" "$WORK/mac-command.done" "$WORK/mac-report"
            macdir="$WORK/pairings-p1"; duration=90
            export EXDP_PAIRING=closed EXDP_MAX_SCREENS=4 EXDP_FAILURE_PAUSE=2 EXDP_PAIRING_SECONDS=8 \
                   EXDP_OPEN_PAIRING_FILE="$WORK/open-pairing" EXDP_OPEN_PAIRING_FILE_WIN="$(win "$WORK/open-pairing")" \
                   EXDP_MAC_COMMAND_FILE="$WORK/mac-command" EXDP_MAC_COMMAND_FILE_WIN="$(win "$WORK/mac-command")" \
                   EXDP_MAC_REPORT_FILE="$WORK/mac-report" EXDP_MAC_REPORT_FILE_WIN="$(win "$WORK/mac-report")" \
                   EXDP_PC_DIR="$(win "$WORK/pcp-a")" EXDP_PC_B_DIR="$(win "$WORK/pcp-b")" \
                   EXDP_PC_C_DIR="$(win "$WORK/pcp-c")" EXDP_PC_D_DIR="$(win "$WORK/pcp-d")" ;;
        s2-screens|s2-full|s3-control|s4-watch|s5-hub|s5-awake|s5-display-sleep|s6-two-monitors|s7-soak|f1-follow)
            rm -rf "$WORK/pairings-$name" "$WORK"/pc-s2-?
            for pc in a b c d; do mkdir -p "$WORK/pc-s2-$pc"; done
            rm -f "$WORK/open-pairing" "$WORK/mac-command" "$WORK/mac-command.done" "$WORK/mac-report"
            macdir="$WORK/pairings-$name"; duration=70
            [ "$name" = s3-control ] && duration=100 && export EXDP_CONTROL_FREE_AFTER=3
            [ "$name" = s4-watch ] && duration=130
            [ "$name" = s5-hub ] && duration=90
            [ "$name" = s6-two-monitors ] && duration=100
            [ "$name" = s5-awake ] && duration=$(( ${EXDP_AWAKE_MINUTES:-2} * 60 + 60 ))
            [ "$name" = s5-display-sleep ] && duration=60
            [ "$name" = f1-follow ] && duration=80
            [ "$name" = s7-soak ] && duration=$(( ${EXDP_SOAK_MINUTES:-3} * 60 + 150 ))
            unset EXDP_PAIRING   # a fresh Mac: open until the first PC pairs; then "Pair a new PC…"
            export EXDP_MAX_SCREENS=$([ "$name" = s2-full ] && echo 2 || echo 4) EXDP_KEEP_SECONDS=20 \
                   EXDP_PAIRING_SECONDS=30 EXDP_OPEN_PAIRING_FILE="$WORK/open-pairing" \
                   EXDP_OPEN_PAIRING_FILE_WIN="$(win "$WORK/open-pairing")" \
                   EXDP_MAC_COMMAND_FILE="$WORK/mac-command" EXDP_MAC_COMMAND_FILE_WIN="$(win "$WORK/mac-command")" \
                   EXDP_MAC_REPORT_FILE="$WORK/mac-report" EXDP_MAC_REPORT_FILE_WIN="$(win "$WORK/mac-report")" \
                   EXDP_PC_DIR="$(win "$WORK/pc-s2-a")" EXDP_PC_B_DIR="$(win "$WORK/pc-s2-b")" \
                   EXDP_PC_C_DIR="$(win "$WORK/pc-s2-c")" EXDP_PC_D_DIR="$(win "$WORK/pc-s2-d")" ;;
        d5-old-closed)
            rm -rf "$WORK/pairings-d5old" "$WORK/old-pc-run5"; mkdir -p "$WORK/old-pc-run5"
            cp "$WORK/old-pc-run/client.exe" "$WORK/old-pc-run5/"
            macdir="$WORK/pairings-d5old"; mode=pair; duration=25
            export EXDP_PAIRING=closed EXDP_PAIRING_OPEN_AFTER=5 ;;
    esac
    # The receivers' UDP ports (19877 and up) must be free: a socket of the run
    # before that is still closing would take this run's video under Wine
    for _ in $(seq 1 50); do
        lsof -nP -iUDP:19877-19891 >/dev/null 2>&1 || break
        sleep 0.2
    done
    if lsof -nP -iUDP:19877-19891 >/dev/null 2>&1; then
        echo "  note: a UDP test port is still in use:"; lsof -nP -iUDP:19877-19891 | sed 's/^/    /'
    fi
    maclog="$WORK/home/Library/Logs/ExternalDisplay/$([ $port -eq 19886 ] && echo sender-2.log || echo sender.log)"
    [ "$mode" = rejected ] && export EXDP_REJECT=1 || unset EXDP_REJECT
    if [ "$REAL" = 1 ]; then
        # As an app, so that its permissions count; its settings and pairings in the run's home
        rm -rf "$WORK/home/Library/Application Support/ExternalDisplay" "$WORK/home/Library/Preferences/com.externaldisplay.loopback-mac.plist"
        envargs=(--env "CFFIXED_USER_HOME=$WORK/home" --env "HOME=$WORK/home" --env "EXDP_CONTENT=moving")
        while IFS= read -r line; do envargs+=(--env "$line"); done < <(env | grep '^EXDP_')
        open -W -n --stdout "$WORK/harness-$run-$name.log" --stderr "$WORK/harness-$run-$name.log" "${envargs[@]}" \
            "$APP" --args $((duration + 25)) "$WORK/code.txt" "$macdir" &
        HARNESS=$!
    else
    # Started directly (not in a subshell) so that kill reaches the harness itself
    CFFIXED_USER_HOME="$WORK/home" HOME="$WORK/home" \
        EXDP_CONTENT=$([ "$mode" = pauses ] && echo still || echo moving) \
        "$WORK/harness" $((duration + 25)) "$WORK/code.txt" "$macdir" > "$WORK/harness-$run-$name.log" 2>&1 &
    HARNESS=$!
    fi
    for _ in $(seq 1 50); do   # wait until it listens
        if [ -n "${EXDP_PORT_FILE:-}" ]; then [ -s "$EXDP_PORT_FILE" ] && break   # D8: on the port it got
        else lsof -nP -iTCP:$port -sTCP:LISTEN >/dev/null 2>&1 && break; fi
        sleep 0.2
    done
    if [ -n "${EXDP_PORT_FILE:-}" ] && [ -s "$EXDP_PORT_FILE" ]; then target="127.0.0.1:$(cat "$EXDP_PORT_FILE")"; fi
    if [ -n "$MAC2DIR" ]; then
        # D8: a second Mac beside the first (its own ID, name, port 19886, files)
        CFFIXED_USER_HOME="$WORK/home" HOME="$WORK/home" EXDP_INSTANCE=2 EXDP_MAC_NAME="Loopback Mac 2" \
            EXDP_KEEP_SECONDS= EXDP_OPEN_PAIRING_FILE="$WORK/open-pairing-2" EXDP_MAC_COMMAND_FILE="$WORK/mac2-command" \
            EXDP_MAC_REPORT_FILE="$WORK/mac2-report" EXDP_CONTENT=moving \
            "$WORK/harness" $((duration + 25)) "$WORK/code-2.txt" "$MAC2DIR" > "$WORK/harness-$run-$name-2.log" 2>&1 &
        HARNESS2=$!
        for _ in $(seq 1 50); do
            lsof -nP -iTCP:19886 -sTCP:LISTEN >/dev/null 2>&1 && break
            sleep 0.2
        done
    fi
    if [ "$name" = d4-old-busy ]; then
        # PC A shows the display; meanwhile the old receiver (paired in
        # d4-old-pair) connects: turned away as busy, it must retry quietly
        (cd "$WORK" && wine client.exe "$target" 14 "$CODEFILE_WIN" d4-steady > "$WORK/client-$run-$name.log" 2>/dev/null) &
        STEADY=$!
        sleep 6
        (cd "$WORK/old-pc-run" && wine client.exe "$target" 7 "$CODEFILE_WIN" paired > "$WORK/client-$run-$name-old.log" 2>&1) || true
        wait "$STEADY" || result=1
        grep -E "^\[Client\]|FAIL" "$WORK/client-$run-$name.log" || echo "  FAIL: no result from the client (see client-$run-$name.log and its .err)"
        grep -q "PASSED" "$WORK/client-$run-$name.log" || result=1
        busy=$(grep -c "refused the handshake (reason 5)" "$WORK/client-$run-$name-old.log" || true)
        if [ "$busy" -ge 2 ] && ! grep -q "START_STREAM" "$WORK/client-$run-$name-old.log"; then
            echo "[Old PC] turned away as busy $busy times, retried each time, never shown"
        else
            echo "  FAIL: the old receiver was not turned away quietly (busy $busy times; see client-$run-$name-old.log)"
            result=1
        fi
    elif [ "$name" = d4-old-pair ]; then
        (cd "$WORK/old-pc-run" && wine client.exe "$target" "$duration" "$CODEFILE_WIN" "$mode" > "$WORK/client-$run-$name.log" 2>/dev/null) || result=1
        grep -E "^\[Client\]|FAIL" "$WORK/client-$run-$name.log" || echo "  FAIL: no result from the client (see client-$run-$name.log and its .err)"
        grep -q "PASSED" "$WORK/client-$run-$name.log" || result=1
    elif [ "$name" = d5-old-closed ]; then
        # Turned away while pairing is closed, it retries quietly; once the Mac
        # opens pairing (5 s in) it pairs like any 0.1.0 receiver
        (cd "$WORK/old-pc-run5" && wine client.exe "$target" "$duration" "$CODEFILE_WIN" "$mode" > "$WORK/client-$run-$name.log" 2>&1) || result=1
        grep -E "^\[Client\]|FAIL" "$WORK/client-$run-$name.log" || echo "  FAIL: no result from the client (see client-$run-$name.log and its .err)"
        grep -q "PASSED" "$WORK/client-$run-$name.log" || result=1
        closed=$(grep -c "refused the handshake (reason 6)" "$WORK/client-$run-$name.log" || true)
        if [ "$closed" -ge 1 ]; then
            echo "[Old PC] told 'pairing closed' $closed time(s), retried quietly, paired once pairing was open"
        else
            echo "  FAIL: the old receiver was never told 'pairing closed'"
            result=1
        fi
    else
        (cd "$WORK" && wine client.exe "$target" "$duration" "$CODEFILE_WIN" "$mode" > "$WORK/client-$run-$name.log" 2> "$WORK/client-$run-$name.err") || result=1
        grep -E "^\[Client\]|FAIL" "$WORK/client-$run-$name.log" || echo "  FAIL: no result from the client (see client-$run-$name.log and its .err)"
        grep -q "PASSED" "$WORK/client-$run-$name.log" || result=1
    fi
    if [ -n "$PROXY" ]; then
        grep "^\[Proxy\]" "$WORK/proxy-$run-$mode.log" | sort | uniq -c | sed 's/^ */  /' || true
        kill "$PROXY" 2>/dev/null || true
        wait "$PROXY" 2>/dev/null || true
    fi
    if [ "$name" = d8-ports ]; then
        if grep -q "port: Port 19876 is used by" "$WORK/harness-$run-$name.log"; then
            grep "port: Port 19876" "$WORK/harness-$run-$name.log" | head -1 | sed 's/^.*port: /[Mac] /'
        else
            echo "  FAIL: the Mac did not say which program holds port 19876"
            result=1
        fi
    fi
    if [ "$REAL" = 1 ]; then pkill -f "Loopback Mac.app/Contents/MacOS/harness" 2>/dev/null || true; fi
    kill "$HARNESS" 2>/dev/null || true
    wait "$HARNESS" 2>/dev/null || true
    HARNESS=""   # gone: the exit trap must not kill whatever gets its number later
    if [ -n "$HARNESS2" ]; then
        kill "$HARNESS2" 2>/dev/null || true
        wait "$HARNESS2" 2>/dev/null || true
        HARNESS2=""
        while lsof -nP -iTCP:19886 -sTCP:LISTEN >/dev/null 2>&1; do sleep 0.2; done
        cp "$WORK/home/Library/Logs/ExternalDisplay/sender-2.log" "$WORK/sender-$run-$name-2.log" 2>/dev/null || true
        : > "$WORK/home/Library/Logs/ExternalDisplay/sender-2.log" 2>/dev/null || true
    fi
    if [ -n "$SQUATTER" ]; then
        kill "$SQUATTER" 2>/dev/null || true
        wait "$SQUATTER" 2>/dev/null || true
        SQUATTER=""
    fi
    while lsof -nP -iTCP:$port -sTCP:LISTEN >/dev/null 2>&1; do sleep 0.2; done
    seclog="$WORK/home/Library/Logs/ExternalDisplay/$([ $port -eq 19886 ] && echo security-2.log || echo security.log)"
    if [ "$name" = d9-attacks ]; then
        # D9: what must never be in a log (the client wrote it down): the
        # clipboard text, the codes typed, the pairing keys (hex and base64)
        if [ -s "$WORK/secrets.txt" ]; then
            leaks=0; checked=0
            while IFS= read -r secret; do
                [ -n "$secret" ] || continue
                checked=$((checked + 1))
                for f in "$maclog" "$seclog" "$WORK/pc9-security.log" "$WORK/client-$run-$name.log" \
                         "$WORK/client-$run-$name.err" "$WORK/harness-$run-$name.log"; do
                    if [ -f "$f" ] && grep -qF -- "$secret" "$f"; then
                        echo "  FAIL: a secret (line $checked of secrets.txt) is in $(basename "$f")"
                        leaks=1
                    fi
                done
            done < "$WORK/secrets.txt"
            if [ $leaks -eq 0 ]; then
                echo "[Logs] none of $checked secrets (clipboard text, codes, keys) in the Mac's log, either security record, or the client's output"
            else
                result=1
            fi
        else
            echo "  FAIL: the client wrote no secrets to look for"
            result=1
        fi
    fi
    if [ "$name" = p1-password ]; then
        if grep -qF -- "sesame street" "$maclog" "$seclog" "$WORK/client-$run-$name.log" "$WORK/client-$run-$name.err" \
                "$WORK/pairings-p1"/*.json 2>/dev/null; then
            echo "  FAIL: the password is in a log or a file"
            result=1
        fi
        for line in "Paired with the password: ‘PC A’" "gave a wrong password" "none is taken for"; do
            grep -qF -- "$line" "$seclog" || { echo "  FAIL: not in the Mac's security record: $line"; result=1; }
        done
    fi
    cp "$seclog" "$WORK/security-$run-$name.log" 2>/dev/null || true
    : > "$seclog" 2>/dev/null || true
    grep -E "Pairing request|approving|rejecting|session encrypted|failed authentication|rejected" \
        "$maclog" 2>/dev/null | tail -n +1 | sed 's/^.*\] /  mac: /' | tail -4 || true
    cp "$maclog" "$WORK/sender-$run-$name.log" 2>/dev/null || true
    : > "$maclog" 2>/dev/null || true
done
wineserver -k 2>/dev/null || true
echo; [ $result -eq 0 ] && echo "LOOPBACK PASSED" || echo "LOOPBACK FAILED (logs in $WORK)"
exit $result
