// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Scout",
    platforms: [.macOS(.v14), .tvOS(.v17), .iOS(.v17)],
    products: [
        // Injected into the app under test via SIMCTL_CHILD_DYLD_INSERT_LIBRARIES.
        .library(name: "ScoutProbe", type: .dynamic, targets: ["Probe"]),
        .executable(name: "scout", targets: ["Host"]),
    ],
    dependencies: [
        .package(url: "https://github.com/hummingbird-project/hummingbird.git", from: "2.0.0"),
        .package(url: "https://github.com/hummingbird-project/hummingbird-websocket.git", from: "2.0.0"),
    ],
    targets: [
        .target(name: "Shared"),
        // Test model and focus-to-element matching; Foundation only, so the probe can link it on every platform.
        .target(name: "UITest"),
        // ObjC constructor that boots the Swift probe when the dylib is loaded.
        .target(name: "ProbeLoader"),
        // Timer and load bookkeeping for the probe's idle report; Foundation and the ObjC runtime only, so it is tested on macOS.
        .target(name: "ProbeIdle", dependencies: ["UITest"]),
        .target(name: "Probe", dependencies: ["Shared", "UITest", "ProbeLoader", "ProbeIdle"]),
        .executableTarget(
            name: "Host",
            dependencies: [
                "Shared",
                "UITest",
                .product(name: "Hummingbird", package: "hummingbird"),
                .product(name: "HummingbirdWebSocket", package: "hummingbird-websocket"),
            ]
        ),
        .testTarget(name: "UITestTests", dependencies: ["UITest"]),
        .testTarget(name: "HostTests", dependencies: ["Host", "UITest"]),
        .testTarget(name: "ProbeIdleTests", dependencies: ["ProbeIdle"]),
    ],
    swiftLanguageModes: [.v5]
)
