<p align="center"><img src="docs/logo.png" width="160" alt="SkyMac logo"></p>

<h1 align="center">SkyMac</h1>

<p align="center"><strong>One small app that makes your mouse, keyboard, and monitors just work on a Mac.</strong></p>

<p align="center">
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-black">
  <img alt="Apple Silicon" src="https://img.shields.io/badge/Apple%20Silicon-supported-black">
  <img alt="MIT License" src="https://img.shields.io/badge/license-MIT-blue">
</p>

## Why

Plugging a regular mouse, keyboard, or external monitor into a Mac usually means hunting down a pile of separate third-party utilities: one to invert the mouse scroll wheel without breaking the trackpad, one to make extra mouse buttons and Shift-clicks work, one to get the volume keys working with your monitor or TV, and one more to control external display brightness. Each has its own settings, permissions, and updates to keep track of.

SkyMac is a quality of life fix for that headache. It is a simple peripheral controller that does all of those things in one lightweight menu bar app, so third-party peripherals behave the way you expect without the extra software. It is open source, does no tracking, and never uses the network.

## Features

**Volume control**
- Volume keys work on HDMI and DisplayPort TVs and monitors.
- Uses the monitor's real volume over DDC where the display supports it.
- Otherwise lowers the sound in software before it reaches the TV.
- On-screen volume HUD, plus fine steps with Shift+Option.

**Brightness control**
- External monitors over DDC.
- Software dimming for TVs that do not support DDC brightness.
- Brightness keys follow the display under the pointer. The built-in display stays with macOS.

**Scrolling**
- Inverts the mouse scroll wheel while keeping trackpad natural scrolling.
- Fixed line-based scrolling with no acceleration lag.

**Mouse buttons**
- Keyboard modifiers such as Shift reliably apply to mouse clicks and side buttons, for example in games.

**Pointer**
- Pointer acceleration off for mice, with an optional speed setting. Trackpads are unchanged.

Each feature can be turned on or off from the menu bar.

## Install

The prebuilt downloads require macOS 14 or later and an Apple Silicon Mac. Running the installer again updates SkyMac and keeps your settings.

### Terminal

Run this command in Terminal:

```sh
curl -fsSL https://raw.githubusercontent.com/skymccrary/SkyMac/main/scripts/install.sh | bash
```

The installer downloads the latest zip, replaces `/Applications/SkyMac.app`, removes the quarantine attribute, and launches SkyMac.

### Manual DMG install

1. Download [`SkyMac-1.0.0.dmg`](https://github.com/skymccrary/SkyMac/releases/download/v1.0.0/SkyMac-1.0.0.dmg), or get the newest version from [Releases](https://github.com/skymccrary/SkyMac/releases/latest).
2. Open the DMG and drag `SkyMac.app` onto the **Applications** folder shortcut. If you downloaded the zip instead, unzip it and move `SkyMac.app` to Applications.
3. Open SkyMac from Applications. It lives in the menu bar and has no Dock icon.

SkyMac is not notarized. If macOS blocks the first manual launch, right-click `SkyMac.app` and choose **Open**. On newer versions of macOS, try to open it once, then go to **System Settings > Privacy & Security** and choose **Open Anyway**. Alternatively, remove the quarantine attribute in Terminal:

```sh
xattr -dr com.apple.quarantine /Applications/SkyMac.app
```

## First run

On first launch, SkyMac opens a setup window. Each permission is listed with a short explanation, a live status, and an **Allow…** button that opens the matching page in System Settings. A **Launch at Login** option is offered there too. Until a permission is granted, the features that need it stay idle and the menu shows a note. You can reopen the window later from **Permissions…**.

| Permission | Why | Feature |
| --- | --- | --- |
| Accessibility | Lets SkyMac adjust scrolling, respond to volume and brightness keys, and apply keyboard modifiers to mouse buttons. | Scrolling, Mouse Buttons, Volume, Brightness |
| System Audio Recording | Lets SkyMac control the volume of TVs and monitors that macOS cannot adjust itself. No audio is saved. | Volume |
| Input Monitoring | Lets SkyMac tell whether a key came from the mouse or the keyboard. Only needed to remap mouse buttons. | Mouse Buttons (optional) |

## Configuration

Settings are stored in `~/Library/Application Support/SkyMac/config.json`. Use **Open Config** in the menu to edit it, then **Reload Config**.

```json
{
  "version": 1,
  "features": {
    "scrolling": {
      "enabled": true,
      "settings": { "reverseVertical": true, "linesPerNotch": 3 }
    },
    "mouseButtons": {
      "enabled": true,
      "devices": {
        "1234:5678": { "remap": { "11": "f1" } }
      }
    },
    "pointerAcceleration": {
      "enabled": true,
      "settings": { "speed": -1 }
    }
  }
}
```

`1234:5678` is a placeholder for a mouse's vendor and product ID. Per-device settings are optional.

## Build from source

You need macOS 14 or later and the Xcode Command Line Tools (`xcode-select --install`).

```sh
git clone https://github.com/skymccrary/SkyMac.git
cd SkyMac
scripts/create-signing-identity.sh   # once: creates a local "SkyMac Local Signing" certificate
scripts/build.sh --launch            # build, sign, install to /Applications, and launch
```

A stable local signature keeps permission grants across rebuilds. Without one, the build is signed ad-hoc.

To make a distributable zip, and optionally a DMG:

```sh
scripts/build.sh --dist
scripts/build.sh --dist --dmg
```

The files are written to `dist/`.

Icon slots, if you add artwork: `Resources/AppIcon/AppIcon.icns` for the app icon, and `Resources/MenuBarIconTemplate.png` or `.pdf` for the menu bar icon.

## Privacy

SkyMac makes no network connections and collects no data. Audio used for software volume never leaves the Mac, and nothing is recorded or saved. Settings stay in the local config file.

## Uninstall

1. Quit SkyMac from its menu.
2. If Launch at Login is on, turn it off first.
3. Move `/Applications/SkyMac.app` to the Trash.
4. Delete `~/Library/Application Support/SkyMac`.
5. Optionally remove SkyMac from the permission lists in System Settings > Privacy & Security.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). To report a security issue, see [SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE)
