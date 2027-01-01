// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Tokenrail",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Tokenrail", targets: ["Tokenrail"]),
    ],
    targets: [
        // Vendored Zstandard decoder (BSD), for Codex's compressed session logs.
        .target(
            name: "CZstd",
            exclude: ["LICENSE", "README.md"],
            cSettings: [
                .define("ZSTD_DISABLE_ASM"),
                .define("ZSTD_LEGACY_SUPPORT", to: "0"),
                .define("DEBUGLEVEL", to: "0"),
                .unsafeFlags(["-w"]), // third-party code: keep our build warning-free
            ]
        ),
        // Pure, UI-free domain layer: models, pricing, log indexing, API clients.
        .target(
            name: "TokenrailCore",
            dependencies: ["CZstd"],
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
        .testTarget(
            name: "TokenrailTests",
            dependencies: ["Tokenrail", "TokenrailCore"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
