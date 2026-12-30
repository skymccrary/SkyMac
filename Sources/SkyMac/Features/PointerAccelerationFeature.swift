import AppKit
import Foundation
import OSLog

/// Turns off macOS pointer acceleration for mice only, and restores the previous
/// value when disabled or on quit. Re-applies when a mouse connects and after wake.
///
/// Settings (features.pointerAcceleration.settings):
///   speed (number, optional): linear acceleration value to use instead of -1 (off).
/// Per-device overrides use devices."<vendorID>:<productID>".speed.
final class PointerAccelerationFeature: Feature {
    let id = "pointerAcceleration"
    let displayName = "Pointer Acceleration Off"
    var isEnabled = false
    let enabledByDefault = true

    private let log = Logger(subsystem: "io.github.skymac.SkyMac", category: "acceleration")
    private let hid = HIDAcceleration()
    private var originals: [String: Double] = [:]
    private var notifyPort: IONotificationPortRef?
    private var addedIterator: io_iterator_t = 0
    private var removedIterator: io_iterator_t = 0
    private var wakeObserver: NSObjectProtocol?
    private var pendingReapply: DispatchWorkItem?

    func start() {
        guard hid.isAvailable else {
            log.error("HID event system client unavailable; pointer acceleration not changed")
            return
        }
        apply(reason: "start")
        watchDevices()
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.scheduleReapply(reason: "wake", delay: 1.5)
        }
    }

    func stop() {
        pendingReapply?.cancel()
        pendingReapply = nil
        unwatchDevices()
        if let o = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(o)
            wakeObserver = nil
        }
        restoreAll()
    }

    func configDidReload() {
        guard isEnabled else { return }
        apply(reason: "reload")
    }

    // MARK: - Apply / restore

    private func targetValue(for key: String) -> Double {
        let fc = ConfigStore.shared.featureConfig(id)
        if let dev = fc.devices[key], case .number(let s) = dev["speed"], s > 0 { return s }
        if case .number(let s) = fc.settings["speed"], s > 0 { return s }
        return HIDAcceleration.disabledValue
    }

    private func apply(reason: String) {
        let services = hid.mouseServices()
        if services.isEmpty {
            log.info("No mouse services found (\(reason, privacy: .public))")
        }
        for m in services {
            let before = m.acceleration
            if let b = before, b != HIDAcceleration.disabledValue, originals[m.key] == nil {
                originals[m.key] = b
            }
            let target = targetValue(for: m.key)
            let ok = hid.setAcceleration(target, on: m.service)
            let after = hid.mouseServices().first(where: { $0.key == m.key })?.acceleration
            log.info("Mouse '\(m.name, privacy: .public)' [\(m.key, privacy: .public)] acceleration before=\(before.map { String($0) } ?? "-", privacy: .public) target=\(target) setOK=\(ok) after=\(after.map { String($0) } ?? "-", privacy: .public) (\(reason, privacy: .public))")
        }
    }

    private func restoreAll() {
        for m in hid.mouseServices() {
            guard let original = originals[m.key] else { continue }
            let ok = hid.setAcceleration(original, on: m.service)
            log.info("Restored acceleration \(original) for '\(m.name, privacy: .public)' ok=\(ok)")
        }
        originals.removeAll()
    }

    private func scheduleReapply(reason: String, delay: Double) {
        pendingReapply?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isEnabled else { return }
            self.apply(reason: reason)
        }
        pendingReapply = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // MARK: - Device notifications

    private func watchDevices() {
        guard notifyPort == nil, let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        notifyPort = port
        IONotificationPortSetDispatchQueue(port, DispatchQueue.main)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        let cb: IOServiceMatchingCallback = { context, iterator in
            var any = false
            var item = IOIteratorNext(iterator)
            while item != 0 {
                any = true
                IOObjectRelease(item)
                item = IOIteratorNext(iterator)
            }
            guard any, let context else { return }
            let me = Unmanaged<PointerAccelerationFeature>.fromOpaque(context).takeUnretainedValue()
            me.scheduleReapply(reason: "device change", delay: 1.0)
        }
        IOServiceAddMatchingNotification(port, kIOMatchedNotification, IOServiceMatching("IOHIDDevice"), cb, ctx, &addedIterator)
        drain(addedIterator)
        IOServiceAddMatchingNotification(port, kIOTerminatedNotification, IOServiceMatching("IOHIDDevice"), cb, ctx, &removedIterator)
        drain(removedIterator)
    }

    private func drain(_ iterator: io_iterator_t) {
        var item = IOIteratorNext(iterator)
        while item != 0 {
            IOObjectRelease(item)
            item = IOIteratorNext(iterator)
        }
    }

    private func unwatchDevices() {
        if addedIterator != 0 { IOObjectRelease(addedIterator); addedIterator = 0 }
        if removedIterator != 0 { IOObjectRelease(removedIterator); removedIterator = 0 }
        if let p = notifyPort { IONotificationPortDestroy(p); notifyPort = nil }
    }
}
