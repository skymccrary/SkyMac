import CoreGraphics
import Foundation
import os

/// Settings snapshot read by the event tap callback. Swapped atomically from the main thread.
final class ScrollSettings {
    var reverseVertical = true
    var reverseHorizontal = false
    /// Lines per wheel notch. 0 leaves the system's line count unchanged.
    var linesPerNotch: Int64 = 3
    /// When true, emit pixel deltas of `pixelsPerNotch` instead of line deltas.
    var pixelMode = false
    var pixelsPerNotch: Int64 = 30
}

/// Counters for debug logging, updated in the callback with relaxed atomics.
final class ScrollCounters {
    let transformed = OSAllocatedUnfairLock(initialState: 0)
    let passedContinuous = OSAllocatedUnfairLock(initialState: 0)
    let passedOther = OSAllocatedUnfairLock(initialState: 0)
}

/// CGEventTap that rewrites discrete mouse-wheel scroll events.
/// Continuous (trackpad, Magic Mouse) and momentum events pass through untouched.
final class ScrollTap {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private let settingsLock = OSAllocatedUnfairLock<ScrollSettings>(initialState: ScrollSettings())
    let counters = ScrollCounters()

    var isActive: Bool { tap != nil }

    func update(_ change: (ScrollSettings) -> Void) {
        let next = ScrollSettings()
        settingsLock.withLock { s in
            next.reverseVertical = s.reverseVertical
            next.reverseHorizontal = s.reverseHorizontal
            next.linesPerNotch = s.linesPerNotch
            next.pixelMode = s.pixelMode
            next.pixelsPerNotch = s.pixelsPerNotch
        }
        change(next)
        settingsLock.withLock { $0 = next }
    }

    /// Returns false if the tap could not be created (permission missing).
    @discardableResult
    func start() -> Bool {
        if tap != nil { return true }
        let mask = CGEventMask(1 << CGEventType.scrollWheel.rawValue)
        guard let t = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let me = Unmanaged<ScrollTap>.fromOpaque(userInfo).takeUnretainedValue()
                return me.handle(type: type, event: event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            return false
        }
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
        guard type == .scrollWheel else { return Unmanaged.passUnretained(event) }

        // Trackpads and other continuous sources set IsContinuous, scroll phase, or momentum phase.
        if event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
            || event.getIntegerValueField(.scrollWheelEventScrollPhase) != 0
            || event.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0 {
            counters.passedContinuous.withLock { $0 += 1 }
            return Unmanaged.passUnretained(event)
        }

        let v = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
        let h = event.getIntegerValueField(.scrollWheelEventDeltaAxis2)
        if v == 0 && h == 0 {
            counters.passedOther.withLock { $0 += 1 }
            return Unmanaged.passUnretained(event)
        }

        let s = settingsLock.withLock { $0 }
        rewrite(event, axis: 1, delta: v, reverse: s.reverseVertical, settings: s)
        rewrite(event, axis: 2, delta: h, reverse: s.reverseHorizontal, settings: s)
        counters.transformed.withLock { $0 += 1 }
        return Unmanaged.passUnretained(event)
    }

    private func rewrite(_ event: CGEvent, axis: Int, delta: Int64, reverse: Bool, settings s: ScrollSettings) {
        guard delta != 0 else { return }
        var dir: Int64 = delta > 0 ? 1 : -1
        if reverse { dir = -dir }
        let notches = abs(delta)

        let lineField: CGEventField = axis == 1 ? .scrollWheelEventDeltaAxis1 : .scrollWheelEventDeltaAxis2
        let pointField: CGEventField = axis == 1 ? .scrollWheelEventPointDeltaAxis1 : .scrollWheelEventPointDeltaAxis2
        let fixedField: CGEventField = axis == 1 ? .scrollWheelEventFixedPtDeltaAxis1 : .scrollWheelEventFixedPtDeltaAxis2

        if s.pixelMode {
            let px = dir * notches * s.pixelsPerNotch
            event.setIntegerValueField(pointField, value: px)
            event.setIntegerValueField(fixedField, value: px << 16)
            // Line count kept consistent so apps that read lines still move.
            event.setIntegerValueField(lineField, value: dir * notches * max(1, s.linesPerNotch))
        } else if s.linesPerNotch > 0 {
            let lines = dir * notches * s.linesPerNotch
            event.setIntegerValueField(lineField, value: lines)
            event.setIntegerValueField(fixedField, value: lines << 16)
            event.setIntegerValueField(pointField, value: lines * 10)
        } else if reverse {
            event.setIntegerValueField(lineField, value: -delta)
            event.setIntegerValueField(fixedField, value: -event.getIntegerValueField(fixedField))
            event.setIntegerValueField(pointField, value: -event.getIntegerValueField(pointField))
        }
    }
}
