// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SkyMac",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "SkyMac",
            path: "Sources/SkyMac"
        )
    ]
)
