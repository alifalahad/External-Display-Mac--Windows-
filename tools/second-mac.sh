#!/bin/bash
# =============================================================================
# second-mac.sh — A second copy of the Mac app: "another Mac" for testing
# =============================================================================
# DEVICES.md D2. The copy has its own ID and name ("<computer name> (copy 2)"),
# its own pairings, TCP port 9886 and log (~/Library/Logs/ExternalDisplay/
# sender-2.log). The PC lists it as a second Mac and pairs with it apart from
# the first. Click Start Capture in the copy, as in the first one.
#
#   tools/second-mac.sh [n]      n = 2…9, default 2
#
# Starts dist/External Display.app, building it first when it is missing
# (packaging/mac/make-app.sh --app-only; again after code changes: delete it,
# or pass --build). EXDP_APP=/path/to/External Display.app uses another app.
# The copy's data: ~/Library/Application Support/ExternalDisplay/instance-<n>
# =============================================================================
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
N=2
BUILD=0
for arg in "$@"; do
    case "$arg" in
        --build) BUILD=1 ;;
        [2-9]) N=$arg ;;
        *) echo "Usage: tools/second-mac.sh [2-9] [--build]"; exit 1 ;;
    esac
done

APP="${EXDP_APP:-$ROOT/dist/External Display.app}"
if [ -z "${EXDP_APP:-}" ] && { [ $BUILD -eq 1 ] || [ ! -d "$APP" ]; }; then
    "$ROOT/packaging/mac/make-app.sh" --app-only
fi
if [ ! -d "$APP" ]; then
    echo "No app at $APP"
    exit 1
fi
echo "Starting copy $N of $APP: port $((9876 + 10 * (N - 1))), log sender-$N.log"
open -n -a "$APP" --args --instance="$N"
