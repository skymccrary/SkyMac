# SkyMac

A small, lightweight macOS menu bar app for mouse, scrolling, display, and audio controls that macOS does not offer on its own. No Dock icon, no third-party dependencies.

Requires macOS 14 or later.

## Build

Only the Xcode Command Line Tools are needed (`xcode-select --install`).

```sh
scripts/build.sh            # build, sign, and install to /Applications/SkyMac.app
scripts/build.sh --launch   # same, then launch
scripts/build.sh --no-install
```

## Menu

- One on/off toggle per feature
- **Launch at Login** (off by default)
- **Open Config**, **Reload Config**
- **About SkyMac**, **Quit SkyMac**

## Configuration

Settings live in `~/Library/Application Support/SkyMac/config.json`, created with defaults on first launch. It is never committed.

```json
{
  "version": 1,
  "features": {
    "example": {
      "enabled": false,
      "settings": {},
      "devices": {}
    }
  }
}
```

Each feature owns its entry. `settings` holds feature-wide options, and `devices` holds optional per-device options keyed by a device identifier, so features that behave differently per display or audio output can store that locally.

## Adding a feature

1. Add a file under `Sources/SkyMac/Features/` defining a type that conforms to `Feature` (`id`, `displayName`, `isEnabled`, `start()`, `stop()`).
2. Add one line to `FeatureRegistry.makeFeatures()` in `Sources/SkyMac/FeatureRegistry.swift`.

Removing a feature is the reverse.

## Code signing

macOS ties permission grants (such as Accessibility) to an app's code signature. `scripts/build.sh` signs with an "Apple Development" identity if one exists, otherwise with a certificate named "SkyMac Local Signing", otherwise ad-hoc. `scripts/create-signing-identity.sh` creates the local certificate.

## License

MIT
