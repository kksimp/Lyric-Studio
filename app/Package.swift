// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "LyricStudio",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "LyricStudio",
            path: "Sources/LyricStudio"
        ),
        .testTarget(
            name: "LyricStudioTests",
            dependencies: ["LyricStudio"],
            path: "Tests/LyricStudioTests",
            resources: [.copy("Fixtures")]
        ),
    ]
)
