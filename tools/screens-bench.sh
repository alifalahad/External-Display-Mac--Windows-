#!/bin/bash
# =============================================================================
# screens-bench.sh — How many screens this Mac carries (SCREENS.md S1)
# =============================================================================
# Builds tools/screens-bench with the app's own encoder code into
# tools/screens-bench/.build/Screens Bench.app (only when a source changed, or
# with --build), then runs it. Quit the External Display app first: it would
# share the encoder with the bench. Measure on mains power.
#
#   tools/screens-bench.sh displays             virtual displays (the screens flicker)
#   tools/screens-bench.sh encode [seconds]     1–4 encoders at once (about 2 minutes)
#   tools/screens-bench.sh soak N WxH FPS MIN   N encoders for MIN minutes
#   tools/screens-bench.sh capture N WxH SEC    N screens captured and encoded
#   tools/screens-bench.sh control              S3: pointer, focus and typing follow control
#   tools/screens-bench.sh peek                 S5: are Screen Recording and Accessibility allowed?
#   tools/screens-bench.sh windows              S5: the front window to a PC's screen
#   tools/screens-bench.sh sleep                S5: a PC's screen while this Mac's display sleeps
#   tools/screens-bench.sh dock                 does the Dock come to a PC's screen (the pointer moves)
#   tools/screens-bench.sh fullscreen           the Dock over a full-screen app, resolutions, mirroring
#   tools/screens-bench.sh dockhold             which motion at a PC's screen's bottom brings the Dock (~30 s)
#   tools/screens-bench.sh dockfull             the Dock while this Mac shows a full-screen app, a shaken
#                                               pointer's size (~1 min; a full-screen window for a moment)
#   tools/screens-bench.sh dockpause            the capture of a PC's screen paused for the Dock (~30 s)
#   tools/screens-bench.sh dockhid              the Dock brought by moves posted as a mouse's (~30 s)
#   tools/screens-bench.sh sharpness codec      R12: how sharp text reaches a PC, through the encoder
#                                               (offline: nothing on screen, no permission; ~3 minutes)
#   tools/screens-bench.sh sharpness speed      R12: the encoder's time at the PC's pixels (offline)
#   tools/screens-bench.sh sharpness screen     R12: a Retina PC's screen drawn and captured by macOS
#                                               (Screen Recording; temporary displays, about a minute)
#   tools/screens-bench.sh sharpness latency    R12: a change on a PC's screen until its frame is captured
#                                               (Screen Recording; a temporary display, about a minute)
#                                               (about 2 minutes; screens come and go, the pointer moves)
#   tools/screens-bench.sh clarity codec        1.1.3: a Retina screen made as small as the PC's pixels on the
#                                               GPU (FrameScaler) and its colour on the PC (offline, ~2 min)
#   tools/screens-bench.sh clarity screen       1.1.3: the same live, against ScreenCaptureKit's own scaling
#                                               (Screen Recording; a temporary display, about a minute)
#
# capture runs as an app of its own, so macOS asks for Screen Recording for
# "Screens Bench" (System Settings → Privacy & Security → Screen & System Audio
# Recording). Allow it, then run the same command again. control needs
# Accessibility for "Screens Bench" (Privacy & Security → Accessibility) the
# same way. The app is signed with this Mac's Apple Development certificate
# when there is one, so an allowed bench stays allowed after a rebuild
# (SCREENS_BENCH_ADHOC=1: an ad hoc signature, which macOS asks about again
# after every rebuild).
# Results: tools/screens-bench/.build/results/<mode>-<time>.txt (capture also
# writes a .csv with one row a second).
# =============================================================================
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/tools/screens-bench"
MAC="$ROOT/mac-sender/ExternalDisplay"
BUILD="$SRC/.build"
APP="$BUILD/Screens Bench.app"
BIN="$APP/Contents/MacOS/screens-bench"
RESULTS="$BUILD/results"

# The app's files the bench compiles (BenchLog.swift stands in for App/Log.swift)
APP_FILES=(Encoder/VideoEncoder.swift Encoder/EncoderConfig.swift Encoder/FrameRate.swift
           Encoder/QualityPreset.swift Performance/HostClock.swift Performance/RollingWindow.swift
           Performance/ProcessMetrics.swift Display/VirtualDisplayManager.swift Display/ScreenPlan.swift
           Display/WindowRescuer.swift Input/ControlHandover.swift Input/InputInjector.swift Input/EdgeHold.swift Input/PointerMonitor.swift
           Network/Protocol.swift Display/WindowMover.swift App/KeepAwake.swift Capture/FrameScaler.swift)

FORCE=0
ARGS=()
for arg in "$@"; do
    if [ "$arg" = "--build" ]; then FORCE=1; else ARGS+=("$arg"); fi
