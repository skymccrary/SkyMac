import Foundation

/// Settings for one feature. `enabled` is managed by the menu toggle;
/// `settings` and `devices` belong to the feature itself.
struct FeatureConfig: Codable, Equatable {
    var enabled: Bool = false
    /// Feature-wide options.
    var settings: [String: JSONValue] = [:]
    /// Optional per-device options, keyed by a device identifier chosen by the feature.
    /// Device identifiers live only in this local file, never in source code.
    var devices: [String: [String: JSONValue]] = [:]

    init() {}

    init(enabled: Bool) {
        self.enabled = enabled
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        settings = try c.decodeIfPresent([String: JSONValue].self, forKey: .settings) ?? [:]
        devices = try c.decodeIfPresent([String: [String: JSONValue]].self, forKey: .devices) ?? [:]
    }
}

struct AppConfig: Codable, Equatable {
    var version: Int = 1
    /// True once onboarding has been shown or found unnecessary.
    var onboardingCompleted: Bool = false
    var features: [String: FeatureConfig] = [:]

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        onboardingCompleted = try c.decodeIfPresent(Bool.self, forKey: .onboardingCompleted) ?? false
        features = try c.decodeIfPresent([String: FeatureConfig].self, forKey: .features) ?? [:]
    }
}

/// Loads and saves ~/Library/Application Support/SkyMac/config.json.
final class ConfigStore {
    static let shared = ConfigStore()

    let directoryURL: URL
    let fileURL: URL
    private(set) var config = AppConfig()
    /// Set when the file on disk could not be parsed. While set, the file is not overwritten.
    private(set) var loadError: String?

    private init() {
        // SKYMAC_CONFIG_DIR overrides the settings folder, for testing a fresh install
        // without touching the real settings.
        if let override = ProcessInfo.processInfo.environment["SKYMAC_CONFIG_DIR"], !override.isEmpty {
            directoryURL = URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            directoryURL = base.appendingPathComponent("SkyMac", isDirectory: true)
        }
        fileURL = directoryURL.appendingPathComponent("config.json")
    }

    /// Creates the config with defaults if missing, then loads it.
    func load() {
        loadError = nil
        do {
            try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: fileURL.path) {
                config = AppConfig()
                try save()
                return
            }
            let data = try Data(contentsOf: fileURL)
            config = try JSONDecoder().decode(AppConfig.self, from: data)
        } catch {
            loadError = error.localizedDescription
            NSLog("SkyMac: could not load config: \(error.localizedDescription)")
        }
    }

    func save() throws {
        guard loadError == nil else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(config)
        data.append(0x0A)
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
    }

    private func saveQuietly() {
        do { try save() } catch { NSLog("SkyMac: could not save config: \(error.localizedDescription)") }
    }

    func featureConfig(_ id: String) -> FeatureConfig {
        config.features[id] ?? FeatureConfig()
    }

    func setFeatureConfig(_ id: String, _ value: FeatureConfig) {
        config.features[id] = value
        saveQuietly()
    }

    /// True when config.json has an entry for this feature.
    func hasEntry(_ id: String) -> Bool {
        config.features[id] != nil
    }

    /// Records the default enabled state for a feature that has no entry yet.
    func seedDefault(_ id: String, enabled: Bool) {
        guard config.features[id] == nil else { return }
        config.features[id] = FeatureConfig(enabled: enabled)
        saveQuietly()
    }

    func isEnabled(_ id: String) -> Bool {
        featureConfig(id).enabled
    }

    func setEnabled(_ id: String, _ enabled: Bool) {
        var fc = featureConfig(id)
        fc.enabled = enabled
        setFeatureConfig(id, fc)
    }

    var onboardingCompleted: Bool {
        get { config.onboardingCompleted }
        set {
            config.onboardingCompleted = newValue
            saveQuietly()
        }
    }
}
