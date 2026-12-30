import AppKit

// SkyMac is a menu bar only app (LSUIElement). The delegate is kept alive by this global.
let appDelegate = AppDelegate()
let app = NSApplication.shared
app.delegate = appDelegate
app.setActivationPolicy(.accessory)
app.run()
