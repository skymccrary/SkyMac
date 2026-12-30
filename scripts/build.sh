#!/bin/bash
# Builds SkyMac.app in release mode and installs it to /Applications/SkyMac.app.
# Usage: scripts/build.sh [--no-install] [--launch]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

INSTALL=1
LAUNCH=0
for arg in "$@"; do
  case "$arg" in
    --no-install) INSTALL=0 ;;
    --launch) LAUNCH=1 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

if ! xcrun --find swiftc >/dev/null 2>&1; then
  echo "Swift compiler not found. Install the Xcode Command Line Tools: xcode-select --install" >&2
  exit 1
fi

echo "==> Building (release)"
swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"

APP="$ROOT/build/SkyMac.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/SkyMac" "$APP/Contents/MacOS/SkyMac"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
if [ -f "$ROOT/Resources/AppIcon.icns" ]; then
  cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
  /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist" >/dev/null 2>&1 || true
fi
printf 'APPL????' > "$APP/Contents/PkgInfo"

# Pick a stable signing identity if one is available, otherwise sign ad-hoc.
IDENTITY=""
IDS="$(security find-identity -v -p codesigning 2>/dev/null || true)"
if echo "$IDS" | grep -q '"Apple Development:'; then
  IDENTITY="$(echo "$IDS" | sed -n 's/.*"\(Apple Development:[^"]*\)".*/\1/p' | head -n 1)"
elif echo "$IDS" | grep -q '"SkyMac Local Signing"'; then
  IDENTITY="SkyMac Local Signing"
fi

if [ -n "$IDENTITY" ]; then
  echo "==> Signing with: $IDENTITY"
  codesign --force --sign "$IDENTITY" --identifier io.github.skymac.SkyMac "$APP"
else
  echo "==> No stable signing identity found; signing ad-hoc"
  codesign --force --sign - --identifier io.github.skymac.SkyMac "$APP"
fi
codesign --verify --strict "$APP"

if [ "$INSTALL" = 1 ]; then
  echo "==> Installing to /Applications/SkyMac.app"
  if pgrep -x SkyMac >/dev/null 2>&1; then
    osascript -e 'quit app "SkyMac"' >/dev/null 2>&1 || pkill -x SkyMac || true
    sleep 1
  fi
  rm -rf /Applications/SkyMac.app
  ditto "$APP" /Applications/SkyMac.app
fi

if [ "$LAUNCH" = 1 ]; then
  echo "==> Launching"
  open /Applications/SkyMac.app
fi

echo "==> Done: $APP"
