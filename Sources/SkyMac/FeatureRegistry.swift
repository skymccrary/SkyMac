import Foundation

/// The single list of features SkyMac knows about. The menu shows them in this order.
enum FeatureRegistry {
    static func makeFeatures() -> [Feature] {
        [
            VolumeFeature(),
            BrightnessFeature(),
            ScrollingFeature(),
            MouseButtonsFeature(),
            PointerAccelerationFeature(),
        ]
    }
}
