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
# Old versions (DEVICES.md rule 3): EXDP_MAC_REF=<commit> or EXDP_PC_REF=<commit>
# builds that side from git instead of this tree, e.g. 67fa29b (version 0.1.0):
#   EXDP_MAC_REF=67fa29b EXDP_MODES="pair paired" tests/integration/run-loopback.sh 15
# EXDP_WORK=<folder> keeps the pairings between invocations, e.g. a 0.1.0
# receiver pairs, then this one must connect without a code (the update):
#   EXDP_WORK=/tmp/up EXDP_PC_REF=67fa29b EXDP_MODES=pair tests/integration/run-loopback.sh 15
#   EXDP_WORK=/tmp/up EXDP_MODES=paired tests/integration/run-loopback.sh 15
# Nothing is advertised on the network (Bonjour stripped, localhost only).
# =============================================================================
set -euo pipefail
SECONDS_PER_RUN=${1:-20}
ARCH=${2:-x86_64}
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="${EXDP_WORK:-$(mktemp -d "${TMPDIR:-/tmp}/exdp-loopback.XXXXXX")}"
mkdir -p "$WORK"
rm -rf "$WORK/src" "$WORK/mac" "$WORK/old-pc" "$WORK/old-mac"   # build copies; pairings and logs stay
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
    export EXDP_EXPECT_MAC_ID=0   # a Mac from before D2 has no ID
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
         Performance/ProcessMetrics.swift App/Log.swift App/AppInstance.swift; do
    if [ -f "$MAC/$f" ]; then cp "$MAC/$f" "$WORK/mac/"; fi   # an old version has fewer files
done
sed -i '' -e 's/tcpPort: UInt16 = 9876/tcpPort: UInt16 = 19876/' -e 's/udpPort: UInt16 = 9877/udpPort: UInt16 = 19877/' "$WORK/mac/Protocol.swift"
sed -e 's/            listener.service = NWListener.Service(/            _ = NWListener.Service(/' \
    -e 's/            listener.service = makeService()/            listener.service = nil/' \
    -e 's/params.acceptLocalOnly = false/params.acceptLocalOnly = true/' "$MAC/Network/StreamSender.swift" > "$WORK/mac/StreamSender.swift"
cp "$HARNESS_SRC" "$WORK/mac/main.swift"   # top-level code needs main.swift
SDK="$(xcrun --sdk macosx --show-sdk-path)"
xcrun swiftc -sdk "$SDK" -swift-version 5 -O -o "$WORK/harness" "$WORK"/mac/*.swift

# ── Windows side (C++, MinGW) ──
cp -R "$WIN" "$WORK/src"
sed -i '' -e 's/TCP_PORT         = 9876/TCP_PORT         = 19876/' -e 's/UDP_PORT         = 9877/UDP_PORT         = 19877/' "$WORK/src/Network/Protocol.h"
SOURCES=()
for f in Network/StreamReceiver.cpp Network/HandshakeExtension.cpp Network/FrameAssembler.cpp Network/DelayMonitor.cpp \
         Security/PairingManager.cpp Security/PairingRecord.cpp Security/PairingStore.cpp Security/PairingPolicy.cpp \
         Security/Crypto.cpp Security/SecureChannel.cpp \
         Input/Pointer.cpp Decoder/KeyframeGate.cpp Decoder/H264Sps.cpp Performance/ClockSync.cpp \
         Performance/PipelineMetrics.cpp App/Log.cpp; do
    if [ -f "$WORK/src/$f" ]; then SOURCES+=("$WORK/src/$f"); fi
done
"$ARCH-w64-mingw32-g++" -std=c++17 -O2 -DUNICODE -D_UNICODE -DWIN32_LEAN_AND_MEAN -DNOMINMAX -D_WIN32_WINNT=0x0A00 \
    -Wno-unknown-pragmas -I"$WORK/src" "$CLIENT_SRC" "${SOURCES[@]}" \
    -o "$WORK/client.exe" -static -lws2_32 -lbcrypt -lcrypt32

export WINEPREFIX="${WINEPREFIX:-$WORK/wineprefix}" WINEDEBUG=-all
# A fresh Wine prefix takes up to ~30 s to set up on its first start. Do it now:
# otherwise the first run's client connects late and the harness ends mid-run.
wine cmd /c exit >/dev/null 2>&1 || true
CODEFILE_WIN="Z:$(echo "$WORK/code.txt" | tr / '\\')"
result=0
# EXDP_MODES="narrow narrow-tiers" runs only those; logs: <work>/{harness,client,sender}-<n>-<mode>.log
run=0
D3_RUNS="d3-pair-a d3-pair-b d3-paired-a d3-paired-b d3-pretend-new d3-pretend-key d3-paired-a2 d3-forget-b d3-mac-forgot"
FRESH_PC=("$WORK/pairings.dat" "$WORK/pairing.dat" "$WORK/device_id.dat")   # D3 file, 0.1.0/D2 file, device ID
for name in ${EXDP_MODES:-pair paired lossy lossy-nofec fps120 narrow narrow-tiers pauses impostor wrongcode rejected tampered-id stripped stripped-hello $D3_RUNS}; do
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
    maclog="$WORK/home/Library/Logs/ExternalDisplay/$([ $port -eq 19886 ] && echo sender-2.log || echo sender.log)"
    [ "$mode" = rejected ] && export EXDP_REJECT=1 || unset EXDP_REJECT
    # Started directly (not in a subshell) so that kill reaches the harness itself
    CFFIXED_USER_HOME="$WORK/home" HOME="$WORK/home" \
        EXDP_CONTENT=$([ "$mode" = pauses ] && echo still || echo moving) \
        "$WORK/harness" $((duration + 25)) "$WORK/code.txt" "$macdir" > "$WORK/harness-$run-$name.log" 2>&1 &
    HARNESS=$!
    for _ in $(seq 1 50); do   # wait until it listens
        lsof -nP -iTCP:$port -sTCP:LISTEN >/dev/null 2>&1 && break
        sleep 0.2
    done
    (cd "$WORK" && wine client.exe "$target" "$duration" "$CODEFILE_WIN" "$mode" > "$WORK/client-$run-$name.log" 2>/dev/null) || result=1
    grep -E "^\[Client\]|FAIL" "$WORK/client-$run-$name.log"
    grep -q "PASSED" "$WORK/client-$run-$name.log" || result=1
    if [ -n "$PROXY" ]; then
        grep "^\[Proxy\]" "$WORK/proxy-$run-$mode.log" | sort | uniq -c | sed 's/^ */  /' || true
        kill "$PROXY" 2>/dev/null || true
        wait "$PROXY" 2>/dev/null || true
    fi
    kill "$HARNESS" 2>/dev/null || true
    wait "$HARNESS" 2>/dev/null || true
    while lsof -nP -iTCP:$port -sTCP:LISTEN >/dev/null 2>&1; do sleep 0.2; done
    grep -E "Pairing request|approving|rejecting|session encrypted|failed authentication|rejected" \
        "$maclog" 2>/dev/null | tail -n +1 | sed 's/^.*\] /  mac: /' | tail -4 || true
    cp "$maclog" "$WORK/sender-$run-$name.log" 2>/dev/null || true
    : > "$maclog" 2>/dev/null || true
done
wineserver -k 2>/dev/null || true
echo; [ $result -eq 0 ] && echo "LOOPBACK PASSED" || echo "LOOPBACK FAILED (logs in $WORK)"
exit $result
