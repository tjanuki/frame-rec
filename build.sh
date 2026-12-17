#!/bin/bash
# Build MovieCapture.app. Usage: ./build.sh [install]
#   install  → copy to ~/Applications and (re)launch it
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME=MovieCapture
APP="build/$APP_NAME.app"
IDENTITY="${CODESIGN_IDENTITY:-Apple Development}"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O -swift-version 5 \
  -target "$(uname -m)-apple-macos15.0" \
  -o "$APP/Contents/MacOS/$APP_NAME" \
  Sources/*.swift

cp Resources/Info.plist "$APP/Contents/Info.plist"

# A stable signing identity keeps the Screen Recording permission across rebuilds.
if ! codesign --force --sign "$IDENTITY" "$APP" 2>/dev/null; then
  echo "warning: '$IDENTITY' identity not found; ad-hoc signing (permission must be re-granted after each rebuild)"
  codesign --force --sign - "$APP"
fi
echo "Built $APP"

if [[ "${1:-}" == "install" ]]; then
  DEST="$HOME/Applications/$APP_NAME.app"
  pkill -x "$APP_NAME" 2>/dev/null || true
  mkdir -p "$HOME/Applications"
  rm -rf "$DEST"
  cp -R "$APP" "$DEST"
  open "$DEST"
  echo "Installed and launched $DEST"
fi
