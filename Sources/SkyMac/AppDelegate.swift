import ServiceManagement
import AppKit
import OSLog

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var features: [Feature] = []
    private let menu = NSMenu()
    private var onboarding: OnboardingWindowController?
    private let log = Logger(subsystem: "io.github.skymac.SkyMac", category: "app")

    func applicationDidFinishLaunching(_ notification: Notification) {
        ConfigStore.shared.load()
        features = FeatureRegistry.makeFeatures()
        for f in features where !ConfigStore.shared.hasEntry(f.id) {
            ConfigStore.shared.seedDefault(f.id, enabled: f.enabledByDefault)
        }
        applyConfigToFeatures(startStop: true)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            // Menu bar icon slot: if Resources/MenuBarIconTemplate.png (or .pdf) is bundled,
            // it is used as a template icon; otherwise an SF Symbol is shown.
            var image: NSImage?
            for ext in ["pdf", "png"] {
                if let url = Bundle.main.url(forResource: "MenuBarIconTemplate", withExtension: ext),
                   let custom = NSImage(contentsOf: url) {
                    custom.size = NSSize(width: 18, height: 18)
                    if ext == "png",
                       let retinaURL = Bundle.main.url(forResource: "MenuBarIconTemplate@2x", withExtension: "png"),
                       let data = try? Data(contentsOf: retinaURL),
                       let retina = NSBitmapImageRep(data: data) {
                        retina.size = NSSize(width: 18, height: 18)
                        custom.addRepresentation(retina)
                    }
                    image = custom
                    break
                }
            }
            if image == nil {
                image = NSImage(systemSymbolName: "desktopcomputer.and.macbook", accessibilityDescription: "SkyMac")
            }
            image?.isTemplate = true
            image?.accessibilityDescription = "SkyMac"
            button.image = image
            log.info("Menu bar icon: template=\(image?.isTemplate ?? false) representations=\(image?.representations.count ?? 0) size=\(image?.size.width ?? 0)x\(image?.size.height ?? 0)")
            if image == nil { button.title = "SkyMac" }
        }
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        rebuildMenu()

        showOnboardingIfNeeded()
        ModifierSelfTest.runIfRequested()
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

    // MARK: - Permissions

    /// Permissions needed by the features that are currently enabled, with the feature names that use them.
    private func neededPermissions() -> [(Permission, [String])] {
        var result: [(Permission, [String])] = []
        for permission in Permission.allCases {
            var users: [String] = []
            for f in features where f.isEnabled {
                if let reporter = f as? PermissionReporting, reporter.requiredPermissions.contains(permission) {
                    users.append(f.displayName)
                }
            }
            if !users.isEmpty { result.append((permission, users)) }
        }
        return result
    }

    private func missingPermissions() -> [Permission] {
        neededPermissions().map { $0.0 }.filter { !$0.isGranted }
    }

    private func showOnboardingIfNeeded() {
        let missing = missingPermissions()
        if ConfigStore.shared.onboardingCompleted {
            log.info("Onboarding: already completed; not shown. Missing permissions: \(missing.count)")
            return
        }
        if missing.isEmpty {
            ConfigStore.shared.onboardingCompleted = true
            log.info("Onboarding: all needed permissions already granted; not shown")
            return
        }
        log.info("Onboarding: showing; missing: \(missing.map { $0.title }.joined(separator: ", "), privacy: .public)")
        showOnboarding()
    }

    private func showOnboarding() {
        if onboarding == nil {
            let controller = OnboardingWindowController(permissionsProvider: { [weak self] in
                self?.neededPermissions() ?? []
            })
            controller.onClose = {
                ConfigStore.shared.onboardingCompleted = true
            }
            onboarding = controller
        }
        onboarding?.show()
    }

    @objc private func openPermissions(_ sender: NSMenuItem) {
        showOnboarding()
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
                    if let reporter = f as? PermissionReporting, let note = reporter.permissionNote() {
                        let noteItem = NSMenuItem(title: "  \(note)", action: #selector(openPermissions(_:)), keyEquivalent: "")
                        noteItem.target = self
                        menu.addItem(noteItem)
                    }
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

        addItem("Permissions…", #selector(openPermissions(_:)))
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
            .credits: NSAttributedString(string: "A simple peripheral controller for Mac.\nMIT License.")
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
