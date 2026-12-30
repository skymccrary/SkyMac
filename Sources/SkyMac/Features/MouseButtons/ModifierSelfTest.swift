private var selfTestSeen: [String] = []
import AppKit
import CoreGraphics
import Foundation
import OSLog

/// Diagnostic self-test, run only when SkyMac is launched with SKYMAC_SELFTEST=1.
/// Posts Shift down, a "1" key from a separate event source without Shift, a left click without Shift,
/// then releases everything, and records with a listen-only tap what the events look like downstream.
enum ModifierSelfTest {
    private static let log = Logger(subsystem: "io.github.skymac.SkyMac", category: "selftest")
        private static var listenTap: CFMachPort?

    static func runIfRequested() {
        guard ProcessInfo.processInfo.environment["SKYMAC_SELFTEST"] == "1" else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { run() }
    }

    private static func run() {
        selfTestSeen = []
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.leftMouseDown.rawValue) | (1 << CGEventType.leftMouseUp.rawValue) | (1 << CGEventType.rightMouseDown.rawValue) | (1 << CGEventType.rightMouseUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
        listenTap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly, eventsOfInterest: mask, callback: { _, type, event, _ in
            let marker = event.getIntegerValueField(.eventSourceUserData)
            if marker == 777001 {
                let key = event.getIntegerValueField(.keyboardEventKeycode)
                let f = event.flags
                selfTestSeen.append("type=\(type.rawValue) key=\(key) shift=\(f.contains(.maskShift)) ctrl=\(f.contains(.maskControl)) opt=\(f.contains(.maskAlternate)) cmd=\(f.contains(.maskCommand)) rawFlags=0x\(String(f.rawValue, radix: 16))")
            }
            return Unmanaged.passUnretained(event)
        }, userInfo: nil)
        guard let listenTap else {
            log.error("Self-test: could not create listen tap")
            return
        }
        let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, listenTap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: listenTap, enable: true)

        // Source that does not inherit the keyboard's modifier state, imitating a separate device.
        let source = CGEventSource(stateID: .privateState)

        func mark(_ e: CGEvent?) -> CGEvent? {
            e?.setIntegerValueField(.eventSourceUserData, value: 777001)
            return e
        }

        // 1. Shift down (left Shift, keycode 56).
        if let e = mark(CGEvent(keyboardEventSource: source, virtualKey: 56, keyDown: true)) {
            e.type = .flagsChanged
            e.flags = CGEventFlags(rawValue: CGEventFlags.maskShift.rawValue | 0x2)
            e.post(tap: .cghidEventTap)
        }
        usleep(30_000)
        // 2. "1" key down and up without Shift.
        for down in [true, false] {
            if let e = mark(CGEvent(keyboardEventSource: source, virtualKey: 18, keyDown: down)) {
                e.flags = []
                e.post(tap: .cghidEventTap)
            }
            usleep(30_000)
        }
        // 3. Letter "a" without Shift, which should stay unchanged.
        for down in [true, false] {
            if let e = mark(CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)) {
                e.flags = []
                e.post(tap: .cghidEventTap)
            }
            usleep(30_000)
        }
        // 4. Left click without Shift, at the current pointer location.
        let loc = CGEvent(source: nil)?.location ?? .zero
        for t: CGEventType in [.leftMouseDown, .leftMouseUp] {
            if let e = mark(CGEvent(mouseEventSource: source, mouseType: t, mouseCursorPosition: loc, mouseButton: .left)) {
                e.flags = []
                e.post(tap: .cghidEventTap)
            }
            usleep(30_000)
        }
        // 4b. Right click without Shift.
        for t: CGEventType in [.rightMouseDown, .rightMouseUp] {
            if let e = mark(CGEvent(mouseEventSource: source, mouseType: t, mouseCursorPosition: loc, mouseButton: .right)) {
                e.flags = []
                e.post(tap: .cghidEventTap)
            }
            usleep(30_000)
        }
        // 4c. Release Shift, then right click again: must NOT carry Shift.
        if let e = mark(CGEvent(keyboardEventSource: source, virtualKey: 56, keyDown: false)) {
            e.type = .flagsChanged
            e.flags = []
            e.post(tap: .cghidEventTap)
        }
        usleep(30_000)
        for t: CGEventType in [.rightMouseDown, .rightMouseUp] {
            if let e = mark(CGEvent(mouseEventSource: source, mouseType: t, mouseCursorPosition: loc, mouseButton: .right)) {
                e.flags = []
                e.post(tap: .cghidEventTap)
            }
            usleep(30_000)
        }
        // 5. Shift up (safety).
        if let e = mark(CGEvent(keyboardEventSource: source, virtualKey: 56, keyDown: false)) {
            e.type = .flagsChanged
            e.flags = []
            e.post(tap: .cghidEventTap)
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            for line in selfTestSeen { log.info("Self-test saw \(line, privacy: .public)") }
            let sys = CGEventSource.flagsState(.hidSystemState)
            log.info("Self-test done; system shift held=\(sys.contains(.maskShift)) ctrl=\(sys.contains(.maskControl)) opt=\(sys.contains(.maskAlternate)) cmd=\(sys.contains(.maskCommand))")
            CGEvent.tapEnable(tap: listenTap, enable: false)
            CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes)
            self.listenTap = nil
        }
    }
}
