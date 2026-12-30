import Foundation
import IOKit
import IOKit.hid

/// Finds mice that also expose a keyboard interface (MMO mice whose side buttons send key presses)
/// and, when Input Monitoring is granted, listens to that interface so key presses can be
/// attributed to the mouse.
final class MouseKeyboardDevices {
    struct Device: Equatable {
        let vendorID: Int
        let productID: Int
        let name: String
        var key: String { "\(vendorID):\(productID)" }
    }

    private var manager: IOHIDManager?
    private(set) var devices: [Device] = []
    private(set) var listening = false
    var onChange: (() -> Void)?

    /// Key usages recently seen pressed on a mouse keyboard interface, with mach timestamps.
    private var recent: [(usage: UInt32, time: UInt64)] = []
    /// Pending remaps: original usage -> replacement keycode.
    private var pendingRemap: [(usage: UInt32, keyCode: Int64, time: UInt64)] = []
    private let capacity = 16

    /// Remap tables keyed by "vendorID:productID": keyboard usage -> macOS keycode.
    var remap: [String: [UInt32: Int64]] = [:]

    func start(listen: Bool) {
        stop()
        let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(m, nil)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        let cb: IOHIDDeviceCallback = { context, _, _, _ in
            guard let context else { return }
            Unmanaged<MouseKeyboardDevices>.fromOpaque(context).takeUnretainedValue().refresh()
        }
        IOHIDManagerRegisterDeviceMatchingCallback(m, cb, ctx)
        IOHIDManagerRegisterDeviceRemovalCallback(m, cb, ctx)
        if listen {
            let vcb: IOHIDValueCallback = { context, _, sender, value in
                guard let context, let sender else { return }
                let me = Unmanaged<MouseKeyboardDevices>.fromOpaque(context).takeUnretainedValue()
                let device = Unmanaged<IOHIDDevice>.fromOpaque(sender).takeUnretainedValue()
                me.handleValue(value, from: device)
            }
            IOHIDManagerRegisterInputValueCallback(m, vcb, ctx)
        }
        IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        manager = m
        listening = listen
        refresh()
    }

    func stop() {
        guard let m = manager else { return }
        IOHIDManagerUnscheduleFromRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        manager = nil
        listening = false
        devices = []
        recent.removeAll()
        pendingRemap.removeAll()
    }

    private func refresh() {
        guard let m = manager, let set = IOHIDManagerCopyDevices(m) as? Set<IOHIDDevice> else { return }
        struct Info { var mouse = false; var keyboard = false; var name = ""; var transport = "" }
        var byID: [String: Info] = [:]
        for d in set {
            let vendor = (IOHIDDeviceGetProperty(d, kIOHIDVendorIDKey as CFString) as? Int) ?? 0
            let product = (IOHIDDeviceGetProperty(d, kIOHIDProductIDKey as CFString) as? Int) ?? 0
            let page = (IOHIDDeviceGetProperty(d, kIOHIDPrimaryUsagePageKey as CFString) as? Int) ?? 0
            let usage = (IOHIDDeviceGetProperty(d, kIOHIDPrimaryUsageKey as CFString) as? Int) ?? 0
            let key = "\(vendor):\(product)"
            var info = byID[key] ?? Info()
            info.name = (IOHIDDeviceGetProperty(d, kIOHIDProductKey as CFString) as? String) ?? info.name
            info.transport = (IOHIDDeviceGetProperty(d, kIOHIDTransportKey as CFString) as? String) ?? info.transport
            if page == kHIDPage_GenericDesktop && (usage == kHIDUsage_GD_Mouse || usage == kHIDUsage_GD_Pointer) { info.mouse = true }
            if page == kHIDPage_GenericDesktop && usage == kHIDUsage_GD_Keyboard { info.keyboard = true }
            byID[key] = info
            if vendor == 0 { byID[key]?.transport = "FIFO" } // built-in or virtual devices
        }
        var found: [Device] = []
        for (key, info) in byID where info.mouse && info.keyboard && info.transport != "FIFO" && info.transport != "SPI" {
            let parts = key.split(separator: ":").compactMap { Int($0) }
            if parts.count == 2 { found.append(Device(vendorID: parts[0], productID: parts[1], name: info.name)) }
        }
        let sorted = found.sorted { $0.key < $1.key }
        if sorted != devices {
            devices = sorted
            onChange?()
        }
    }

    private func deviceKey(_ d: IOHIDDevice) -> String {
        let vendor = (IOHIDDeviceGetProperty(d, kIOHIDVendorIDKey as CFString) as? Int) ?? 0
        let product = (IOHIDDeviceGetProperty(d, kIOHIDProductIDKey as CFString) as? Int) ?? 0
        return "\(vendor):\(product)"
    }

    private func handleValue(_ value: IOHIDValue, from device: IOHIDDevice) {
        let element = IOHIDValueGetElement(value)
        guard IOHIDElementGetUsagePage(element) == UInt32(kHIDPage_KeyboardOrKeypad) else { return }
        let usage = IOHIDElementGetUsage(element)
        guard usage >= 4 && usage < 0xE0 else { return }
        guard IOHIDValueGetIntegerValue(value) != 0 else { return }
        let key = deviceKey(device)
        guard devices.contains(where: { $0.key == key }) else { return }
        let now = mach_absolute_time()
        recent.append((usage, now))
        if recent.count > capacity { recent.removeFirst(recent.count - capacity) }
        if let target = remap[key]?[usage] {
            pendingRemap.append((usage, target, now))
            if pendingRemap.count > capacity { pendingRemap.removeFirst() }
        }
    }

    /// True if a press with this keyboard usage was seen from a mouse keyboard interface recently. Consumes it.
    func consumeRecentMouseKey(usage: UInt32, now: UInt64, windowTicks: UInt64) -> Bool {
        guard let idx = recent.firstIndex(where: { $0.usage == usage && now >= $0.time && now - $0.time <= windowTicks }) else { return false }
        recent.remove(at: idx)
        return true
    }

    /// Replacement keycode for a recent mouse key press with this usage, if a remap is pending. Consumes it.
    func consumeRemap(usage: UInt32, now: UInt64, windowTicks: UInt64) -> Int64? {
        guard let idx = pendingRemap.firstIndex(where: { $0.usage == usage && now >= $0.time && now - $0.time <= windowTicks }) else { return nil }
        return pendingRemap.remove(at: idx).keyCode
    }
}
