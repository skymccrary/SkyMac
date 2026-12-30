import ServiceManagement
import AppKit

/// Small window listing the permissions SkyMac needs, with live status and a button for each.
final class OnboardingWindowController: NSWindowController, NSWindowDelegate {
    private struct Row {
        let title: String
        let reason: String
        let isGranted: () -> Bool
        let action: () -> Void
        let statusLabel: NSTextField
        let button: NSButton
    }

    private var rows: [Row] = []
    private var refreshTimer: Timer?
    private let stack = NSStackView()
    private let permissionsProvider: () -> [(Permission, [String])]
    var onClose: (() -> Void)?

    /// `permissionsProvider` returns each needed permission with the names of the enabled features that use it.
    init(permissionsProvider: @escaping () -> [(Permission, [String])]) {
        self.permissionsProvider = permissionsProvider
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 320),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "SkyMac Permissions"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        buildContent()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show() {
        rebuildRows()
        refresh()
        window?.center()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    func windowWillClose(_ notification: Notification) {
        refreshTimer?.invalidate()
        refreshTimer = nil
        onClose?()
    }

    private func buildContent() {
        guard let content = window?.contentView else { return }
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 22),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
        ])
    }

    private func rebuildRows() {
        for v in stack.arrangedSubviews {
            stack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        rows = []

        let heading = NSTextField(labelWithString: "Set up SkyMac")
        heading.font = .systemFont(ofSize: 18, weight: .semibold)
        stack.addArrangedSubview(heading)

        let intro = NSTextField(wrappingLabelWithString: "SkyMac needs the permissions below for the features that are turned on. Click Allow… to open the right page in System Settings, then turn on SkyMac there.")
        intro.textColor = .secondaryLabelColor
        stack.addArrangedSubview(intro)
        intro.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        for (permission, features) in permissionsProvider() {
            let reason = Self.reason(for: permission, features: features)
            addRow(title: permission.title, reason: reason, granted: { permission.isGranted }, action: { permission.request() })
        }

        addRow(
            title: "Launch at Login",
            reason: "Starts SkyMac automatically when you log in, so your settings apply right away.",
            granted: { LoginItem.isEnabled },
            action: {
                do {
                    try LoginItem.setEnabled(!LoginItem.isEnabled)
                    if LoginItem.needsApproval { SMAppService.openSystemSettingsLoginItems() }
                } catch {
                    NSLog("SkyMac: could not change Launch at Login: \(error.localizedDescription)")
                }
            },
            isSwitch: true
        )

        let done = NSButton(title: "Done", target: self, action: #selector(closeWindow))
        done.bezelStyle = .rounded
        done.keyEquivalent = "\r"
        let spacer = NSView()
        let footer = NSStackView(views: [spacer, done])
        footer.orientation = .horizontal
        stack.addArrangedSubview(footer)
        footer.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func addRow(title: String, reason: String, granted: @escaping () -> Bool, action: @escaping () -> Void, isSwitch: Bool = false) {
        let name = NSTextField(labelWithString: title)
        name.font = .systemFont(ofSize: 13, weight: .medium)
        let detail = NSTextField(wrappingLabelWithString: reason)
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        let text = NSStackView(views: [name, detail])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2

        let status = NSTextField(labelWithString: "")
        status.font = .systemFont(ofSize: 12)

        let button: NSButton
        if isSwitch {
            button = NSButton(checkboxWithTitle: "", target: self, action: #selector(rowAction(_:)))
        } else {
            button = NSButton(title: "Allow…", target: self, action: #selector(rowAction(_:)))
            button.bezelStyle = .rounded
        }
        button.tag = rows.count

        let row = NSStackView(views: [text, NSView(), status, button])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        stack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        text.widthAnchor.constraint(lessThanOrEqualToConstant: 300).isActive = true

        rows.append(Row(title: title, reason: reason, isGranted: granted, action: action, statusLabel: status, button: button))
    }

    @objc private func rowAction(_ sender: NSButton) {
        guard rows.indices.contains(sender.tag) else { return }
        rows[sender.tag].action()
        refresh()
    }

    @objc private func closeWindow() {
        window?.close()
    }

    private func refresh() {
        for row in rows {
            let ok = row.isGranted()
            if row.button.title.isEmpty && row.button.tag >= 0 && row.title == "Launch at Login" {
                row.button.state = ok ? .on : .off
                row.statusLabel.stringValue = ok ? "On" : "Off"
                row.statusLabel.textColor = .secondaryLabelColor
            } else {
                row.statusLabel.stringValue = ok ? "✓ Granted" : "Not granted"
                row.statusLabel.textColor = ok ? .systemGreen : .systemOrange
                row.button.isHidden = ok
            }
        }
    }

    private static func reason(for permission: Permission, features: [String]) -> String {
        let used = features.isEmpty ? "" : " Used by: \(features.joined(separator: ", "))."
        switch permission {
        case .accessibility:
            return "Lets SkyMac adjust scrolling, respond to volume and brightness keys, and apply keyboard modifiers to mouse buttons." + used
        case .inputMonitoring:
            return "Lets SkyMac tell whether a key press came from your mouse or your keyboard. Only needed for remapping mouse buttons." + used
        case .systemAudioRecording:
            return "Lets SkyMac control the volume of TVs and monitors that macOS cannot adjust itself. No audio is saved or sent anywhere." + used
        }
    }
}

