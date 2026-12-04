// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Scout",
    platforms: [.macOS(.v14), .tvOS(.v17), .iOS(.v17)],
    products: [
        // Injected into the app under test via SIMCTL_CHILD_DYLD_INSERT_LIBRARIES.
        .library(name: "ScoutProbe", type: .dynamic, targets: ["Probe"]),
        .executable(name: "scout-host", targets: ["Host"]),
    ],
    dependencies: [
        .package(url: "https://github.com/hummingbird-project/hummingbird.git", from: "2.0.0"),
        .package(url: "https://github.com/hummingbird-project/hummingbird-websocket.git", from: "2.0.0"),
    ],
    targets: [
        .target(name: "Shared"),
        // ObjC constructor that boots the Swift probe when the dylib is loaded.
        .target(name: "ProbeLoader"),
        .target(name: "Probe", dependencies: ["Shared", "ProbeLoader"]),
        .executableTarget(
            name: "Host",
            dependencies: [
                "Shared",
                .product(name: "Hummingbird", package: "hummingbird"),
                .product(name: "HummingbirdWebSocket", package: "hummingbird-websocket"),
            ]
        ),
    ],
    swiftLanguageModes: [.v5]
)
