import Foundation
import IOKit

/// Reads and writes mouse pointer acceleration through IOHIDEventSystemClient.
/// Only services whose acceleration type is "HIDMouseAcceleration" are touched,
/// so trackpads (type "HIDTrackpadAcceleration") are never changed.
final class HIDAcceleration {
    private typealias CreateFn = @convention(c) (CFAllocator?, Int32) -> Unmanaged<AnyObject>?
    private typealias CopyServicesFn = @convention(c) (AnyObject) -> Unmanaged<CFArray>?
    private typealias CopyPropFn = @convention(c) (AnyObject, CFString) -> Unmanaged<AnyObject>?
    private typealias SetPropFn = @convention(c) (AnyObject, CFString, AnyObject) -> Bool

    private let create: CreateFn?
    private let copyServices: CopyServicesFn?
    private let copyProp: CopyPropFn?
    private let setProp: SetPropFn?
    private var client: AnyObject?

    static let accelerationKey = "HIDMouseAcceleration"
    static let typeKey = "HIDPointerAccelerationType"
    static let mouseType = "HIDMouseAcceleration"
    /// Value that turns acceleration off.
    static let disabledValue: Double = -1

    init() {
        let h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY)
        create = h.flatMap { dlsym($0, "IOHIDEventSystemClientCreateSimpleClient") }.map { unsafeBitCast($0, to: CreateFn.self) }
        copyServices = h.flatMap { dlsym($0, "IOHIDEventSystemClientCopyServices") }.map { unsafeBitCast($0, to: CopyServicesFn.self) }
        copyProp = h.flatMap { dlsym($0, "IOHIDServiceClientCopyProperty") }.map { unsafeBitCast($0, to: CopyPropFn.self) }
        setProp = h.flatMap { dlsym($0, "IOHIDServiceClientSetProperty") }.map { unsafeBitCast($0, to: SetPropFn.self) }
        client = create?(kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    var isAvailable: Bool {
        client != nil && copyServices != nil && copyProp != nil && setProp != nil
    }

    struct MouseService {
        let service: AnyObject
        let name: String
        let key: String
        let acceleration: Double?
    }

    func mouseServices() -> [MouseService] {
        guard let client, let copyServices, let copyProp,
              let list = copyServices(client)?.takeRetainedValue() as? [AnyObject] else { return [] }
        var result: [MouseService] = []
        for s in list {
            guard let type = copyProp(s, Self.typeKey as CFString)?.takeRetainedValue() as? String,
                  type == Self.mouseType else { continue }
            let name = (copyProp(s, "Product" as CFString)?.takeRetainedValue() as? String) ?? "Mouse"
            let vendor = (copyProp(s, "VendorID" as CFString)?.takeRetainedValue() as? NSNumber)?.intValue ?? 0
            let product = (copyProp(s, "ProductID" as CFString)?.takeRetainedValue() as? NSNumber)?.intValue ?? 0
            let accel = (copyProp(s, Self.accelerationKey as CFString)?.takeRetainedValue() as? NSNumber)?.doubleValue
            result.append(MouseService(service: s, name: name, key: "\(vendor):\(product)", acceleration: accel))
        }
        return result
    }

    @discardableResult
    func setAcceleration(_ value: Double, on service: AnyObject) -> Bool {
        guard let setProp else { return false }
        return setProp(service, Self.accelerationKey as CFString, NSNumber(value: value))
    }
}
