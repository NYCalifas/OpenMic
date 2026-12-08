// swift-tools-version: 6.0
// OpenMicCore: platform-independent logic (no UIKit/AVFoundation/SwiftData),
// so it builds and tests anywhere: macOS, iOS Simulator, and Linux CI.
import PackageDescription

let package = Package(
    name: "OpenMicCore",
    platforms: [.iOS("27.0"), .macOS("27.0"), .watchOS("27.0")],
    products: [
        .library(name: "OpenMicCore", targets: ["OpenMicCore"])
    ],
    targets: [
        .target(name: "OpenMicCore"),
        .testTarget(name: "OpenMicCoreTests", dependencies: ["OpenMicCore"])
    ]
)
