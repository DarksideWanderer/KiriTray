// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "KiriTray",
    defaultLocalization: "en",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "KiriTray", targets: ["TAIO"])
    ],
    targets: [
        .systemLibrary(name: "CArchive"),
        .target(name: "TAIOPowerSupport", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "TAIOPowerHelper", dependencies: ["TAIOPowerSupport"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(
            name: "TAIO",
            dependencies: ["TAIOPowerSupport", "CArchive"],
            path: "Sources/TAIO",
            resources: [.process("Localization")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "TAIOTests",
            dependencies: ["TAIO", "TAIOPowerSupport"],
            path: "Tests/TAIOTests",
            resources: [.copy("Fixtures")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
