import CoreGraphics
import Foundation

/// Settings snapshot for the modifier tap.
final class ModifierTapSettings {
    var applyToMouseKeys = true
    var applyToClicks = true
    /// Keycodes treated as mouse side-button keys when the source device cannot be identified.
    var mouseKeyCodes: Set<Int64> = ModifierTapSettings.defaultMouseKeyCodes
    /// 1...9, 0, -, =
    static let defaultMouseKeyCodes: Set<Int64> = [18, 19, 20, 21, 23, 22, 26, 28, 25, 29, 27, 24]
}

/// Stamps the modifier keys currently held on any keyboard onto key events that come from a
/// mouse's keyboard interface, and onto mouse clicks, when those events lack them.
final class ModifierTap {
    static let marker: Int64 = 0x536B_794D // events posted by SkyMac

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    let tracker = ModifierTracker()
    var settings = ModifierTapSettings()
    weak var devices: MouseKeyboardDevices?

    /// Mach ticks corresponding to 50 ms.
    private let matchWindow: UInt64
    /// Original usage -> replacement keycode for keys currently held down after a remap.
    private var activeRemap: [Int64: Int64] = [:]
    /// Modifier flags stamped on the mouse-down of each button (left, right, other), reused on its mouse-up.
    private var clickFlags: [CGEventType: CGEventFlags] = [:]

    // Counters for occasional logging, never logged from the callback.
    private(set) var stampedKeys = 0
    private(set) var stampedClicks = 0
    private(set) var attributedToMouse = 0

    var isActive: Bool { tap != nil }

    init() {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        let nanos = 50_000_000.0
        matchWindow = UInt64(nanos * Double(info.denom) / Double(info.numer))
    }

