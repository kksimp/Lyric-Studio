// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "LyricStudio",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "LyricStudio",
            path: "Sources/LyricStudio",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "LyricStudioTests",
            dependencies: ["LyricStudio"],
            path: "Tests/LyricStudioTests",
            resources: [.copy("Fixtures")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
