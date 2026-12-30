import Foundation
import IOKit
import IOKit.hid

struct MouseDevice: Equatable {
    let vendorID: Int
    let productID: Int
    let name: String

    /// Stable key used in config.json, e.g. "1234:5678".
    var key: String { "\(vendorID):\(productID)" }
}

/// Tracks connected mice (HID usage page Generic Desktop, usage Mouse) with IOHIDManager.
/// Used for logging and per-device settings. Scroll events themselves are classified by
/// their content, because macOS does not tag a scroll event with its source device.
final class MouseDevices {
    private var manager: IOHIDManager?
    private(set) var mice: [MouseDevice] = []
    var onChange: (() -> Void)?

    func start() {
        guard manager == nil else { return }
        let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let match: [String: Any] = [
            kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop,
            kIOHIDDeviceUsageKey: kHIDUsage_GD_Mouse,
        ]
        IOHIDManagerSetDeviceMatching(m, match as CFDictionary)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        let cb: IOHIDDeviceCallback = { context, _, _, _ in
            guard let context else { return }
            Unmanaged<MouseDevices>.fromOpaque(context).takeUnretainedValue().refresh()
        }
        IOHIDManagerRegisterDeviceMatchingCallback(m, cb, ctx)
        IOHIDManagerRegisterDeviceRemovalCallback(m, cb, ctx)
        IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        manager = m
        refresh()
    }

    func stop() {
        guard let m = manager else { return }
        IOHIDManagerUnscheduleFromRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        manager = nil
        mice = []
    }

    private func refresh() {
        guard let m = manager,
              let set = IOHIDManagerCopyDevices(m) as? Set<IOHIDDevice> else {
            mice = []
            onChange?()
            return
        }
        var found: [MouseDevice] = []
        for d in set {
            let vendor = (IOHIDDeviceGetProperty(d, kIOHIDVendorIDKey as CFString) as? Int) ?? 0
            let product = (IOHIDDeviceGetProperty(d, kIOHIDProductIDKey as CFString) as? Int) ?? 0
            let name = (IOHIDDeviceGetProperty(d, kIOHIDProductKey as CFString) as? String) ?? "Mouse"
            let transport = (IOHIDDeviceGetProperty(d, kIOHIDTransportKey as CFString) as? String) ?? ""
            // Built-in devices (such as the internal trackpad) can expose a mouse usage; skip them.
            if transport == "FIFO" || transport == "SPI" { continue }
            let dev = MouseDevice(vendorID: vendor, productID: product, name: name)
            if !found.contains(dev) { found.append(dev) }
        }
        mice = found.sorted { $0.key < $1.key }
        onChange?()
    }
}