    @discardableResult
    func start() -> Bool {
        if tap != nil { return true }
        var mask: CGEventMask = 0
        for t: CGEventType in [.keyDown, .keyUp, .flagsChanged,
                               .leftMouseDown, .leftMouseUp, .leftMouseDragged,
                               .rightMouseDown, .rightMouseUp, .rightMouseDragged,
                               .otherMouseDown, .otherMouseUp, .otherMouseDragged] {
            mask |= CGEventMask(1 << t.rawValue)
        }
        guard let t = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                return Unmanaged<ModifierTap>.fromOpaque(userInfo).takeUnretainedValue().handle(type: type, event: event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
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
        tracker.reset()
        activeRemap.removeAll()
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let t = tap { CGEvent.tapEnable(tap: t, enable: true) }
            tracker.reconcileWithSystem()
            return Unmanaged.passUnretained(event)
        }
        if event.getIntegerValueField(.eventSourceUserData) == Self.marker {
            return Unmanaged.passUnretained(event)
        }

        switch type {
        case .flagsChanged:
            tracker.handleFlagsChanged(keyCode: event.getIntegerValueField(.keyboardEventKeycode), flags: event.flags)
            return Unmanaged.passUnretained(event)

        case .keyDown, .keyUp:
            let original = event.getIntegerValueField(.keyboardEventKeycode)
            var keyCode = original
            var fromMouse = false
            if let devices, devices.listening, let usage = KeyUsage.usage(forKeyCode: keyCode) {
                let now = mach_absolute_time()
                if type == .keyDown {
                    if let replacement = devices.consumeRemap(usage: usage, now: now, windowTicks: matchWindow) {
                        activeRemap[keyCode] = replacement
                    }
                    fromMouse = devices.consumeRecentMouseKey(usage: usage, now: now, windowTicks: matchWindow)
                } else if activeRemap[keyCode] != nil {
                    fromMouse = true
                }
                if let replacement = activeRemap[keyCode] {
                    event.setIntegerValueField(.keyboardEventKeycode, value: replacement)
                    keyCode = replacement
                    if type == .keyUp { activeRemap.removeValue(forKey: original) }
                }
            }
            guard settings.applyToMouseKeys else { return Unmanaged.passUnretained(event) }
            let candidate = fromMouse || settings.mouseKeyCodes.contains(keyCode)
            if candidate {
                if fromMouse { attributedToMouse += 1 }
                if stamp(event) { stampedKeys += 1 }
            }
            return Unmanaged.passUnretained(event)

        case .leftMouseDown, .leftMouseUp, .leftMouseDragged,
             .rightMouseDown, .rightMouseUp, .rightMouseDragged,
             .otherMouseDown, .otherMouseUp, .otherMouseDragged:
            if settings.applyToClicks {
                switch type {
                case .leftMouseDown, .rightMouseDown, .otherMouseDown:
                    if stamp(event) { stampedClicks += 1 }
                    clickFlags[type] = event.flags
                case .leftMouseUp, .rightMouseUp, .otherMouseUp:
                    let downType: CGEventType = type == .leftMouseUp ? .leftMouseDown : (type == .rightMouseUp ? .rightMouseDown : .otherMouseDown)
                    if stamp(event) { stampedClicks += 1 }
                    // Keep whatever modifiers the matching mouse-down carried.
                    if let down = clickFlags.removeValue(forKey: downType) {
                        let mods: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand]
                        event.flags = event.flags.union(down.intersection(mods))
                    }
                default:
                    if stamp(event) { stampedClicks += 1 }
                }
            }
            return Unmanaged.passUnretained(event)

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    /// Adds held modifier flags that the event is missing. Returns true if flags changed.
    private func stamp(_ event: CGEvent) -> Bool {
        guard tracker.heldBits != 0 else { return false }
        let held = tracker.heldFlags
        guard !held.isEmpty else { return false }
        let before = event.flags
        let after = before.union(held)
        guard after != before else { return false }
        event.flags = after
        return true
    }
}

/// Maps macOS virtual keycodes to HID keyboard usages for the keys MMO side buttons usually send.
enum KeyUsage {
    private static let keyCodeToUsage: [Int64: UInt32] = [
        18: 0x1E, 19: 0x1F, 20: 0x20, 21: 0x21, 23: 0x22, 22: 0x23, 26: 0x24, 28: 0x25, 25: 0x26, 29: 0x27, // 1-9, 0
        27: 0x2D, 24: 0x2E, // - =
        0: 0x04, 11: 0x05, 8: 0x06, 2: 0x07, 14: 0x08, 3: 0x09, 5: 0x0A, 4: 0x0B, 34: 0x0C, 38: 0x0D,
        40: 0x0E, 37: 0x0F, 46: 0x10, 45: 0x11, 31: 0x12, 35: 0x13, 12: 0x14, 15: 0x15, 1: 0x16, 17: 0x17,
        32: 0x18, 9: 0x19, 13: 0x1A, 7: 0x1B, 16: 0x1C, 6: 0x1D,
        33: 0x2F, 30: 0x30, 42: 0x31, 41: 0x33, 39: 0x34, 50: 0x35, 43: 0x36, 47: 0x37, 44: 0x38,
        49: 0x2C, 36: 0x28, 48: 0x2B, 51: 0x2A,
        122: 0x3A, 120: 0x3B, 99: 0x3C, 118: 0x3D, 96: 0x3E, 97: 0x3F, 98: 0x40, 100: 0x41, 101: 0x42, 109: 0x43, 103: 0x44, 111: 0x45,
    ]

    static func usage(forKeyCode keyCode: Int64) -> UInt32? { keyCodeToUsage[keyCode] }

    static func keyCode(forUsage usage: UInt32) -> Int64? {
        keyCodeToUsage.first(where: { $0.value == usage })?.key
    }

    /// Parses a config key name such as "1", "0", "-", "=", "f1", "a" into a keycode.
    static func keyCode(forName name: String) -> Int64? {
        let n = name.lowercased()
        let named: [String: Int64] = [
            "1": 18, "2": 19, "3": 20, "4": 21, "5": 23, "6": 22, "7": 26, "8": 28, "9": 25, "0": 29,
            "-": 27, "=": 24, "space": 49, "return": 36, "tab": 48, "escape": 53,
            "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101, "f10": 109, "f11": 103, "f12": 111,
        ]
        if let k = named[n] { return k }
        if n.count == 1, let scalar = n.unicodeScalars.first {
            let letters: [Unicode.Scalar: Int64] = [
                "a": 0, "b": 11, "c": 8, "d": 2, "e": 14, "f": 3, "g": 5, "h": 4, "i": 34, "j": 38, "k": 40, "l": 37,
                "m": 46, "n": 45, "o": 31, "p": 35, "q": 12, "r": 15, "s": 1, "t": 17, "u": 32, "v": 9, "w": 13, "x": 7, "y": 16, "z": 6,
            ]
            return letters[scalar]
        }
        return nil
    }
}
