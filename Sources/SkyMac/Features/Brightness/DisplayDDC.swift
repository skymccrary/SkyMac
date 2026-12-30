import Foundation
import IOKit
import OSLog

/// DDC/CI access to external displays on Apple Silicon through IOAVService.
/// Keeps one service per external display so several displays can be controlled independently.
final class DisplayDDC {
    struct VCPReading {
        let current: UInt16
        let max: UInt16
    }

    final class Display {
        let service: UnsafeMutableRawPointer
        let name: String
        var maxBrightness: UInt16 = 100
        var pendingBrightness: UInt16?
        var writeScheduled = false
        init(service: UnsafeMutableRawPointer, name: String) {
            self.service = service
            self.name = name
        }
    }

    static let vcpBrightness: UInt8 = 0x10
    static let vcpContrast: UInt8 = 0x12
    private static let chip: UInt32 = 0x37
    private static let data: UInt32 = 0x51

    private let log = Logger(subsystem: "io.github.skymac.SkyMac", category: "brightness-ddc")
    private let queue = DispatchQueue(label: "io.github.skymac.brightness.ddc", qos: .userInitiated)

    private typealias CreateWithServiceFn = @convention(c) (CFAllocator?, io_service_t) -> UnsafeMutableRawPointer?
    private typealias CopyEDIDFn = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<Unmanaged<CFData>?>) -> IOReturn
    private typealias ReadI2CFn = @convention(c) (UnsafeMutableRawPointer, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
    private typealias WriteI2CFn = @convention(c) (UnsafeMutableRawPointer, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
    private typealias CFReleaseFn = @convention(c) (UnsafeMutableRawPointer) -> Void

    private let createWithService: CreateWithServiceFn?
    private let copyEDID: CopyEDIDFn?
    private let readI2C: ReadI2CFn?
    private let writeI2C: WriteI2CFn?
    private let rawCFRelease: CFReleaseFn?

    init() {
        let ioKit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY)
        createWithService = ioKit.flatMap { dlsym($0, "IOAVServiceCreateWithService") }.map { unsafeBitCast($0, to: CreateWithServiceFn.self) }
        copyEDID = ioKit.flatMap { dlsym($0, "IOAVServiceCopyEDID") }.map { unsafeBitCast($0, to: CopyEDIDFn.self) }
        readI2C = ioKit.flatMap { dlsym($0, "IOAVServiceReadI2C") }.map { unsafeBitCast($0, to: ReadI2CFn.self) }
        writeI2C = ioKit.flatMap { dlsym($0, "IOAVServiceWriteI2C") }.map { unsafeBitCast($0, to: WriteI2CFn.self) }
        let cf = dlopen("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation", RTLD_LAZY)
        rawCFRelease = cf.flatMap { dlsym($0, "CFRelease") }.map { unsafeBitCast($0, to: CFReleaseFn.self) }
    }

    /// Lists external displays with their IOAVService and name. Call on the DDC queue via the helpers below.
    private func enumerate() -> [Display] {
        guard let createWithService else { return [] }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var results: [Display] = []
        var entry = IOIteratorNext(iterator)
        while entry != 0 {
            defer {
                IOObjectRelease(entry)
                entry = IOIteratorNext(iterator)
            }
            if let loc = IORegistryEntryCreateCFProperty(entry, "Location" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String,
               loc == "Embedded" {
                continue
            }
            guard let svc = createWithService(kCFAllocatorDefault, entry) else { continue }
            results.append(Display(service: svc, name: displayName(entry: entry, service: svc) ?? "External Display"))
        }
        return results
    }

    private func displayName(entry: io_service_t, service: UnsafeMutableRawPointer) -> String? {
        if let copyEDID {
            var out: Unmanaged<CFData>?
            if copyEDID(service, &out) == kIOReturnSuccess,
               let data = out?.takeRetainedValue() as Data?,
               let name = Self.edidName(data), !name.isEmpty {
                return name
            }
        }
        var current = entry
        IOObjectRetain(current)
        for _ in 0..<5 {
            for key in ["DisplayHints", "ProductAttributes"] {
                if let dict = IORegistryEntryCreateCFProperty(current, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any],
                   let name = dict["ProductName"] as? String, !name.isEmpty {
                    IOObjectRelease(current)
                    return name
                }
            }
            var parent: io_registry_entry_t = 0
            let kr = IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent)
            IOObjectRelease(current)
            if kr != KERN_SUCCESS || parent == 0 { break }
            current = parent
        }
        return nil
    }

    static func edidName(_ data: Data) -> String? {
        guard data.count >= 128 else { return nil }
        for offset in stride(from: 54, through: 108, by: 18) {
            if data[offset] == 0 && data[offset + 1] == 0 && data[offset + 2] == 0 && data[offset + 3] == 0xFC {
                let slice = data[(offset + 5)..<(offset + 18)]
                if let raw = String(bytes: slice, encoding: .ascii) {
                    return raw.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }
        return nil
    }

    static func normalize(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// Finds the IOAVService display matching a display name and reads VCP 0x10.
    /// Returns the display (retained) and reading when it answers, otherwise nil.
    func connectAndProbeBrightness(displayName name: String, completion: @escaping (Display?, VCPReading?) -> Void) {
        queue.async {
            let all = self.enumerate()
            let target = Self.normalize(name)
            var chosen = all.first { Self.normalize($0.name) == target }
            if chosen == nil {
                chosen = all.first {
                    let n = Self.normalize($0.name)
                    return !n.isEmpty && !target.isEmpty && (n.contains(target) || target.contains(n))
                }
            }
            if chosen == nil && all.count == 1 { chosen = all[0] }
            for d in all where d !== chosen { self.rawCFRelease?(d.service) }
            guard let chosen else {
                DispatchQueue.main.async { completion(nil, nil) }
                return
            }
            if let reading = self.readVCP(chosen.service, code: Self.vcpBrightness), reading.max > 0 {
                chosen.maxBrightness = reading.max
                DispatchQueue.main.async { completion(chosen, reading) }
            } else {
                self.rawCFRelease?(chosen.service)
                DispatchQueue.main.async { completion(nil, nil) }
            }
        }
    }

    func release(_ display: Display) {
        queue.async {
            self.rawCFRelease?(display.service)
        }
    }

    /// Writes brightness (0...1) asynchronously, coalescing rapid changes.
    func setBrightness(_ display: Display, level: Double) {
        let clamped = max(0.0, min(1.0, level))
        queue.async {
            display.pendingBrightness = UInt16((clamped * Double(display.maxBrightness)).rounded())
            guard !display.writeScheduled else { return }
            display.writeScheduled = true
            self.flush(display)
        }
    }

    private func flush(_ display: Display) {
        while let value = display.pendingBrightness {
            display.pendingBrightness = nil
            _ = writeVCP(display.service, code: Self.vcpBrightness, value: value)
            usleep(15_000)
        }
        display.writeScheduled = false
    }

    /// Reads brightness synchronously (diagnostics).
    func readBrightness(_ display: Display) -> VCPReading? {
        queue.sync { readVCP(display.service, code: Self.vcpBrightness) }
    }

    // MARK: - Packets

    private func readVCP(_ service: UnsafeMutableRawPointer, code: UInt8) -> VCPReading? {
        guard let readI2C, let writeI2C else { return nil }
        var packet: [UInt8] = [0x82, 0x01, code, 0]
        packet[3] = packet[0..<3].reduce(UInt8(0x6E ^ 0x51), ^)
        for _ in 0..<3 {
            let wr = packet.withUnsafeMutableBytes { writeI2C(service, Self.chip, Self.data, $0.baseAddress!, UInt32($0.count)) }
            guard wr == kIOReturnSuccess else { usleep(30_000); continue }
            usleep(40_000)
            var reply = [UInt8](repeating: 0, count: 12)
            let rd = reply.withUnsafeMutableBytes { readI2C(service, Self.chip, 0, $0.baseAddress!, UInt32($0.count)) }
            guard rd == kIOReturnSuccess else { usleep(30_000); continue }
            if reply[0] == 0x6E && reply[2] == 0x02 && reply[3] == 0x00 && reply[4] == code {
                let expected = reply[0..<10].reduce(UInt8(0x50), ^)
                if reply[10] == expected {
                    let maxV = (UInt16(reply[6]) << 8) | UInt16(reply[7])
                    let curV = (UInt16(reply[8]) << 8) | UInt16(reply[9])
                    return VCPReading(current: curV, max: maxV)
                }
            }
            usleep(30_000)
        }
        return nil
    }

    private func writeVCP(_ service: UnsafeMutableRawPointer, code: UInt8, value: UInt16) -> Bool {
        guard let writeI2C else { return false }
        var packet: [UInt8] = [0x84, 0x03, code, UInt8(value >> 8), UInt8(value & 0xFF), 0]
        packet[5] = packet[0..<5].reduce(UInt8(0x6E ^ 0x51), ^)
        for _ in 0..<2 {
            let wr = packet.withUnsafeMutableBytes { writeI2C(service, Self.chip, Self.data, $0.baseAddress!, UInt32($0.count)) }
            if wr == kIOReturnSuccess { return true }
            usleep(20_000)
        }
        return false
    }
}
