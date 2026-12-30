import AppKit
import CoreGraphics
import Foundation
import OSLog

/// Makes modifier keys held on a real keyboard apply to key presses sent by a mouse's side
/// buttons and to mouse clicks, so combinations such as Shift + side button or Shift + click
/// reach apps and games the same way they do on Windows.
///
/// Settings (features.mouseButtons.settings):
///   applyModifiersToMouseKeys (bool, default true)
///   applyModifiersToClicks (bool, default true)
///   mouseKeys (array of key names, default ["1"..."9","0","-","="]): keys treated as side-button
///     keys when the source device cannot be identified.
/// Per-device (features.mouseButtons.devices."<vendorID>:<productID>"):
///   remap (object, default empty): side-button key name -> replacement key name, e.g. {"1": "f1"}.
///     Remapping needs Input Monitoring to tell the mouse apart from the keyboard.
final class MouseButtonsFeature: Feature, PermissionReporting {
    let id = "mouseButtons"
    let displayName = "Mouse Buttons"
    var isEnabled = false
    let enabledByDefault = true

    private let log = Logger(subsystem: "io.github.skymac.SkyMac", category: "mousebuttons")
    private let tap = ModifierTap()
    private let devices = MouseKeyboardDevices()
    private var retryTimer: Timer?
    private var statsTimer: Timer?
    private var permissionTimer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var lastStats = (0, 0, 0)
    private var wantsListening = false

    var requiredPermissions: [Permission] {
        var p: [Permission] = [.accessibility]
        if !devices.remap.isEmpty { p.append(.inputMonitoring) }
        return p
    }

    func start() {
        readSettings()
        devices.onChange = { [weak self] in self?.devicesChanged() }
        wantsListening = Permission.inputMonitoring.isGranted
        devices.start(listen: wantsListening)
        tap.devices = devices
        devicesChanged()
        installTap(logResult: true)
        installObservers()
        startStatsTimer()
        if !wantsListening && !devices.remap.isEmpty { watchForInputMonitoring() }
    }

    func stop() {
        for t in [retryTimer, statsTimer, permissionTimer] { t?.invalidate() }
        retryTimer = nil
        statsTimer = nil
        permissionTimer = nil
        if let o = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(o)
            wakeObserver = nil
        }
        tap.stop()
        devices.stop()
        log.info("Mouse Buttons stopped")
    }

    func configDidReload() {
        guard isEnabled else { return }
        readSettings()
    }

    func permissionNote() -> String? {
        if !tap.isActive || Permission.simulateMissing { return "Needs Accessibility…" }
        if !devices.remap.isEmpty && !devices.listening { return "Remapping Needs Input Monitoring…" }
        return nil
    }

    // MARK: - Settings

    private func readSettings() {
        let fc = ConfigStore.shared.featureConfig(id)
        func bool(_ k: String, _ d: Bool) -> Bool {
            if case .bool(let b) = fc.settings[k] { return b }
            return d
        }
        let s = ModifierTapSettings()
        s.applyToMouseKeys = bool("applyModifiersToMouseKeys", true)
        s.applyToClicks = bool("applyModifiersToClicks", true)
        if case .array(let arr) = fc.settings["mouseKeys"] {
            var codes = Set<Int64>()
            for v in arr {
                if case .string(let name) = v, let k = KeyUsage.keyCode(forName: name) { codes.insert(k) }
            }
            s.mouseKeyCodes = codes
        }
        tap.settings = s

        var remap: [String: [UInt32: Int64]] = [:]
        for (devKey, dev) in fc.devices {
            guard case .object(let table) = dev["remap"] else { continue }
            var map: [UInt32: Int64] = [:]
            for (from, to) in table {
                guard case .string(let toName) = to,
                      let fromCode = KeyUsage.keyCode(forName: from),
                      let usage = KeyUsage.usage(forKeyCode: fromCode),
                      let toCode = KeyUsage.keyCode(forName: toName) else { continue }
                map[usage] = toCode
            }
            if !map.isEmpty { remap[devKey] = map }
        }
        devices.remap = remap
        log.info("Mouse Buttons settings: mouseKeys=\(s.applyToMouseKeys) clicks=\(s.applyToClicks) keyCount=\(s.mouseKeyCodes.count) remapDevices=\(remap.count)")
    }

    private func devicesChanged() {
        let list = devices.devices.map { "\($0.name) [\($0.key)]" }.joined(separator: ", ")
        log.info("Mice with a keyboard interface: \(self.devices.devices.count) \(list, privacy: .public); device attribution \(self.devices.listening ? "on" : "off (Input Monitoring not granted)", privacy: .public)")
    }

    // MARK: - Tap

    private func installTap(logResult: Bool) {
        if tap.start() {
            retryTimer?.invalidate()
            retryTimer = nil
            if logResult { log.info("Modifier tap active") }
        } else {
            if logResult { log.warning("Modifier tap could not start; Accessibility permission missing. Retrying.") }
            guard retryTimer == nil else { return }
            retryTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
                guard let self, self.isEnabled else { return }
                if self.tap.start() {
                    self.retryTimer?.invalidate()
                    self.retryTimer = nil
                    self.log.info("Modifier tap active (permission granted)")
                }
            }
        }
    }

    private func watchForInputMonitoring() {
        permissionTimer?.invalidate()
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            guard let self, self.isEnabled else { return }
            if Permission.inputMonitoring.isGranted {
                self.permissionTimer?.invalidate()
                self.permissionTimer = nil
                self.devices.start(listen: true)
                self.log.info("Input Monitoring granted; device attribution on")
            }
        }
    }

    private func installObservers() {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.tap.tracker.reset()
            if self.isEnabled { self.tap.reenable() }
        }
    }

    private func startStatsTimer() {
        statsTimer?.invalidate()
        statsTimer = Timer.scheduledTimer(withTimeInterval: 10.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            let now = (self.tap.stampedKeys, self.tap.stampedClicks, self.tap.attributedToMouse)
            if now != self.lastStats {
                self.log.info("Modifiers applied: keys=\(now.0) clicks=\(now.1) keys attributed to mouse=\(now.2)")
                self.lastStats = now
            }
        }
    }
}
