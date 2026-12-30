import Foundation

/// The single list of features SkyMac knows about.
enum FeatureRegistry {
    static func makeFeatures() -> [Feature] {
        [
            VolumeFeature(),
            ScrollingFeature(),
            PointerAccelerationFeature(),
            MouseButtonsFeature(),
            BrightnessFeature(),
        ]
    }
}
