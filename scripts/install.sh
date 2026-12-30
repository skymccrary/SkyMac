#!/bin/bash
# Installs or updates SkyMac from its latest GitHub release.
#
#   bash install.sh                  Install to /Applications/SkyMac.app and launch it
#   bash install.sh --dry-run [dir]  Download and unpack only; leave the installed app alone
#
# While the repository is private, GitHub CLI must be installed and signed in.

set -euo pipefail

REPO="skymccrary/SkyMac"
DEST="/Applications/SkyMac.app"
TMP=""
STAGE=""
USE_SUDO=0

fail() {
  echo "SkyMac installer: $*" >&2
  exit 1
}

# Use sudo only if this user cannot write to /Applications.
admin() {
  if [ "$USE_SUDO" = 1 ]; then
    sudo "$@" </dev/tty
  else
    "$@"
  fi
}

cleanup() {
  if [ -n "$TMP" ]; then rm -rf "$TMP"; fi
  if [ -n "$STAGE" ] && [ -d "$STAGE" ]; then
    if [ -e "$STAGE/previous.app" ] && [ ! -e "$DEST" ]; then
      echo "The previous version of SkyMac is still at $STAGE/previous.app" >&2
    else
      admin rm -rf "$STAGE"
    fi
  fi
}

main() {
  local dry_run=0 dry_dir="" zip="" latest="" tag="" version=""
  case "$#" in
    0) ;;
    1)
      [ "$1" = "--dry-run" ] || fail "Usage: bash install.sh [--dry-run [directory]]"
      dry_run=1 ;;
    2)
      [ "$1" = "--dry-run" ] || fail "Usage: bash install.sh [--dry-run [directory]]"
      dry_run=1
      dry_dir="$2" ;;
    *) fail "Usage: bash install.sh [--dry-run [directory]]" ;;
  esac

  [ "$(uname -s)" = "Darwin" ] || fail "SkyMac only runs on macOS."
  [ "$(sysctl -n hw.optional.arm64 2>/dev/null || true)" = 1 ] || fail "The prebuilt SkyMac download requires an Apple Silicon Mac."
  version="$(sw_vers -productVersion)"
  [ "${version%%.*}" -ge 14 ] || fail "SkyMac requires macOS 14 or later."

  TMP="$(mktemp -d /tmp/skymac.XXXXXX)"
  trap cleanup EXIT
  mkdir "$TMP/download" "$TMP/unpacked"

  # GitHub CLI can download from the private repository.
  if command -v gh >/dev/null 2>&1 && gh auth status --hostname github.com </dev/null >/dev/null 2>&1; then
    echo "==> Downloading SkyMac with GitHub CLI"
    if gh release download --repo "$REPO" --pattern 'SkyMac-*.zip' --dir "$TMP/download" </dev/null; then
      set -- "$TMP"/download/SkyMac-*.zip
      if [ "$#" -ne 1 ] || [ ! -f "$1" ]; then
        fail "Expected exactly one SkyMac zip in the latest release."
      fi
      zip="$1"
    else
      echo "GitHub CLI could not download SkyMac; trying the public download."
    fi
  fi

  # Fall back to the public download, available when the repository is public.
  if [ -z "$zip" ]; then
    echo "==> Downloading SkyMac from the public GitHub release"
    if ! latest="$(curl -fsSL -o /dev/null -w '%{url_effective}' "https://github.com/$REPO/releases/latest" </dev/null)"; then
      fail "Could not reach the latest release. If the repository is private, install GitHub CLI (https://cli.github.com), run 'gh auth login' with an account that has access, and try again."
    fi
    tag="$(basename "$latest")"
    case "$tag" in
      v[0-9]*) ;;
      *) fail "Could not determine the latest SkyMac release." ;;
    esac
    zip="$TMP/SkyMac.zip"
    curl -fsSL "https://github.com/$REPO/releases/download/$tag/SkyMac-$(echo "$tag" | cut -c2-).zip" -o "$zip" </dev/null \
      || fail "Could not download SkyMac $tag."
  fi

  ditto -x -k "$zip" "$TMP/unpacked"
  local app="$TMP/unpacked/SkyMac.app"
  [ -x "$app/Contents/MacOS/SkyMac" ] || fail "The download does not contain SkyMac.app."
  [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")" = "io.github.skymac.SkyMac" ] \
    || fail "The downloaded app is not SkyMac."
  codesign --verify --strict "$app" || fail "The downloaded app has an invalid signature."
  xattr -dr com.apple.quarantine "$app"

  if [ "$dry_run" = 1 ]; then
    if [ -z "$dry_dir" ]; then
      dry_dir="$(mktemp -d /tmp/skymac-dry-run.XXXXXX)"
    fi
    mkdir -p "$dry_dir"
    if [ -e "$dry_dir/SkyMac.app" ] || [ -L "$dry_dir/SkyMac.app" ]; then
      fail "$dry_dir/SkyMac.app already exists; choose another dry-run directory."
    fi
    ditto "$app" "$dry_dir/SkyMac.app"
    echo "==> Dry run: SkyMac was unpacked to $dry_dir/SkyMac.app. Nothing was installed or launched."
    return 0
  fi

  if [ -L "$DEST" ]; then
    fail "$DEST is a symbolic link. Remove it or install SkyMac manually."
  fi
  if [ -e "$DEST" ]; then
    [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$DEST/Contents/Info.plist" 2>/dev/null || true)" = "io.github.skymac.SkyMac" ] \
      || fail "$DEST exists but does not appear to be SkyMac."
  fi

  if [ ! -w /Applications ] || { [ -e "$DEST" ] && [ ! -w "$DEST" ]; }; then
    USE_SUDO=1
    echo "==> Administrator access is needed to write to /Applications"
  fi

  # Prepare the new copy before quitting the running app.
  local stage_path
  stage_path="/Applications/.$(basename "$TMP")"
  admin mkdir "$stage_path" || fail "Could not create a temporary folder in /Applications."
  STAGE="$stage_path"
  admin ditto "$app" "$STAGE/SkyMac.app"
  admin xattr -dr com.apple.quarantine "$STAGE/SkyMac.app"

  # Quit gracefully so SkyMac restores pointer and display settings.
  if pgrep -x SkyMac >/dev/null 2>&1; then
    echo "==> Quitting SkyMac"
    osascript -e 'quit app "SkyMac"' </dev/null >/dev/null 2>&1 || true
    local i
    for i in 1 2 3 4 5 6 7 8 9 10; do
      pgrep -x SkyMac >/dev/null 2>&1 || break
      sleep 0.5
    done
    if pgrep -x SkyMac >/dev/null 2>&1; then
      fail "SkyMac is still running. Choose Quit SkyMac from its menu and run the installer again."
    fi
  fi

  echo "==> Installing to $DEST"
  if [ -e "$DEST" ]; then
    admin mv "$DEST" "$STAGE/previous.app"
  fi
  if ! admin mv "$STAGE/SkyMac.app" "$DEST"; then
    if [ -e "$STAGE/previous.app" ]; then
      admin mv "$STAGE/previous.app" "$DEST"
      open "$DEST" || true
    fi
    fail "Could not install SkyMac."
  fi
  admin xattr -dr com.apple.quarantine "$DEST"

  echo "==> Launching SkyMac"
  open "$DEST"
  echo "Done. SkyMac is in the menu bar."
}

main "$@"
