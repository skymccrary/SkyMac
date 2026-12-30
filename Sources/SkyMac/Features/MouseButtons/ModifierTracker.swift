import CoreGraphics

/// Tracks which modifier keys are physically held, counting left and right sides separately,
/// from flagsChanged events seen by the event tap. All methods are called on the main thread.
final class ModifierTracker {
    // Device-dependent flag bits (NX_DEVICE*KEYMASK).
    static let lCtrl: UInt64 = 0x0000_0001
    static let lShift: UInt64 = 0x0000_0002
    static let rShift: UInt64 = 0x0000_0004
    static let lCmd: UInt64 = 0x0000_0008
    static let rCmd: UInt64 = 0x0000_0010
    static let lOpt: UInt64 = 0x0000_0020
    static let rOpt: UInt64 = 0x0000_0040
    static let rCtrl: UInt64 = 0x0000_2000

    /// keycode -> device-dependent bit
    static let modifierKeys: [Int64: UInt64] = [
        56: lShift, 60: rShift,
        59: lCtrl, 62: rCtrl,
        58: lOpt, 61: rOpt,
        55: lCmd, 54: rCmd,
    ]

    private(set) var heldBits: UInt64 = 0

    /// Updates state from a flagsChanged event.
    func handleFlagsChanged(keyCode: Int64, flags: CGEventFlags) {
        guard let bit = Self.modifierKeys[keyCode] else { return }
        if flags.rawValue & bit != 0 {
            heldBits |= bit
        } else {
            heldBits &= ~bit
        }
    }

    func reset() {
        heldBits = 0
    }

    /// Modifier flags for the keys currently held, with device-independent and device-dependent bits.
    var heldFlags: CGEventFlags {
        var raw: UInt64 = heldBits
        if heldBits & (Self.lShift | Self.rShift) != 0 { raw |= CGEventFlags.maskShift.rawValue }
        if heldBits & (Self.lCtrl | Self.rCtrl) != 0 { raw |= CGEventFlags.maskControl.rawValue }
        if heldBits & (Self.lOpt | Self.rOpt) != 0 { raw |= CGEventFlags.maskAlternate.rawValue }
        if heldBits & (Self.lCmd | Self.rCmd) != 0 { raw |= CGEventFlags.maskCommand.rawValue }
        return CGEventFlags(rawValue: raw)
    }

    /// Clears tracked modifiers that the HID system no longer reports as held,
    /// for example keys released while the tap was disabled.
    func reconcileWithSystem() {
        let sys = CGEventSource.flagsState(.hidSystemState)
        if !sys.contains(.maskShift) { heldBits &= ~(Self.lShift | Self.rShift) }
        if !sys.contains(.maskControl) { heldBits &= ~(Self.lCtrl | Self.rCtrl) }
        if !sys.contains(.maskAlternate) { heldBits &= ~(Self.lOpt | Self.rOpt) }
        if !sys.contains(.maskCommand) { heldBits &= ~(Self.lCmd | Self.rCmd) }
    }
}
