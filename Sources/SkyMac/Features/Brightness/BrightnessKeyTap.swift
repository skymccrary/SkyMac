import AppKit
import CoreGraphics

/// Intercepts brightness up/down keys (media-key form) and asks the feature whether to handle them.
final class BrightnessKeyTap {
    enum Action { case up(fine: Bool), down(fine: Bool) }

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    /// Return true to consume the key.
    var shouldHandle: (Action) -> Bool = { _ in false }

    var isActive: Bool { tap != nil }

    @discardableResult
    func start() -> Bool {
        if tap != nil { return true }
        let mask = CGEventMask(1 << 14) // NX_SYSDEFINED
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask, callback: { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            return Unmanaged<BrightnessKeyTap>.fromOpaque(info).takeUnretainedValue().handle(type: type, event: event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        tap = t
        source = src
        return true
    }

    func reenable() {
        if let t = tap { CGEvent.tapEnable(tap: t, enable: true) }
    }

    func stop() {
        if let t = tap { CGEvent.tapEnable(tap: t, enable: false) }
        if let s = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
        tap = nil
        source = nil
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let t = tap { CGEvent.tapEnable(tap: t, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard let ns = NSEvent(cgEvent: event), ns.type == .systemDefined, ns.subtype.rawValue == 8 else {
            return Unmanaged.passUnretained(event)
        }
        let data1 = ns.data1
        let keyCode = (data1 & 0xFFFF0000) >> 16
        let keyFlags = data1 & 0xFFFF
        let keyState = (keyFlags & 0xFF00) >> 8
        // NX_KEYTYPE_BRIGHTNESS_UP = 2, NX_KEYTYPE_BRIGHTNESS_DOWN = 3
        guard keyCode == 2 || keyCode == 3 else { return Unmanaged.passUnretained(event) }
        guard keyState == 0x0A || keyState == 0x0B else { return Unmanaged.passUnretained(event) }

        let mods = ns.modifierFlags.intersection([.shift, .option])
        let fine = mods.contains(.shift) && mods.contains(.option)
        let action: Action = keyCode == 2 ? .up(fine: fine) : .down(fine: fine)
        // Decide on key down and repeat the decision for key up, so pairs stay consistent.
        if keyState == 0x0A {
            let consume = shouldHandle(action)
            lastConsumed = consume
            return consume ? nil : Unmanaged.passUnretained(event)
        }
        return lastConsumed ? nil : Unmanaged.passUnretained(event)
    }

    private var lastConsumed = false
}
