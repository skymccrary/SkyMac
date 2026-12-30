import CoreGraphics
import Foundation
import OSLog

/// Software dimming through the display gamma table.
/// Keeps the table that was in place before dimming as the baseline, scales it by the level,
/// and restores the baseline when dimming ends. If the system (for example Night Shift)
/// changes the table while dimming, the new table becomes the baseline.
final class GammaDimmer {
    private struct Table {
        var r: [CGGammaValue]
        var g: [CGGammaValue]
        var b: [CGGammaValue]
    }

    private let log = Logger(subsystem: "io.github.skymac.SkyMac", category: "brightness-gamma")
    private var baselines: [CGDirectDisplayID: Table] = [:]
    private var lastWritten: [CGDirectDisplayID: Table] = [:]
    private(set) var levels: [CGDirectDisplayID: Double] = [:]

    /// Lowest software level, so the screen never goes fully black.
    static let minimumLevel = 0.05

    private func read(_ display: CGDirectDisplayID) -> Table? {
        let capacity = CGDisplayGammaTableCapacity(display)
        guard capacity > 1 else { return nil }
        var r = [CGGammaValue](repeating: 0, count: Int(capacity))
        var g = r
        var b = r
        var count: UInt32 = 0
        guard CGGetDisplayTransferByTable(display, capacity, &r, &g, &b, &count) == .success, count > 1 else { return nil }
        return Table(r: Array(r[0..<Int(count)]), g: Array(g[0..<Int(count)]), b: Array(b[0..<Int(count)]))
    }

    private func write(_ display: CGDirectDisplayID, _ t: Table) -> Bool {
        let n = UInt32(t.r.count)
        return CGSetDisplayTransferByTable(display, n, t.r, t.g, t.b) == .success
    }

    private func scaled(_ t: Table, _ level: Double) -> Table {
        let f = CGGammaValue(level)
        return Table(r: t.r.map { $0 * f }, g: t.g.map { $0 * f }, b: t.b.map { $0 * f })
    }

    private func differs(_ a: Table, _ b: Table) -> Bool {
        guard a.r.count == b.r.count else { return true }
        for i in 0..<a.r.count {
            if abs(a.r[i] - b.r[i]) > 0.004 || abs(a.g[i] - b.g[i]) > 0.004 || abs(a.b[i] - b.b[i]) > 0.004 { return true }
        }
        return false
    }

    /// Applies a software brightness level (0...1). Returns false if gamma tables are unavailable.
    @discardableResult
    func apply(_ display: CGDirectDisplayID, level: Double) -> Bool {
        let clamped = max(Self.minimumLevel, min(1.0, level))
        if baselines[display] == nil {
            guard let current = read(display) else {
                log.error("Gamma table unavailable for display \(display)")
                return false
            }
            baselines[display] = current
        }
        levels[display] = clamped
        if clamped >= 0.999 {
            restore(display)
            levels[display] = 1.0
            return true
        }
        guard let base = baselines[display] else { return false }
        let out = scaled(base, clamped)
        guard write(display, out) else { return false }
        lastWritten[display] = out
        return true
    }

    /// Restores the baseline table for one display.
    func restore(_ display: CGDirectDisplayID) {
        guard let base = baselines[display] else { return }
        _ = write(display, base)
        baselines[display] = nil
        lastWritten[display] = nil
        levels[display] = nil
    }

    func restoreAll() {
        for d in Array(baselines.keys) { restore(d) }
        CGDisplayRestoreColorSyncSettings()
    }

    /// Called after display reconfiguration. If the system replaced our table, adopt it as the new baseline and reapply.
    func reapplyAfterReconfiguration() {
        for (display, level) in levels where level < 0.999 {
            guard let current = read(display) else { continue }
            if let last = lastWritten[display], differs(current, last) {
                baselines[display] = current
            }
            apply(display, level: level)
        }
    }

    /// Mean of the red channel of the current table, for verification logs.
    func meanRed(_ display: CGDirectDisplayID) -> Double? {
        guard let t = read(display), !t.r.isEmpty else { return nil }
        return Double(t.r.reduce(0, +)) / Double(t.r.count)
    }
}
