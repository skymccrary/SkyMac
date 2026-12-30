import AppKit
import ApplicationServices
import Foundation
import OSLog

/// Intercepts hardware volume media keys (up, down, mute) via CGEventTap
/// only when `shouldIntercept()` returns true.
final class MediaKeyTap {
    enum Action {
        case volumeUp(fine: Bool)
        case volumeDown(fine: Bool)
        case mute
    }

    private let log = Logger(subsystem: "io.github.skymac.SkyMac", category: "keys")
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var trustTimer: Timer?
    private var promptedOnce = false

    var shouldIntercept: () -> Bool = { false }
    var onAction: (Action) -> Void = { _ in }
    var onTrustChanged: (Bool) -> Void = { _ in }

    var isTrusted: Bool {
        AXIsProcessTrusted()
    }

    var isActive: Bool {
        eventTap != nil
    }

    deinit {
        stop()
    }

    func start(promptIfNeeded: Bool) {
        stop()
        if AXIsProcessTrusted() {
            installTap()
        } else {
            if promptIfNeeded && !promptedOnce {
                promptedOnce = true
                let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(opts)
            }
            log.info("Accessibility not yet granted; polling for permission")
            startTrustPolling()
        }
    }

    func reenable() {
        if let t = eventTap { CGEvent.tapEnable(tap: t, enable: true) }
    }

    func stop() {
        trustTimer?.invalidate()
        trustTimer = nil
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let src = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes)
            runLoopSource = nil
        }
        eventTap = nil
    }

    private func startTrustPolling() {
        trustTimer?.invalidate()
        trustTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            if AXIsProcessTrusted() {
                self.trustTimer?.invalidate()
                self.trustTimer = nil
                self.installTap()
                self.onTrustChanged(true)
            }
        }
    }

    private func installTap() {
        // NX_SYSDEFINED = 14
        let mask = CGEventMask(1 << 14)
        let ref = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo -> Unmanaged<CGEvent>? in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let me = Unmanaged<MediaKeyTap>.fromOpaque(userInfo).takeUnretainedValue()
                return me.handleEvent(type: type, event: event)
            },
            userInfo: ref
        ) else {
            log.error("CGEvent.tapCreate failed even though AXIsProcessTrusted returned true")
            startTrustPolling()
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        eventTap = tap
        runLoopSource = source
        log.info("Media key event tap installed")
    }

    private func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        guard let nsEvent = NSEvent(cgEvent: event),
              nsEvent.type == .systemDefined,
              nsEvent.subtype.rawValue == 8 else {
            return Unmanaged.passUnretained(event)
        }

        let data1 = nsEvent.data1
        let keyCode = (data1 & 0xFFFF0000) >> 16
        let keyFlags = data1 & 0x0000FFFF
        let keyState = (keyFlags & 0xFF00) >> 8
        let isRepeat = (keyFlags & 0x1) != 0

        // NX_KEYTYPE_SOUND_UP (0), NX_KEYTYPE_SOUND_DOWN (1), NX_KEYTYPE_MUTE (7)
        guard keyCode == 0 || keyCode == 1 || keyCode == 7 else {
            return Unmanaged.passUnretained(event)
        }

        guard shouldIntercept() else {
            return Unmanaged.passUnretained(event)
        }

        // Consume both key-down (0x0A) and key-up (0x0B) so macOS does not show its blocked HUD.
        if keyState == 0x0A {
            let flags = nsEvent.modifierFlags.intersection([.shift, .option])
            let fine = flags.contains(.shift) && flags.contains(.option)
            let action: Action?
            switch keyCode {
            case 0: action = .volumeUp(fine: fine)
            case 1: action = .volumeDown(fine: fine)
            case 7: action = isRepeat ? nil : .mute
            default: action = nil
            }
            if let action {
                DispatchQueue.main.async { [weak self] in
                    self?.onAction(action)
                }
            }
            return nil
        } else if keyState == 0x0B {
            return nil
        }

        return Unmanaged.passUnretained(event)
    }
}
