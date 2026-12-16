// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Tokenrail",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Tokenrail", targets: ["Tokenrail"]),
        .library(name: "TokenrailCore", targets: ["TokenrailCore"]),
    ],
    targets: [
        // Pure, UI-free domain layer: models, pricing, log indexing, API clients.
        .target(
            name: "TokenrailCore",
            swiftSettings: [.enableUpcomingFeature("ExistentialAny")]
        ),
        // AppKit + SwiftUI shell: edge panel, rail, settings, menu bar item.
        .executableTarget(
            name: "Tokenrail",
            dependencies: ["TokenrailCore"],
            swiftSettings: [.enableUpcomingFeature("ExistentialAny")]
        ),
        .testTarget(
            name: "TokenrailCoreTests",
            dependencies: ["TokenrailCore"],
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v6]
)
