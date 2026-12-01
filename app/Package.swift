// swift-tools-version: 6.0
import PackageDescription

// Yappy for macOS: push-to-talk dictation on the Neural Engine. No third-party dependencies.
let package = Package(
    name: "Yappy",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "Yappy",
            path: "Sources/Yappy"
        ),
        .testTarget(
            name: "YappyTests",
            dependencies: ["Yappy"],
            path: "Tests/YappyTests",
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v6]
)
