// swift-tools-version: 6.0
import PackageDescription

// Yappy for macOS: push-to-talk dictation on the Neural Engine. The one dependency is llama.cpp, which runs
// the model behind Yappy Dive. If the first build hangs, SwiftPM is waiting for the keychain: add --disable-keychain.
let package = Package(
    name: "Yappy",
    platforms: [.macOS(.v15)],
    targets: [
        .binaryTarget(
            name: "llama",
            url: "https://github.com/ggml-org/llama.cpp/releases/download/b13707/llama-b13707-xcframework.zip",
            checksum: "bef7bcceac57e08e68ec670c76d4d95107d7dfa3acfdae53d1dbc8242aceecfd"
        ),
        .executableTarget(
            name: "Yappy",
            dependencies: ["llama"],
            path: "Sources/Yappy",
            // Developer commands that read or work other apps from the command line. Never in a release:
            // any program could start Yappy with them and borrow its Accessibility permission.
            swiftSettings: Context.environment["YAPPY_TOOLS"] == nil ? [] : [.define("YAPPY_TOOLS")],
            // Where the framework is in the app, and beside the binary for `swift run`.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                                           "-Xlinker", "-rpath", "-Xlinker", "@executable_path"])]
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