done
if [ ${#ARGS[@]} -eq 0 ]; then
    sed -n '10,18p' "$0" | sed 's/^# *//'
    exit 1
fi
MODE="${ARGS[0]}"

needs_build=$FORCE
if [ ! -x "$BIN" ]; then needs_build=1; fi
if [ $needs_build -eq 0 ]; then
    for f in "$SRC"/*.swift; do [ "$f" -nt "$BIN" ] && needs_build=1; done
    for f in "${APP_FILES[@]}"; do [ "$MAC/$f" -nt "$BIN" ] && needs_build=1; done
fi
if [ $needs_build -eq 1 ]; then
    echo "Building Screens Bench…"
    mkdir -p "$APP/Contents/MacOS"
    cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>com.externaldisplay.screens-bench</string>
    <key>CFBundleName</key><string>Screens Bench</string>
    <key>CFBundleExecutable</key><string>screens-bench</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
    rm -f "$BIN"
    SOURCES=("$SRC"/*.swift)
    for f in "${APP_FILES[@]}"; do SOURCES+=("$MAC/$f"); done
    if ! xcrun swiftc -sdk "$(xcrun --sdk macosx --show-sdk-path)" -swift-version 5 -O \
            -o "$BIN" "${SOURCES[@]}" > "$BUILD/build.log" 2>&1; then
        cat "$BUILD/build.log"
        echo "Build failed (log: $BUILD/build.log)"
        exit 1
    fi
    IDENTITY=""
    if [ "${SCREENS_BENCH_ADHOC:-0}" != 1 ]; then
        IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null | grep -o '"Apple Development[^"]*"' | head -1 | tr -d '"')
    fi
    if [ -n "$IDENTITY" ] && codesign --force --sign "$IDENTITY" "$APP" > "$BUILD/sign.log" 2>&1; then
        echo "Signed with this Mac's Apple Development certificate"
    else
        codesign --force --sign - "$APP" > /dev/null 2>&1
        echo "Signed ad hoc: macOS asks for its permissions again after every rebuild"
    fi
fi

mkdir -p "$RESULTS"
OUT="$RESULTS/$MODE-$(date +%Y%m%d-%H%M%S).txt"
case "$MODE" in
    capture)
        CSV="${OUT%.txt}.csv"
        echo "Starting Screens Bench as an app (results: $OUT)…"
        open -W -n "$APP" --args "${ARGS[@]}" --out="$OUT" --csv="$CSV"
        cat "$OUT"
        echo
        echo "Results: $OUT"
        echo "Every second: $CSV"
        ;;
    fullscreen)
        SHOTS="${OUT%.txt}-shots"
        mkdir -p "$SHOTS"
        echo "Starting Screens Bench as an app (results: $OUT); do not use the Mac for about 2 minutes…"
        open -W -n "$APP" --args fullscreen "shots=$SHOTS" --out="$OUT"
        cat "$OUT"
        echo
        echo "Results: $OUT"
        echo "Pictures: $SHOTS"
        grep -q '^DONE' "$OUT"
        ;;
    control|windows|dock|dockhold|dockfull|dockpause|dockhid)
        echo "Starting Screens Bench as an app (results: $OUT); do not use the Mac for about 15 s…"
        open -W -n "$APP" --args "$MODE" --out="$OUT"
        cat "$OUT"
        echo
        echo "Results: $OUT"
        grep -q '^PASSED' "$OUT"
        ;;
    peek)
        # As an app: its own permissions, not the terminal's; asks for nothing
        open -W -n --stdout "$OUT" "$APP" --args peek
        cat "$OUT"
        ;;
    sleep)
        echo "Starting Screens Bench as an app (results: $OUT); this Mac's screen goes dark for 15 s…"
        open -W -n "$APP" --args "${ARGS[@]}" --out="$OUT"
        cat "$OUT"
        echo
        echo "Results: $OUT"
        ;;
    sharpness|clarity)
        SHOTS="${OUT%.txt}-shots"
        if [ "${ARGS[1]:-}" = screen ] || [ "${ARGS[1]:-}" = latency ]; then
            # As an app: its own Screen Recording permission, not the terminal's
            echo "Starting Screens Bench as an app (results: $OUT); temporary displays come and go for about a minute…"
            open -W -n "$APP" --args "${ARGS[@]}" "shots=$SHOTS" --out="$OUT"
            cat "$OUT"
        else
            "$BIN" "${ARGS[@]}" "shots=$SHOTS" --out="$OUT"
        fi
        echo
        echo "Results: $OUT"
        echo "Pictures: $SHOTS"
        ;;
    displays)
        "$BIN" "${ARGS[@]}" --out="$OUT"
        echo
        echo "Results: $OUT"
        ;;
    encode|soak)
        # caffeinate: the Mac must not fall asleep during a long run
        caffeinate -i "$BIN" "${ARGS[@]}" --out="$OUT"
        echo
        echo "Results: $OUT"
        ;;
    *)
        "$BIN" "${ARGS[@]}"
        ;;
esac
