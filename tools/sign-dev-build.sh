#!/bin/bash
# =============================================================================
# sign-dev-build.sh — Xcode builds that keep macOS's permissions
# =============================================================================
# Xcode signs a Swift package's app ad hoc: macOS knows each build only by its
# hash, so after every change Accessibility and Screen Recording, still shown
# as on in System Settings, no longer applied (remove the app, add it again).
# The ExternalDisplay scheme (mac-sender/.swiftpm/xcode/xcshareddata) runs this
# after each build: a Debug build is signed again with this Mac's Apple
# Development certificate, which stays the same from build to build, so the
# permissions stay too. Release builds (packaging/mac/make-app.sh), a Mac
# without that certificate, or anything that fails: left as Xcode made it.
#
#   tools/sign-dev-build.sh <the built ExternalDisplay>      (Xcode passes it)
# =============================================================================
set -u
BIN="${1:-}"
LOG_PREFIX="sign-dev-build:"
[ -f "$BIN" ] || { echo "$LOG_PREFIX no app at '$BIN'"; exit 0; }
# Scheme actions get no CONFIGURATION: the folder says it (Build/Products/Debug)
CONFIG="${CONFIGURATION:-$(basename "$(dirname "$BIN")")}"
[ "$CONFIG" = Debug ] || { echo "$LOG_PREFIX $CONFIG build: left as it is"; exit 0; }
IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null | grep -o '"Apple Development[^"]*"' | head -1 | tr -d '"')
if [ -z "$IDENTITY" ]; then
    echo "$LOG_PREFIX no Apple Development certificate (Xcode → Settings → Accounts makes one): left ad hoc"
    exit 0
fi
# The debugger may attach to it (Xcode's own ad hoc signature allows that too)
ENTITLEMENTS="$(mktemp -t exdp-dev-entitlements).plist"
cat > "$ENTITLEMENTS" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>com.apple.security.get-task-allow</key><true/></dict></plist>
EOF
if codesign --force --sign "$IDENTITY" --identifier com.externaldisplay.sender.dev --entitlements "$ENTITLEMENTS" "$BIN"; then
    echo "$LOG_PREFIX signed with the Apple Development certificate: macOS keeps its permissions across builds"
else
    echo "$LOG_PREFIX codesign failed: left as Xcode made it"
fi
rm -f "$ENTITLEMENTS"
exit 0
