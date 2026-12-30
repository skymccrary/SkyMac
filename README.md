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

Each feature has its own on/off toggle in the menu.

- **Volume** (`volume`): controls output volume for the current default audio device using the Mac volume keys and a menu slider. Picks a backend per device automatically:
  1. **Native**: lets macOS handle devices that expose a settable hardware volume.
  2. **DDC**: adjusts external display speakers over DDC/CI (VCP `0x62`) on Apple Silicon when supported.
  3. **Software**: attenuates audio via a Core Audio process tap for HDMI/DisplayPort outputs without hardware volume control. Falls back to passthrough if System Audio Recording permission is not granted.
  - Supports `Shift+Option` + volume keys for fine 1/64 steps.
  - Per-device overrides in `features.volume.devices.<uid>`: `backend` (`"auto"`, `"native"`, `"ddc"`, `"software"`), `level`, and `muted`.
  - Settings: `step` (default `0.0625`), `fineStep` (default `0.015625`), `showHUD` (default `true`).
- **Scrolling** (`scrolling`, on by default): mouse wheel only; the trackpad and other continuous scrolling are never changed.
  - `reverseVertical` (default `true`): mouse wheel scrolls the traditional way while the trackpad keeps natural scrolling.
  - `reverseHorizontal` (default `false`).
  - `linesPerNotch` (default `3`): fixed distance per wheel notch, with no acceleration. `0` keeps the system line count.
  - `pixelMode` (default `false`) and `pixelsPerNotch` (default `30`): scroll by pixels instead of lines.
  - Per-device overrides in `features.scrolling.devices."<vendorID>:<productID>"` accept the same keys and apply while exactly one mouse is connected.
  - The menu has a **Reverse Mouse Scroll** checkmark to flip the direction instantly.
- **Mouse Buttons** (`mouseButtons`, on by default): makes modifier keys held on a real keyboard apply to key presses sent by a mouse's side buttons and to mouse clicks, so combinations such as Shift + side button or Shift + click reach apps and games.
  - Tracks held Shift, Control, Option, and Command keys from every keyboard, and adds any that are missing to side-button key events and to left, right, and other mouse button events. It never posts modifier keys itself, so no modifier can get stuck.
  - When Input Monitoring is granted, key presses are attributed to the mouse through its keyboard interface. Otherwise, keys in `mouseKeys` are treated as side-button keys.
  - `applyModifiersToMouseKeys` (default `true`), `applyModifiersToClicks` (default `true`).
  - `mouseKeys` (default `["1","2","3","4","5","6","7","8","9","0","-","="]`).
  - Optional per-device remap in `features.mouseButtons.devices."<vendorID>:<productID>".remap`, e.g. `{"11": "f1"}`. Remapping needs Input Monitoring.

- **Brightness** (`brightness`, on by default): controls the brightness of external displays. The built-in display is left to macOS.
  - **DDC**: used when the display answers a DDC/CI brightness read (VCP `0x10`) on Apple Silicon.
  - **Software**: used otherwise. Dims the display by scaling its gamma table, and restores the original table when the feature is turned off, SkyMac quits, or displays change. If the system changes the table while dimming (for example Night Shift), the new table is picked up and dimming is reapplied.
  - Brightness up/down keys control the external display under the mouse pointer. When the pointer is on the built-in display, the keys go to macOS unchanged. `Shift+Option` gives fine steps.
  - The menu shows a slider for each external display with its backend.
  - Settings: `controlAllExternal` (default `false`), `step` (default `0.0625`), `fineStep` (default `0.015625`), `showHUD` (default `true`).
  - Per display in `features.brightness.devices."<display UUID>"`: `backend` (`"auto"`, `"ddc"`, `"software"`, `"off"`) and `level`.

- **Pointer Acceleration Off** (`pointerAcceleration`, on by default): turns off macOS pointer acceleration for mice only. The previous value is restored when the feature is turned off or SkyMac quits, and it is re-applied when a mouse connects and after wake. Trackpads are never changed.
  - `speed` (optional): a linear acceleration value to use instead of off (`-1`). Per-device: `features.pointerAcceleration.devices."<vendorID>:<productID>".speed`.

## Permissions

On first launch, SkyMac shows a small setup window listing the permissions its enabled features need, each with a live status and an Allow button, plus a Launch at Login switch. It is not shown if everything is already granted, and it is not shown again after it is closed. It can be reopened from **Permissions…** in the menu. If a permission is missing, the affected feature shows a note in the menu.

| Permission | Used by | Why |
| --- | --- | --- |
| Accessibility | Volume, Scrolling, Mouse Buttons, Brightness | Lets SkyMac read and adjust volume keys, mouse scroll events, mouse buttons, and key presses. |
| System Audio Recording | Volume | Lets SkyMac lower the sound sent to outputs without their own volume control. Nothing is recorded or saved. |
| Input Monitoring | Mouse Buttons (optional) | Lets SkyMac tell which device a key press came from, which is needed for per-mouse button remapping. |

Grant permissions in **System Settings > Privacy & Security**.

## Menu

- One on/off toggle per feature (plus active feature controls)
- **Launch at Login** (off by default)
- **Permissions…**, **Open Config**, **Reload Config**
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
