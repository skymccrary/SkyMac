import AppKit
import CoreAudio
import Foundation
import OSLog

/// Controls output volume for the current default audio device, automatically picking:
/// 1. Native CoreAudio volume (macOS handles it directly; keys are not intercepted),
/// 2. DDC/CI hardware volume (VCP 0x62) for external displays that support it, or
/// 3. Software attenuation via a Core Audio process tap for outputs with neither.
final class VolumeFeature: NSObject, Feature, PermissionReporting {
    var requiredPermissions: [Permission] { [.accessibility, .systemAudioRecording] }

    /// Volume already shows its own permission notes in its menu items.
    func permissionNote() -> String? { nil }

    enum Backend: String {
        case native
        case ddc
        case software

        var label: String {
            switch self {
            case .native: return "Native"
            case .ddc: return "DDC"
            case .software: return "Software"
            }
        }
    }

    let id = "volume"
    let enabledByDefault = true
    let displayName = "Volume"
    var isEnabled = false

    private let log = Logger(subsystem: "io.github.skymac.SkyMac", category: "volume")
    private let ddc = DDCClient()
    private let tap = SoftwareVolumeTap()
    private let keys = MediaKeyTap()
    private let hud = VolumeHUD()

    private var currentDevice: AudioOutputDevice?
    private var currentBackend: Backend = .native
    private var level: Double = 1.0
    private var muted = false
    private var statusNote: String?

    private var step: Double = 1.0 / 16.0
    private var fineStep: Double = 1.0 / 64.0
    private var showHUD = true

    private var defaultDeviceListenerBlock: AudioObjectPropertyListenerBlock?
    private var sampleRateListenerBlock: AudioObjectPropertyListenerBlock?
    private var watchedSampleRateDeviceID: AudioDeviceID = AudioDeviceID(kAudioObjectUnknown)
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var isSleeping = false

    // Weak reference to live slider label while menu is open.
    private weak var liveSliderLabel: NSTextField?

    override init() {
        super.init()
        keys.shouldIntercept = { [weak self] in
            guard let self, self.isEnabled else { return false }
            switch self.currentBackend {
            case .native: return false
            case .ddc: return true
            case .software: return self.tap.state == .running
            }
        }
        keys.onAction = { [weak self] action in
            self?.handleMediaKey(action)
        }
        keys.onTrustChanged = { [weak self] trusted in
            self?.log.info("Accessibility permission changed: \(trusted)")
        }
    }

    // MARK: - Feature Lifecycle

    func start() {
        readSettings()
        logAllDeviceBackends()
        installListeners()
        keys.start(promptIfNeeded: true)
        activateForCurrentDefaultDevice()
    }

    func stop() {
        removeListeners()
        keys.stop()
        tap.stop()
        ddc.disconnect()
        statusNote = nil
        log.info("Volume feature stopped")
    }

    func configDidReload() {
        readSettings()
        if isEnabled {
            activateForCurrentDefaultDevice()
        }
    }

    // MARK: - Menu

