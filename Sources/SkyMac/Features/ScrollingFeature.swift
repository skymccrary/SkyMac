import AppKit
import Foundation
import OSLog

/// Mouse-only scrolling: reverses the wheel direction and uses a fixed number of lines
/// per notch, with no acceleration. Trackpad and other continuous scrolling is untouched.
///
/// Settings (features.scrolling.settings):
///   reverseVertical (bool, default true), reverseHorizontal (bool, default false),
///   linesPerNotch (number, default 3; 0 keeps the system line count),
///   pixelMode (bool, default false), pixelsPerNotch (number, default 30).
/// Per-device overrides (features.scrolling.devices."<vendorID>:<productID>") accept the same keys
/// and apply while exactly one mouse is connected.
final class ScrollingFeature: Feature, PermissionReporting {
    let id = "scrolling"
    let displayName = "Scrolling"
    var isEnabled = false
    let enabledByDefault = true

    private let log = Logger(subsystem: "io.github.skymac.SkyMac", category: "scrolling")
    private let tap = ScrollTap()
    private let devices = MouseDevices()
    private var retryTimer: Timer?
    private var statsTimer: Timer?
    private var lastStats = (0, 0, 0)
    private var reverseVertical = true
    private var wakeObserver: NSObjectProtocol?

    var requiredPermissions: [Permission] { [.accessibility] }

    func start() {
        devices.onChange = { [weak self] in self?.devicesChanged() }
        devices.start()
        applySettings()
        installTap(logResult: true)
        startStatsTimer()
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, self.isEnabled else { return }
            // Event taps can be disabled across sleep; make sure ours is running again.
            if self.tap.isActive { self.tap.reenable() } else { self.installTap(logResult: false) }
        }
    }

    func stop() {
        if let o = wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(o); wakeObserver = nil }
        retryTimer?.invalidate()
        retryTimer = nil
        statsTimer?.invalidate()
        statsTimer = nil
        tap.stop()
        devices.stop()
        log.info("Scrolling stopped")
    }

    func configDidReload() {
        guard isEnabled else { return }
        applySettings()
        if !tap.isActive { installTap(logResult: true) }
    }

    func permissionNote() -> String? {
        (tap.isActive && !Permission.simulateMissing) ? nil : "Needs Accessibility…"
    }

    // MARK: - Menu

    func menuItems() -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        let rev = NSMenuItem(title: "  Reverse Mouse Scroll", action: #selector(toggleReverse), keyEquivalent: "")
        rev.target = self
        rev.state = reverseVertical ? .on : .off
        items.append(rev)
        return items
    }

    @objc private func toggleReverse() {
        reverseVertical.toggle()
        var fc = ConfigStore.shared.featureConfig(id)
        fc.settings["reverseVertical"] = .bool(reverseVertical)
        ConfigStore.shared.setFeatureConfig(id, fc)
        applySettings()
        log.info("Reverse mouse scroll set to \(self.reverseVertical)")
    }

    @objc private func openAccessibility() {
        Permission.accessibility.openSettings()
    }

    // MARK: - Settings

    private func devicesChanged() {
        let list = devices.mice.map { "\($0.name) [\($0.key)]" }.joined(separator: ", ")
        log.info("Mice connected: \(self.devices.mice.count) \(list, privacy: .public)")
        if isEnabled { applySettings() }
    }

    private func applySettings() {
        let fc = ConfigStore.shared.featureConfig(id)
        var values = fc.settings
        // Per-device overrides apply when exactly one mouse is connected.
        if devices.mice.count == 1, let dev = fc.devices[devices.mice[0].key] {
            for (k, v) in dev { values[k] = v }
        }
        func bool(_ k: String, _ d: Bool) -> Bool {
            if case .bool(let b) = values[k] { return b }
            return d
        }
        func int(_ k: String, _ d: Int64) -> Int64 {
            if case .number(let n) = values[k] { return Int64(n) }
            return d
        }
        reverseVertical = bool("reverseVertical", true)
        let rh = bool("reverseHorizontal", false)
        let lines = max(0, int("linesPerNotch", 3))
        let pixel = bool("pixelMode", false)
        let px = max(1, int("pixelsPerNotch", 30))
        tap.update { s in
            s.reverseVertical = self.reverseVertical
            s.reverseHorizontal = rh
            s.linesPerNotch = lines
            s.pixelMode = pixel
            s.pixelsPerNotch = px
        }
        log.info("Scroll settings: reverseVertical=\(self.reverseVertical) reverseHorizontal=\(rh) linesPerNotch=\(lines) pixelMode=\(pixel)")
    }

    private func installTap(logResult: Bool) {
        if tap.start() {
            retryTimer?.invalidate()
            retryTimer = nil
            if logResult { log.info("Scroll tap active") }
        } else {
            if logResult { log.warning("Scroll tap could not start; Accessibility permission missing. Retrying.") }
            guard retryTimer == nil else { return }
            retryTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
                guard let self, self.isEnabled else { return }
                if self.tap.start() {
                    self.retryTimer?.invalidate()
                    self.retryTimer = nil
                    self.log.info("Scroll tap active (permission granted)")
                }
            }
        }
    }

    private func startStatsTimer() {
        statsTimer?.invalidate()
        statsTimer = Timer.scheduledTimer(withTimeInterval: 10.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            let now = (
                self.tap.counters.transformed.withLock { $0 },
                self.tap.counters.passedContinuous.withLock { $0 },
                self.tap.counters.passedOther.withLock { $0 }
            )
            if now != self.lastStats {
                self.log.info("Scroll events: transformed=\(now.0) trackpad/continuous passed=\(now.1) other passed=\(now.2)")
                self.lastStats = now
            }
        }
    }
}
