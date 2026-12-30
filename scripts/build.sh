#!/bin/bash
# Builds SkyMac.app in release mode and installs it to /Applications/SkyMac.app.
#
# Usage:
#   scripts/build.sh                 build, sign, and install to /Applications/SkyMac.app
#   scripts/build.sh --launch        same, then launch
#   scripts/build.sh --no-install    build and sign only (build/SkyMac.app)
#   scripts/build.sh --dist          also write dist/SkyMac-<version>.zip (implies --no-install)
#   scripts/build.sh --dist --dmg    also write dist/SkyMac-<version>.dmg
#
# Icon slots (optional; the app works without them):
#   Resources/AppIcon/AppIcon.icns       app icon. Resources/AppIcon.icns is also accepted.
#   Resources/AppIcon/AppIcon.iconset/   alternative: a folder of PNGs, converted with iconutil.
#   Resources/MenuBarIconTemplate.png   menu bar icon, 18x18 pt (supply @2x as
#   Resources/MenuBarIconTemplate.pdf   MenuBarIconTemplate@2x.png), or a PDF. Drawn as a template image.
#                                       Without one, a system symbol is used.
#
# Distributing to another Mac: this build is not notarized. On the other Mac,
# right-click SkyMac.app and choose Open, or run:
#   xattr -dr com.apple.quarantine /Applications/SkyMac.app
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

INSTALL=1
LAUNCH=0
DIST=0
DMG=0
for arg in "$@"; do
  case "$arg" in
    --no-install) INSTALL=0 ;;
    --launch) LAUNCH=1 ;;
    --dist) DIST=1; INSTALL=0 ;;
    --dmg) DMG=1 ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done
if [ "$DMG" = 1 ] && [ "$DIST" = 0 ]; then
  echo "--dmg requires --dist" >&2
  exit 2
fi

if ! xcrun --find swiftc >/dev/null 2>&1; then
  echo "Swift compiler not found. Install the Xcode Command Line Tools: xcode-select --install" >&2
  exit 1
fi

echo "==> Building (release)"
BUILD_LOG="$(mktemp)"
swift build -c release 2>&1 | tee "$BUILD_LOG"
if grep -q "warning:" "$BUILD_LOG"; then
  echo "!! Build produced warnings (see above)" >&2
fi
rm -f "$BUILD_LOG"
BIN_DIR="$(swift build -c release --show-bin-path)"

APP="$ROOT/build/SkyMac.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/SkyMac" "$APP/Contents/MacOS/SkyMac"

# Remove debug symbols, which can contain local build paths.
xcrun strip -S "$APP/Contents/MacOS/SkyMac"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"

# App icon slot.
ICON=""
if [ -f "$ROOT/Resources/AppIcon/AppIcon.icns" ]; then
  ICON="$ROOT/Resources/AppIcon/AppIcon.icns"
elif [ -d "$ROOT/Resources/AppIcon/AppIcon.iconset" ]; then
  iconutil -c icns "$ROOT/Resources/AppIcon/AppIcon.iconset" -o "$ROOT/build/AppIcon.icns"
  ICON="$ROOT/build/AppIcon.icns"
elif [ -f "$ROOT/Resources/AppIcon.icns" ]; then
  ICON="$ROOT/Resources/AppIcon.icns"
fi
if [ -n "$ICON" ]; then
  cp "$ICON" "$APP/Contents/Resources/AppIcon.icns"
  /usr/libexec/PlistBuddy -c "Set :CFBundleIconFile AppIcon" "$APP/Contents/Info.plist" >/dev/null 2>&1 || /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist"
fi

# Menu bar icon slot.
for f in MenuBarIconTemplate.pdf MenuBarIconTemplate.png MenuBarIconTemplate@2x.png; do
  if [ -f "$ROOT/Resources/$f" ]; then
    cp "$ROOT/Resources/$f" "$APP/Contents/Resources/$f"
  fi
done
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

if [ "$DIST" = 1 ]; then
  VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
  mkdir -p "$ROOT/dist"
  ZIP="$ROOT/dist/SkyMac-$VERSION.zip"
  rm -f "$ZIP"
  ditto -c -k --norsrc --noextattr --keepParent "$APP" "$ZIP"
  echo "==> Release zip: $ZIP"
  if [ "$DMG" = 1 ]; then
    DMG_PATH="$ROOT/dist/SkyMac-$VERSION.dmg"
    STAGE="$(mktemp -d)"
    ditto --norsrc --noextattr "$APP" "$STAGE/SkyMac.app"
    ln -s /Applications "$STAGE/Applications"
    rm -f "$DMG_PATH"
    diskutil image create from --volumeName "SkyMac" --format UDZO "$STAGE" "$DMG_PATH" >/dev/null
    rm -rf "$STAGE"
    echo "==> Release DMG: $DMG_PATH"
  fi
  echo "    Not notarized: on another Mac, right-click SkyMac.app > Open, or run:"
  echo "    xattr -dr com.apple.quarantine /Applications/SkyMac.app"
fi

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