    func menuItems() -> [NSMenuItem] {
        var items: [NSMenuItem] = []

        let deviceTitle: String
        if let dev = currentDevice {
            deviceTitle = "  \(dev.name) (\(currentBackend.label))"
        } else {
            deviceTitle = "  No output device"
        }
        let info = NSMenuItem(title: deviceTitle, action: nil, keyEquivalent: "")
        info.isEnabled = false
        items.append(info)

        if Permission.simulateMissing && statusNote == nil && currentBackend == .software {
            let noteItem = NSMenuItem(title: "  Needs System Audio Recording… (Audio Passes Through)", action: #selector(openAudioRecordingSettings), keyEquivalent: "")
            noteItem.target = self
            items.append(noteItem)
        }

        if let note = statusNote {
            let noteItem = NSMenuItem(title: "  \(note)", action: #selector(openAudioRecordingSettings), keyEquivalent: "")
            noteItem.target = self
            items.append(noteItem)
        }

        if currentBackend != .native && (!keys.isTrusted || Permission.simulateMissing) {
            let ax = NSMenuItem(title: "  Needs Accessibility…", action: #selector(openAccessibilitySettings), keyEquivalent: "")
            ax.target = self
            items.append(ax)
        }

        if currentBackend == .ddc || (currentBackend == .software && tap.state == .running) {
            items.append(makeSliderMenuItem())

            let muteItem = NSMenuItem(title: "  Mute", action: #selector(toggleMuteFromMenu), keyEquivalent: "")
            muteItem.target = self
            muteItem.state = muted ? .on : .off
            items.append(muteItem)
        }

        return items
    }

    private func makeSliderMenuItem() -> NSMenuItem {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 230, height: 28))

        let slider = NSSlider(value: level, minValue: 0.0, maxValue: 1.0, target: self, action: #selector(sliderChanged(_:)))
        slider.frame = NSRect(x: 20, y: 4, width: 158, height: 20)
        slider.isContinuous = true
        container.addSubview(slider)

        let label = NSTextField(labelWithString: muted ? "Mute" : "\(Int((level * 100).rounded()))%")
        label.frame = NSRect(x: 182, y: 6, width: 38, height: 16)
        label.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        label.alignment = .right
        label.textColor = .secondaryLabelColor
        container.addSubview(label)
        liveSliderLabel = label

        let item = NSMenuItem()
        item.view = container
        return item
    }

    @objc private func sliderChanged(_ sender: NSSlider) {
        muted = false
        setLevel(sender.doubleValue, showFeedback: false)
        liveSliderLabel?.stringValue = "\(Int((level * 100).rounded()))%"
    }

    @objc private func toggleMuteFromMenu() {
        toggleMute(showFeedback: false)
    }

    @objc private func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openAudioRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
        // Also retry starting the tap in case the user just granted permission.
        activateForCurrentDefaultDevice()
    }

    // MARK: - Device & Backend Selection

    private func activateForCurrentDefaultDevice() {
        guard !isSleeping else { return }

        tap.stop()
        ddc.disconnect()
        removeSampleRateListener()
        statusNote = nil

        guard let dev = AudioDeviceHelper.defaultOutputDevice() else {
            currentDevice = nil
            currentBackend = .native
            log.info("No default audio output device")
            return
        }

        currentDevice = dev
        let override = configuredBackendOverride(for: dev.uid)
        let (backend, ddcReading) = resolveBackend(for: dev, override: override)
        currentBackend = backend

        log.info("Active output '\(dev.name, privacy: .public)' [\(dev.transportLabel, privacy: .public), uid=\(dev.uid, privacy: .public)] -> backend=\(backend.rawValue, privacy: .public) (override=\(override ?? "auto", privacy: .public))")

        switch backend {
        case .native:
            break

        case .ddc:
            let saved = loadDeviceState(uid: dev.uid)
            if let savedLevel = saved.level {
                level = savedLevel
                muted = saved.muted
            } else if let reading = ddcReading, reading.max > 0 {
                level = Double(reading.current) / Double(reading.max)
                muted = false
                saveDeviceState(uid: dev.uid)
            } else {
                level = 0.5
                muted = false
            }
            ddc.setVolume(muted ? 0.0 : level)

        case .software:
            let saved = loadDeviceState(uid: dev.uid)
            level = saved.level ?? 1.0
            muted = saved.muted
            let result = tap.start(targetDevice: dev, level: level, muted: muted)
            if case .failed(let reason) = result {
                statusNote = "Needs System Audio Recording… (Audio Passes Through)"
                log.warning("Software tap failed for '\(dev.name, privacy: .public)': \(reason, privacy: .public). Running in passthrough.")
            } else {
                installSampleRateListener(for: dev.id)
            }
        }
    }

    private func resolveBackend(for dev: AudioOutputDevice, override: String?) -> (Backend, DDCClient.VCPReading?) {
        switch override {
        case "native":
            return (.native, nil)
        case "software":
            return (.software, nil)
        case "ddc":
            let reading = ddc.connectAndProbeVolume(for: dev)
            if reading != nil {
                return (.ddc, reading)
            }
            log.warning("DDC override requested for '\(dev.name, privacy: .public)' but VCP 0x62 failed; falling back to software")
            return (.software, nil)
        default:
            if dev.hasSettableVolume {
                return (.native, nil)
            }
            if dev.isExternalDisplayTransport, let reading = ddc.connectAndProbeVolume(for: dev) {
                return (.ddc, reading)
            }
            return (.software, nil)
        }
    }

    /// Logs detected backends for all current output devices (for diagnostics).
    private func logAllDeviceBackends() {
        let probeDDC = DDCClient()
        let devices = AudioDeviceHelper.allOutputDevices()
        for dev in devices {
            let override = configuredBackendOverride(for: dev.uid)
            let chosen: String
            if let ov = override, ov != "auto" {
                chosen = "\(ov) (override)"
            } else if dev.hasSettableVolume {
                chosen = "native"
            } else if dev.isExternalDisplayTransport, let r = probeDDC.connectAndProbeVolume(for: dev) {
                chosen = "ddc (VCP 0x62=\(r.current)/\(r.max))"
                probeDDC.disconnect()
            } else {
                chosen = "software"
            }
            log.info("Detected output: '\(dev.name, privacy: .public)' [\(dev.transportLabel, privacy: .public), settable=\(dev.hasSettableVolume)] -> \(chosen, privacy: .public)")
        }
    }

    // MARK: - Volume Control

    private func handleMediaKey(_ action: MediaKeyTap.Action) {
        switch action {
        case .volumeUp(let fine):
            muted = false
            setLevel(level + (fine ? fineStep : step), showFeedback: true)
        case .volumeDown(let fine):
            muted = false
            setLevel(level - (fine ? fineStep : step), showFeedback: true)
        case .mute:
            toggleMute(showFeedback: true)
        }
    }

    private func setLevel(_ newLevel: Double, showFeedback: Bool) {
        level = max(0.0, min(1.0, newLevel))
        applyCurrentVolume()
        if let uid = currentDevice?.uid {
            saveDeviceState(uid: uid)
        }
        if showFeedback && showHUD {
            hud.show(level: level, muted: muted)
        }
    }

    private func toggleMute(showFeedback: Bool) {
        muted.toggle()
        applyCurrentVolume()
        if let uid = currentDevice?.uid {
            saveDeviceState(uid: uid)
        }
        if showFeedback && showHUD {
            hud.show(level: level, muted: muted)
        }
    }

    private func applyCurrentVolume() {
        switch currentBackend {
        case .native:
            break
        case .ddc:
            ddc.setVolume(muted ? 0.0 : level)
        case .software:
            tap.setVolume(level: level, muted: muted)
        }
    }

    // MARK: - Config

    private func readSettings() {
        let fc = ConfigStore.shared.featureConfig(id)
        if case .number(let s) = fc.settings["step"], s > 0, s <= 0.5 {
            step = s
        } else {
            step = 1.0 / 16.0
        }
        if case .number(let fs) = fc.settings["fineStep"], fs > 0, fs <= 0.25 {
            fineStep = fs
        } else {
            fineStep = 1.0 / 64.0
        }
        if case .bool(let h) = fc.settings["showHUD"] {
            showHUD = h
        } else {
            showHUD = true
        }
    }

    private func configuredBackendOverride(for uid: String) -> String? {
        let fc = ConfigStore.shared.featureConfig(id)
        if case .string(let s) = fc.devices[uid]?["backend"] {
            let v = s.lowercased()
            if v == "native" || v == "ddc" || v == "software" { return v }
        }
        return nil
    }

    private func loadDeviceState(uid: String) -> (level: Double?, muted: Bool) {
        let fc = ConfigStore.shared.featureConfig(id)
        guard let devCfg = fc.devices[uid] else { return (nil, false) }
        var lvl: Double?
        if case .number(let n) = devCfg["level"] {
            lvl = max(0.0, min(1.0, n))
        }
        var isMuted = false
        if case .bool(let m) = devCfg["muted"] {
            isMuted = m
        }
        return (lvl, isMuted)
    }

    private func saveDeviceState(uid: String) {
        var fc = ConfigStore.shared.featureConfig(id)
        var devCfg = fc.devices[uid] ?? [:]
        devCfg["level"] = .number((level * 1000).rounded() / 1000)
        devCfg["muted"] = .bool(muted)
        if devCfg["backend"] == nil {
            devCfg["backend"] = .string("auto")
        }
        fc.devices[uid] = devCfg
        ConfigStore.shared.setFeatureConfig(id, fc)
    }

    // MARK: - System Listeners

    private func installListeners() {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async {
                self?.activateForCurrentDefaultDevice()
            }
        }
        defaultDeviceListenerBlock = block
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, DispatchQueue.main, block)

        let nc = NSWorkspace.shared.notificationCenter
        sleepObserver = nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.isSleeping = true
            self.tap.stop()
            self.ddc.disconnect()
            self.log.info("Stopped volume backends for sleep")
        }
        wakeObserver = nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.isSleeping = false
            self.keys.reenable()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                guard let self, self.isEnabled, !self.isSleeping else { return }
                self.activateForCurrentDefaultDevice()
            }
        }
    }

    private func removeListeners() {
        if let block = defaultDeviceListenerBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, DispatchQueue.main, block)
            defaultDeviceListenerBlock = nil
        }
        removeSampleRateListener()
        let nc = NSWorkspace.shared.notificationCenter
        if let o = sleepObserver { nc.removeObserver(o); sleepObserver = nil }
        if let o = wakeObserver { nc.removeObserver(o); wakeObserver = nil }
    }

    private func installSampleRateListener(for deviceID: AudioDeviceID) {
        removeSampleRateListener()
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async {
                guard let self, self.isEnabled, self.currentBackend == .software else { return }
                self.log.info("Sample rate changed; restarting software tap")
                self.activateForCurrentDefaultDevice()
            }
        }
        sampleRateListenerBlock = block
        watchedSampleRateDeviceID = deviceID
        AudioObjectAddPropertyListenerBlock(deviceID, &addr, DispatchQueue.main, block)
    }

    private func removeSampleRateListener() {
        if let block = sampleRateListenerBlock, watchedSampleRateDeviceID != kAudioObjectUnknown {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyNominalSampleRate,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(watchedSampleRateDeviceID, &addr, DispatchQueue.main, block)
        }
        sampleRateListenerBlock = nil
        watchedSampleRateDeviceID = AudioDeviceID(kAudioObjectUnknown)
    }
}
