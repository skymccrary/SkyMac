import AppKit
import CoreGraphics
import Foundation
import OSLog

/// Controls brightness of external displays.
/// - DDC/CI (VCP 0x10) when the display answers a brightness read.
/// - Software dimming through the gamma table otherwise.
/// The built-in display is left to macOS.
///
/// Settings (features.brightness.settings):
///   controlAllExternal (bool, default false): brightness keys change every external display.
///   step (default 1/16), fineStep (default 1/64), showHUD (default true).
/// Per display (features.brightness.devices."<display UUID>"):
///   backend ("auto"|"ddc"|"software"|"off"), level (0...1).
final class BrightnessFeature: NSObject, Feature, PermissionReporting {
    enum Backend: String { case ddc, software, off
        var label: String {
            switch self {
            case .ddc: return "DDC"
            case .software: return "Software"
            case .off: return "Off"
            }
        }
    }

    final class ExternalDisplay {
        let id: CGDirectDisplayID
        let uuid: String
        let name: String
        var backend: Backend = .software
        var level: Double = 1.0
        var ddc: DisplayDDC.Display?
        init(id: CGDirectDisplayID, uuid: String, name: String) {
            self.id = id
            self.uuid = uuid
            self.name = name
        }
    }

    let id = "brightness"
    let displayName = "Brightness"
    var isEnabled = false
    let enabledByDefault = true

    var requiredPermissions: [Permission] { [.accessibility] }

    private let log = Logger(subsystem: "io.github.skymac.SkyMac", category: "brightness")
    private let ddc = DisplayDDC()
    private let gamma = GammaDimmer()
    private let keys = BrightnessKeyTap()
    private let hud = VolumeHUD()
    private var displays: [ExternalDisplay] = []
    private var retryTimer: Timer?
    private var reconfigPending: DispatchWorkItem?
    private var wakeObserver: NSObjectProtocol?
    private var controlAll = false
    private var step = 1.0 / 16.0
    private var fineStep = 1.0 / 64.0
    private var showHUD = true
    private var generation = 0

    override init() {
        super.init()
        keys.shouldHandle = { [weak self] action in
            self?.handleKey(action) ?? false
        }
    }

