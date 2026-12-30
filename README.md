# SkyMac

A small, lightweight macOS menu bar app for mouse, scrolling, display, and audio controls that macOS does not offer on its own. No Dock icon, no third-party dependencies.

Requires macOS 14 or later (software volume attenuation requires macOS 14.2+).

## Build

Only the Xcode Command Line Tools are needed (`xcode-select --install`).

```sh
scripts/build.sh            # build, sign, and install to /Applications/SkyMac.app
scripts/build.sh --launch   # same, then launch
scripts/build.sh --no-install
```

## Features

- **Volume** (`volume`): controls output volume for the current default audio device using the Mac volume keys and a menu slider. Picks a backend per device automatically:
  1. **Native**: lets macOS handle devices that expose a settable hardware volume.
  2. **DDC**: adjusts external display speakers over DDC/CI (VCP `0x62`) on Apple Silicon when supported.
  3. **Software**: attenuates audio via a Core Audio process tap for HDMI/DisplayPort outputs without hardware volume control. Falls back to passthrough if System Audio Recording permission is not granted.
  - Supports `Shift+Option` + volume keys for fine 1/64 steps.
  - Per-device overrides in `config.json` under `features.volume.devices.<uid>`: `backend` (`"auto"`, `"native"`, `"ddc"`, `"software"`), `level`, and `muted`.
  - Feature settings: `step` (default `0.0625`), `fineStep` (default `0.015625`), `showHUD` (default `true`).

## Menu

- One on/off toggle per feature (plus active feature controls)
- **Launch at Login** (off by default)
- **Open Config**, **Reload Config**
- **About SkyMac**, **Quit SkyMac**

## Configuration

Settings live in `~/Library/Application Support/SkyMac/config.json`, created with defaults on first launch. It is never committed.

## Adding a feature

1. Add a file under `Sources/SkyMac/Features/` defining a type that conforms to `Feature` (`id`, `displayName`, `isEnabled`, `start()`, `stop()`).
2. Add one line to `FeatureRegistry.makeFeatures()` in `Sources/SkyMac/FeatureRegistry.swift`.

Removing a feature is the reverse.

## Code signing

macOS ties permission grants (such as Accessibility and System Audio Recording) to an app's code signature. `scripts/build.sh` signs with an "Apple Development" identity if one exists, otherwise with a certificate named "SkyMac Local Signing", otherwise ad-hoc. `scripts/create-signing-identity.sh` creates the local certificate.

## License

MIT
