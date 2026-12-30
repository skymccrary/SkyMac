import AppKit
import Foundation

/// A self-contained piece of SkyMac functionality.
///
/// To add a feature: create one file that defines a type conforming to `Feature`,
/// then add one line to `FeatureRegistry.makeFeatures()`. To remove it, delete the file and that line.
/// Each feature reads and writes its own settings under `features.<id>` in config.json,
/// including any per-device settings it needs.
protocol Feature: AnyObject {
    /// Stable key used in config.json. Lowercase, no spaces.
    var id: String { get }
    /// Name shown in the menu.
    var displayName: String { get }
    /// Whether the user has turned this feature on.
    var isEnabled: Bool { get set }
    /// Value used when config.json has no entry for this feature yet.
    var enabledByDefault: Bool { get }
    /// Begin doing work. Called only when the feature is enabled.
    func start()
    /// Stop doing work and release any resources.
    func stop()
    /// Called after config.json is reloaded so the feature can re-read its settings.
    func configDidReload()
    /// Optional extra menu items shown directly beneath this feature's toggle.
    func menuItems() -> [NSMenuItem]
}

extension Feature {
    var enabledByDefault: Bool { false }
    func configDidReload() {}
    func menuItems() -> [NSMenuItem] { [] }
}
