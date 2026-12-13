#!/bin/bash
# =============================================================================
# make-icons.sh — the logo's files, from its one drawing
# =============================================================================
# mac-sender/ExternalDisplay/App/AppIcon.swift draws the logo: a laptop in front
# of a larger monitor, one wallpaper across both screens. This renders it to
#   packaging/mac/AppIcon.icns                  the Mac app's icon (make-app.sh)
#   windows-receiver/res/ExternalDisplay.ico    the Windows app's icon (in the .exe,
#                                               its window and the installer)
#   docs/images/logo.png                        the logo for the documents
# The files are committed: run this only after changing the drawing.
# =============================================================================
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/exdp-icons.XXXXXX")"
trap 'rm -rf "${WORK:?}"' EXIT

xcrun swiftc -sdk "$(xcrun --sdk macosx --show-sdk-path)" -swift-version 5 -O -o "$WORK/make-icons" \
    "$ROOT/packaging/icon/main.swift" "$ROOT/mac-sender/ExternalDisplay/App/AppIcon.swift"
echo "The logo's files:"
"$WORK/make-icons" "$WORK" "$ROOT"
iconutil -c icns "$WORK/AppIcon.iconset" -o "$ROOT/packaging/mac/AppIcon.icns"
echo "  packaging/mac/AppIcon.icns ($(( $(stat -f %z "$ROOT/packaging/mac/AppIcon.icns") / 1024 )) KB)"