    func start() {
        readSettings()
        detectDisplays()
        installKeyTap()
        CGDisplayRegisterReconfigurationCallback(Self.reconfigureCallback, Unmanaged.passUnretained(self).toOpaque())
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.keys.reenable()
            self.scheduleRedetect(delay: 2.0)
        }
        if ProcessInfo.processInfo.environment["SKYMAC_BRIGHTNESS_TEST"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { [weak self] in self?.runDimmingTest() }
        }
    }

    func stop() {
        CGDisplayRemoveReconfigurationCallback(Self.reconfigureCallback, Unmanaged.passUnretained(self).toOpaque())
        if let o = wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(o); wakeObserver = nil }
        retryTimer?.invalidate()
        retryTimer = nil
        reconfigPending?.cancel()
        keys.stop()
        gamma.restoreAll()
        for d in displays { if let s = d.ddc { ddc.release(s) } }
        displays = []
        generation += 1
        log.info("Brightness stopped; software dimming restored")
    }

    func configDidReload() {
        guard isEnabled else { return }
        readSettings()
        detectDisplays()
    }

    func permissionNote() -> String? {
        (keys.isActive && !Permission.simulateMissing) ? nil : "Needs Accessibility…"
    }

    // MARK: - Settings

    private func readSettings() {
        let fc = ConfigStore.shared.featureConfig(id)
        if case .bool(let b) = fc.settings["controlAllExternal"] { controlAll = b } else { controlAll = false }
        if case .number(let n) = fc.settings["step"], n > 0, n <= 0.5 { step = n } else { step = 1.0 / 16.0 }
        if case .number(let n) = fc.settings["fineStep"], n > 0, n <= 0.25 { fineStep = n } else { fineStep = 1.0 / 64.0 }
        if case .bool(let b) = fc.settings["showHUD"] { showHUD = b } else { showHUD = true }
    }

    private func savedLevel(_ uuid: String) -> Double? {
        let fc = ConfigStore.shared.featureConfig(id)
        if case .number(let n) = fc.devices[uuid]?["level"] { return max(0, min(1, n)) }
        return nil
    }

    private func override(_ uuid: String) -> String {
        let fc = ConfigStore.shared.featureConfig(id)
        if case .string(let s) = fc.devices[uuid]?["backend"] { return s.lowercased() }
        return "auto"
    }

    private func saveLevel(_ d: ExternalDisplay) {
        var fc = ConfigStore.shared.featureConfig(id)
        var dev = fc.devices[d.uuid] ?? [:]
        dev["level"] = .number((d.level * 1000).rounded() / 1000)
        if dev["backend"] == nil { dev["backend"] = .string("auto") }
        fc.devices[d.uuid] = dev
        ConfigStore.shared.setFeatureConfig(id, fc)
    }

    // MARK: - Detection

    private static func uuidString(_ id: CGDirectDisplayID) -> String {
        guard let cf = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return "display-\(id)" }
        return CFUUIDCreateString(kCFAllocatorDefault, cf) as String
    }

    private func detectDisplays() {
        generation += 1
        let gen = generation
        gamma.restoreAll()
        for d in displays { if let s = d.ddc { ddc.release(s) } }
        displays = []

        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &ids, &count) == .success else { return }
        for i in 0..<Int(count) {
            let did = ids[i]
            let name = Self.screenName(for: did) ?? "Display"
            if CGDisplayIsBuiltin(did) != 0 {
                log.info("Detected display: '\(name, privacy: .public)' [built-in] -> macOS")
                continue
            }
            let d = ExternalDisplay(id: did, uuid: Self.uuidString(did), name: name)
            displays.append(d)
            let ov = override(d.uuid)
            if ov == "off" {
                d.backend = .off
                log.info("Detected display: '\(name, privacy: .public)' [external] -> off (override)")
                continue
            }
            if ov == "software" {
                d.backend = .software
                applySavedSoftwareLevel(d)
                log.info("Detected display: '\(name, privacy: .public)' [external] -> software (override)")
                continue
            }
            ddc.connectAndProbeBrightness(displayName: name) { [weak self] service, reading in
                guard let self, self.isEnabled, gen == self.generation, self.displays.contains(where: { $0 === d }) else {
                    if let service { self?.ddc.release(service) }
                    return
                }
                if let service, let reading {
                    d.backend = .ddc
                    d.ddc = service
                    if let saved = self.savedLevel(d.uuid) {
                        d.level = saved
                        self.ddc.setBrightness(service, level: saved)
                    } else if reading.max > 0 {
                        d.level = Double(reading.current) / Double(reading.max)
                    }
                    self.log.info("Detected display: '\(name, privacy: .public)' [external] -> ddc (VCP 0x10 = \(reading.current)/\(reading.max))")
                } else {
                    d.backend = .software
                    self.applySavedSoftwareLevel(d)
                    let why = ov == "ddc" ? " (DDC override requested but display did not answer)" : ""
                    self.log.info("Detected display: '\(name, privacy: .public)' [external] -> software (no DDC brightness reply)\(why, privacy: .public)")
                }
            }
        }
    }

    private func applySavedSoftwareLevel(_ d: ExternalDisplay) {
        let level = savedLevel(d.uuid) ?? 1.0
        d.level = level
        if level < 0.999 {
            if !gamma.apply(d.id, level: level) {
                log.error("Software dimming unavailable for '\(d.name, privacy: .public)'")
            }
        }
    }

    private static func screenName(for id: CGDirectDisplayID) -> String? {
        for s in NSScreen.screens {
            if let n = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber, n.uint32Value == id {
                return s.localizedName
            }
        }
        return nil
    }

    private static let reconfigureCallback: CGDisplayReconfigurationCallBack = { _, flags, userInfo in
        guard let userInfo else { return }
        if flags.contains(.beginConfigurationFlag) { return }
        let me = Unmanaged<BrightnessFeature>.fromOpaque(userInfo).takeUnretainedValue()
        DispatchQueue.main.async { me.scheduleRedetect(delay: 1.0) }
    }

    private func scheduleRedetect(delay: Double) {
        guard isEnabled else { return }
        reconfigPending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isEnabled else { return }
            self.log.info("Display configuration changed; re-detecting displays")
            self.detectDisplays()
        }
        reconfigPending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // MARK: - Keys

    private func installKeyTap() {
        if keys.start() {
            retryTimer?.invalidate()
            retryTimer = nil
            log.info("Brightness key tap active")
        } else {
            log.warning("Brightness key tap could not start; Accessibility permission missing. Retrying.")
            guard retryTimer == nil else { return }
            retryTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
                guard let self, self.isEnabled else { return }
                if self.keys.start() {
                    self.retryTimer?.invalidate()
                    self.retryTimer = nil
                    self.log.info("Brightness key tap active (permission granted)")
                }
            }
        }
    }

    private func displayUnderPointer() -> (builtin: Bool, display: ExternalDisplay?) {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }),
              let n = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return (true, nil)
        }
        let did = n.uint32Value
        if CGDisplayIsBuiltin(did) != 0 { return (true, nil) }
        return (false, displays.first { $0.id == did })
    }

    /// Returns true if the key was handled and should be consumed.
    private func handleKey(_ action: BrightnessKeyTap.Action) -> Bool {
        guard isEnabled else { return false }
        let (builtin, under) = displayUnderPointer()
        if builtin { return false }
        var targets: [ExternalDisplay] = []
        if controlAll {
            targets = displays.filter { $0.backend != .off }
        } else if let under, under.backend != .off {
            targets = [under]
        }
        guard !targets.isEmpty else { return false }
        let delta: Double
        switch action {
        case .up(let fine): delta = fine ? fineStep : step
        case .down(let fine): delta = fine ? -fineStep : -step
        }
        var shown: ExternalDisplay?
        for d in targets {
            setLevel(d, d.level + delta, persist: true)
            if shown == nil { shown = d }
        }
        if showHUD, let s = shown { hud.showBrightness(level: s.level) }
        return true
    }

    private func setLevel(_ d: ExternalDisplay, _ level: Double, persist: Bool) {
        d.level = max(0, min(1, level))
        switch d.backend {
        case .ddc:
            if let s = d.ddc { ddc.setBrightness(s, level: d.level) }
        case .software:
            if !gamma.apply(d.id, level: d.level) {
                log.error("Software dimming failed for '\(d.name, privacy: .public)'")
            }
        case .off:
            break
        }
        if persist { saveLevel(d) }
    }

    // MARK: - Menu

    func menuItems() -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        if displays.isEmpty {
            let none = NSMenuItem(title: "  No external displays", action: nil, keyEquivalent: "")
            none.isEnabled = false
            items.append(none)
            return items
        }
        for (i, d) in displays.enumerated() {
            let label = NSMenuItem(title: "  \(d.name) (\(d.backend.label))", action: nil, keyEquivalent: "")
            label.isEnabled = false
            items.append(label)
            if d.backend == .off { continue }

            let container = NSView(frame: NSRect(x: 0, y: 0, width: 230, height: 28))
            let slider = NSSlider(value: d.level, minValue: 0, maxValue: 1, target: self, action: #selector(sliderChanged(_:)))
            slider.frame = NSRect(x: 20, y: 4, width: 158, height: 20)
            slider.isContinuous = true
            slider.tag = i
            container.addSubview(slider)
            let pct = NSTextField(labelWithString: "\(Int((d.level * 100).rounded()))%")
            pct.frame = NSRect(x: 182, y: 6, width: 38, height: 16)
            pct.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            pct.alignment = .right
            pct.textColor = .secondaryLabelColor
            pct.tag = 1000 + i
            container.addSubview(pct)
            let item = NSMenuItem()
            item.view = container
            items.append(item)
        }
        return items
    }

    @objc private func sliderChanged(_ sender: NSSlider) {
        guard displays.indices.contains(sender.tag) else { return }
        let d = displays[sender.tag]
        setLevel(d, sender.doubleValue, persist: true)
        if let label = sender.superview?.viewWithTag(1000 + sender.tag) as? NSTextField {
            label.stringValue = "\(Int((d.level * 100).rounded()))%"
        }
    }

    // MARK: - Diagnostic

    /// Briefly dims the first software-controlled external display to 80%, then restores its prior level.
    private func runDimmingTest() {
        guard let d = displays.first(where: { $0.backend == .software }) else {
            log.info("Dimming test: no software-controlled external display")
            return
        }
        let prior = d.level
        let before = gamma.meanRed(d.id) ?? -1
        setLevel(d, 0.8, persist: false)
        let during = gamma.meanRed(d.id) ?? -1
        log.info("Dimming test: '\(d.name, privacy: .public)' prior level=\(prior) mean red before=\(before) at 80%=\(during)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            guard let self else { return }
            self.setLevel(d, prior, persist: false)
            let after = self.gamma.meanRed(d.id) ?? -1
            self.log.info("Dimming test: restored level=\(d.level) mean red after=\(after)")
        }
    }
}
