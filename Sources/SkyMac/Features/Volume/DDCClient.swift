import Foundation
import IOKit
import OSLog

/// DDC/CI client for external displays on Apple Silicon using IOKit's IOAVService.
final class DDCClient {
    struct VCPReading {
        let current: UInt16
        let max: UInt16
    }

    struct ExternalDisplay {
        let service: UnsafeMutableRawPointer // retained CFTypeRef (IOAVServiceRef)
        let name: String
    }

    static let vcpAudioVolume: UInt8 = 0x62
    private static let ddcChipAddress: UInt32 = 0x37
    private static let ddcDataAddress: UInt32 = 0x51

    private let log = Logger(subsystem: "io.github.skymac.SkyMac", category: "ddc")
    private let queue = DispatchQueue(label: "io.github.skymac.ddc", qos: .userInitiated)

    // Dynamically loaded IOAVService symbols from IOKit and C CFRelease from CoreFoundation.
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

    private var activeService: UnsafeMutableRawPointer?
    private var maxVolume: UInt16 = 100
    private var pendingWriteValue: UInt16?
    private var writeScheduled = false

    init() {
        if let ioKit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY) {
            createWithService = dlsym(ioKit, "IOAVServiceCreateWithService").map { unsafeBitCast($0, to: CreateWithServiceFn.self) }
            copyEDID = dlsym(ioKit, "IOAVServiceCopyEDID").map { unsafeBitCast($0, to: CopyEDIDFn.self) }
            readI2C = dlsym(ioKit, "IOAVServiceReadI2C").map { unsafeBitCast($0, to: ReadI2CFn.self) }
            writeI2C = dlsym(ioKit, "IOAVServiceWriteI2C").map { unsafeBitCast($0, to: WriteI2CFn.self) }
        } else {
            createWithService = nil
            copyEDID = nil
            readI2C = nil
            writeI2C = nil
        }
        if let cf = dlopen("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation", RTLD_LAZY) {
            rawCFRelease = dlsym(cf, "CFRelease").map { unsafeBitCast($0, to: CFReleaseFn.self) }
        } else {
            rawCFRelease = nil
        }
    }

    deinit {
        releaseActiveService()
    }

    var isAvailable: Bool {
        createWithService != nil && readI2C != nil && writeI2C != nil
    }

    func disconnect() {
        queue.sync {
            pendingWriteValue = nil
            releaseActiveService()
        }
    }

    /// Finds an external display matching the audio device and probes VCP 0x62 (volume).
    /// Returns the current reading if the display supports DDC volume, or nil otherwise.
    func connectAndProbeVolume(for audioDevice: AudioOutputDevice) -> VCPReading? {
        guard isAvailable else { return nil }
        return queue.sync {
            releaseActiveService()
            let displays = enumerateExternalDisplays()
            guard !displays.isEmpty else {
                log.info("DDC: no external IOAVService displays found")
                return nil
            }

            let target = matchDisplay(displays, to: audioDevice)
            for d in displays where d.service != target?.service {
                releaseRef(d.service)
            }
            guard let chosen = target else {
                log.info("DDC: no external display matched audio device '\(audioDevice.name, privacy: .public)'")
                return nil
            }

            if let reading = readVCP(service: chosen.service, code: Self.vcpAudioVolume), reading.max > 0 {
                activeService = chosen.service
                maxVolume = reading.max
                log.info("DDC: matched '\(chosen.name, privacy: .public)' for '\(audioDevice.name, privacy: .public)', VCP 0x62 = \(reading.current)/\(reading.max)")
                return reading
            } else {
                log.info("DDC: '\(chosen.name, privacy: .public)' did not answer VCP 0x62")
                releaseRef(chosen.service)
                return nil
            }
        }
    }

    /// Sets volume (0.0...1.0) asynchronously with coalescing so rapid key presses never queue up.
    func setVolume(_ normalized: Double) {
        let clamped = max(0.0, min(1.0, normalized))
        queue.async { [weak self] in
            guard let self, self.activeService != nil else { return }
            let raw = UInt16((clamped * Double(self.maxVolume)).rounded())
            self.pendingWriteValue = raw
            guard !self.writeScheduled else { return }
            self.writeScheduled = true
            self.flushPendingWrite()
        }
    }

    private func flushPendingWrite() {
        while let value = pendingWriteValue, let service = activeService {
            pendingWriteValue = nil
            _ = writeVCP(service: service, code: Self.vcpAudioVolume, value: value)
            usleep(15_000)
        }
        writeScheduled = false
    }

    private func releaseRef(_ ptr: UnsafeMutableRawPointer) {
        rawCFRelease?(ptr)
    }

    private func releaseActiveService() {
        if let svc = activeService {
            releaseRef(svc)
            activeService = nil
        }
    }

    // MARK: - Display Enumeration & Matching

    private func enumerateExternalDisplays() -> [ExternalDisplay] {
        guard let createWithService else { return [] }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }

        var results: [ExternalDisplay] = []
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
            let name = displayName(for: entry, service: svc) ?? "External Display"
            results.append(ExternalDisplay(service: svc, name: name))
        }
        return results
    }

    private func displayName(for entry: io_service_t, service: UnsafeMutableRawPointer) -> String? {
        if let copyEDID {
            var edidOut: Unmanaged<CFData>?
            if copyEDID(service, &edidOut) == kIOReturnSuccess,
               let edidData = edidOut?.takeRetainedValue() as Data?,
               let name = Self.parseMonitorNameFromEDID(edidData), !name.isEmpty {
                return name
            }
        }
        // Fallback: walk up a few parents looking for DisplayHints.ProductName or ProductAttributes.ProductName.
        var current = entry
        IOObjectRetain(current)
        for _ in 0..<5 {
            if let hints = IORegistryEntryCreateCFProperty(current, "DisplayHints" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any],
               let name = hints["ProductName"] as? String, !name.isEmpty {
                IOObjectRelease(current)
                return name
            }
            if let attrs = IORegistryEntryCreateCFProperty(current, "ProductAttributes" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any],
               let name = attrs["ProductName"] as? String, !name.isEmpty {
                IOObjectRelease(current)
                return name
            }
            var parent: io_registry_entry_t = 0
            let kr = IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent)
            IOObjectRelease(current)
            if kr != KERN_SUCCESS || parent == 0 { break }
            current = parent
        }
        return nil
    }

    private func matchDisplay(_ displays: [ExternalDisplay], to audio: AudioOutputDevice) -> ExternalDisplay? {
        let audioNorm = Self.normalize(audio.name)
        if let exact = displays.first(where: { Self.normalize($0.name) == audioNorm }) {
            return exact
        }
        if let partial = displays.first(where: {
            let dn = Self.normalize($0.name)
            return !dn.isEmpty && (audioNorm.contains(dn) || dn.contains(audioNorm))
        }) {
            return partial
        }
        if displays.count == 1 && audio.isExternalDisplayTransport {
            return displays[0]
        }
        return nil
    }

    private static func normalize(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// Extracts the 0xFC Monitor Name descriptor from a 128+ byte EDID block.
    static func parseMonitorNameFromEDID(_ data: Data) -> String? {
        guard data.count >= 128 else { return nil }
        for offset in stride(from: 54, through: 108, by: 18) {
            if data[offset] == 0x00 && data[offset + 1] == 0x00 && data[offset + 2] == 0x00 && data[offset + 3] == 0xFC {
                let slice = data[(offset + 5)..<(offset + 18)]
                if let raw = String(bytes: slice, encoding: .ascii) {
                    return raw.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }
        return nil
    }

    // MARK: - DDC/CI Packet I/O

    private func readVCP(service: UnsafeMutableRawPointer, code: UInt8) -> VCPReading? {
        guard let readI2C, let writeI2C else { return nil }
        var packet: [UInt8] = [0x82, 0x01, code, 0x00]
        packet[3] = Self.checksum(seed: 0x6E ^ 0x51, bytes: packet[0..<3])

        for _ in 0..<3 {
            let wr = packet.withUnsafeMutableBytes { buf in
                writeI2C(service, Self.ddcChipAddress, Self.ddcDataAddress, buf.baseAddress!, UInt32(buf.count))
            }
            guard wr == kIOReturnSuccess else {
                usleep(30_000)
                continue
            }
            usleep(40_000)

            var reply = [UInt8](repeating: 0, count: 12)
            let rd = reply.withUnsafeMutableBytes { buf in
                readI2C(service, Self.ddcChipAddress, 0x00, buf.baseAddress!, UInt32(buf.count))
            }
            guard rd == kIOReturnSuccess else {
                usleep(30_000)
                continue
            }

            // Expected VCP feature reply: [0x6E, 0x88, 0x02, resultCode(0=ok), vcpCode, type, maxHi, maxLo, curHi, curLo, checksum]
            if reply[0] == 0x6E && reply[2] == 0x02 && reply[3] == 0x00 && reply[4] == code {
                let expected = Self.checksum(seed: 0x50, bytes: reply[0..<10])
                if reply[10] == expected {
                    let maxVal = (UInt16(reply[6]) << 8) | UInt16(reply[7])
                    let curVal = (UInt16(reply[8]) << 8) | UInt16(reply[9])
                    return VCPReading(current: curVal, max: maxVal)
                }
            }
            usleep(30_000)
        }
        return nil
    }

    private func writeVCP(service: UnsafeMutableRawPointer, code: UInt8, value: UInt16) -> Bool {
        guard let writeI2C else { return false }
        let hi = UInt8((value >> 8) & 0xFF)
        let lo = UInt8(value & 0xFF)
        var packet: [UInt8] = [0x84, 0x03, code, hi, lo, 0x00]
        packet[5] = Self.checksum(seed: 0x6E ^ 0x51, bytes: packet[0..<5])

        for _ in 0..<2 {
            let wr = packet.withUnsafeMutableBytes { buf in
                writeI2C(service, Self.ddcChipAddress, Self.ddcDataAddress, buf.baseAddress!, UInt32(buf.count))
            }
            if wr == kIOReturnSuccess {
                return true
            }
            usleep(20_000)
        }
        return false
    }

    private static func checksum(seed: UInt8, bytes: ArraySlice<UInt8>) -> UInt8 {
        bytes.reduce(seed, ^)
    }
}
