import ServiceManagement
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var features: [Feature] = []
    private let menu = NSMenu()

    func applicationDidFinishLaunching(_ notification: Notification) {
        ConfigStore.shared.load()
        features = FeatureRegistry.makeFeatures()
        applyConfigToFeatures(startStop: true)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            let image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: "SkyMac")
            image?.isTemplate = true
            button.image = image
            if image == nil { button.title = "SkyMac" }
        }
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        rebuildMenu()
    }

    func applicationWillTerminate(_ notification: Notification) {
        for f in features where f.isEnabled { f.stop() }
    }

    // MARK: - Features

    /// Syncs each feature's enabled flag from config and optionally starts or stops it.
    private func applyConfigToFeatures(startStop: Bool) {
        for f in features {
            let wanted = ConfigStore.shared.isEnabled(f.id)
            var justStarted = false
            if startStop {
                if wanted && !f.isEnabled {
                    f.isEnabled = true
                    f.start()
                    justStarted = true
                } else if !wanted && f.isEnabled {
                    f.stop()
                    f.isEnabled = false
                }
            } else {
                f.isEnabled = wanted
            }
            if !justStarted {
                f.configDidReload()
            }
        }
    }

    // MARK: - Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuildMenu()
    }

    private func rebuildMenu() {
        menu.removeAllItems()

        if features.isEmpty {
            let none = NSMenuItem(title: "No features installed", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        } else {
            for (index, f) in features.enumerated() {
                if index > 0 {
                    menu.addItem(.separator())
                }
                let item = NSMenuItem(title: f.displayName, action: #selector(toggleFeature(_:)), keyEquivalent: "")
                item.target = self
                item.tag = index
                item.state = f.isEnabled ? .on : .off
                menu.addItem(item)

                if f.isEnabled {
                    for extra in f.menuItems() {
                        menu.addItem(extra)
                    }
                }
            }
        }

        menu.addItem(.separator())

        let login = NSMenuItem(title: "Launch at Login", action: #selector(toggleLaunchAtLogin(_:)), keyEquivalent: "")
        login.target = self
        login.state = LoginItem.isEnabled ? .on : (LoginItem.needsApproval ? .mixed : .off)
        menu.addItem(login)

        menu.addItem(.separator())

        addItem("Open Config", #selector(openConfig(_:)))
        addItem("Reload Config", #selector(reloadConfig(_:)))

        menu.addItem(.separator())

        addItem("About SkyMac", #selector(showAbout(_:)))
        let quit = NSMenuItem(title: "Quit SkyMac", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    private func addItem(_ title: String, _ action: Selector) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
    }

    // MARK: - Actions

    @objc private func toggleFeature(_ sender: NSMenuItem) {
        guard features.indices.contains(sender.tag) else { return }
        let f = features[sender.tag]
        if f.isEnabled {
            f.stop()
            f.isEnabled = false
        } else {
            f.isEnabled = true
            f.start()
        }
        ConfigStore.shared.setEnabled(f.id, f.isEnabled)
    }

    @objc private func toggleLaunchAtLogin(_ sender: NSMenuItem) {
        do {
            try LoginItem.setEnabled(!LoginItem.isEnabled)
            if LoginItem.needsApproval {
                SMAppService.openSystemSettingsLoginItems()
            }
        } catch {
            showAlert(title: "Could not change Launch at Login", message: error.localizedDescription)
        }
    }

    @objc private func openConfig(_ sender: NSMenuItem) {
        let store = ConfigStore.shared
        if !FileManager.default.fileExists(atPath: store.fileURL.path) {
            store.load()
        }
        NSWorkspace.shared.open(store.fileURL)
    }

    @objc private func reloadConfig(_ sender: NSMenuItem) {
        ConfigStore.shared.load()
        if let err = ConfigStore.shared.loadError {
            showAlert(title: "Could not reload config", message: "\(err)\n\nThe file was left unchanged.")
            return
        }
        applyConfigToFeatures(startStop: true)
        rebuildMenu()
    }

    @objc private func showAbout(_ sender: NSMenuItem) {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "SkyMac",
            .credits: NSAttributedString(string: "A small menu bar utility.\nMIT License.")
        ])
    }

    private func showAlert(title: String, message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }
}
