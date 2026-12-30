import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// System permissions SkyMac features may need.
enum Permission: String, CaseIterable {
    case accessibility
    case inputMonitoring
    case systemAudioRecording

    var title: String {
        switch self {
        case .accessibility: return "Accessibility"
        case .inputMonitoring: return "Input Monitoring"
        case .systemAudioRecording: return "System Audio Recording"
        }
    }

    /// SKYMAC_SIMULATE_MISSING_PERMISSIONS=1 makes every permission look missing,
    /// to preview the first-run experience without changing real permission grants.
    static let simulateMissing = ProcessInfo.processInfo.environment["SKYMAC_SIMULATE_MISSING_PERMISSIONS"] == "1"

    var isGranted: Bool {
        if Self.simulateMissing { return false }
        switch self {
        case .accessibility: return AXIsProcessTrusted()
        case .inputMonitoring: return CGPreflightListenEventAccess()
        case .systemAudioRecording: return AudioCapturePermission.status == .granted
        }
    }

    /// Asks macOS for the permission. The system shows its own prompt at most once;
    /// afterwards the user grants it in System Settings.
    func request() {
        switch self {
        case .accessibility:
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
        case .inputMonitoring:
            _ = CGRequestListenEventAccess()
        case .systemAudioRecording:
            AudioCapturePermission.request()
        }
        openSettings()
    }

    func openSettings() {
        let anchor: String
        switch self {
        case .accessibility: anchor = "Privacy_Accessibility"
        case .inputMonitoring: anchor = "Privacy_ListenEvent"
        case .systemAudioRecording: anchor = "Privacy_ScreenCapture"
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// System Audio Recording (audio capture) permission, checked without triggering a prompt.
enum AudioCapturePermission {
    enum Status { case granted, denied, unknown }

    private typealias PreflightFn = @convention(c) (CFString, CFDictionary?) -> Int32
    private typealias RequestFn = @convention(c) (CFString, CFDictionary?, @escaping (Bool) -> Void) -> Void

    private static let service = "kTCCServiceAudioCapture" as CFString

    private static let handle: UnsafeMutableRawPointer? =
        dlopen("/System/Library/PrivateFrameworks/TCC.framework/TCC", RTLD_LAZY)

    static var status: Status {
        guard let h = handle, let sym = dlsym(h, "TCCAccessPreflight") else { return .unknown }
        let fn = unsafeBitCast(sym, to: PreflightFn.self)
        switch fn(service, nil) {
        case 0: return .granted
        case 1: return .denied
        default: return .unknown
        }
    }

    static func request() {
        guard let h = handle, let sym = dlsym(h, "TCCAccessRequest") else { return }
        let fn = unsafeBitCast(sym, to: RequestFn.self)
        fn(service, nil) { _ in }
    }
}

/// A feature can declare which permissions it needs and report a missing one.
protocol PermissionReporting: AnyObject {
    /// Permissions this feature uses while enabled.
    var requiredPermissions: [Permission] { get }
    /// Short menu note when something the feature needs is missing, or nil.
    func permissionNote() -> String?
}
