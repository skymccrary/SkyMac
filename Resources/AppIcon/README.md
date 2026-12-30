# App icon slot

Put the app icon here as AppIcon.icns, or as an AppIcon.iconset folder of PNGs.
scripts/build.sh copies it into the app and sets CFBundleIconFile.
Without an icon, macOS shows the default app icon.

The menu bar icon slot is Resources/MenuBarIconTemplate.png (18x18 pt, plus MenuBarIconTemplate@2x.png) or Resources/MenuBarIconTemplate.pdf. It is drawn as a template image, so use black shapes on a transparent background.
