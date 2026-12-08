// swift-tools-version:6.1
import PackageDescription

// Hearth Brain: the Linux server (Home Assistant add-on) that watches the owner's ChargePoint
// waitlist. Watch-only in phase 1. It links the Foundation-only HearthCore package by path, never
// HearthKit (UI) or HearthCoreTestSupport. Server dependencies are added by the tasks that first use them:
// SQLite.swift (event store, Task 4); Hummingbird, its ServiceLifecycle and swift-log (HTTP API, Task 6).
let package = Package(
    name: "HearthBrain",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "HearthBrain", targets: ["HearthBrain"]),
        .library(name: "BrainCore", targets: ["BrainCore"]),
    ],
    dependencies: [
        .package(path: "../HearthCore"),
        // SwiftToolchainCSQLite embeds the Swift project's SQLite build, so macOS and the Linux
        // add-on run the same SQLite and the image needs no system libsqlite3.
        .package(
            url: "https://github.com/stephencelis/SQLite.swift.git",
            .upToNextMinor(from: "0.15.5"),
            traits: ["SwiftToolchainCSQLite"]
        ),
        // The internal JSON API (Task 6). ServiceLifecycle is Hummingbird's own lifecycle
        // package, named directly for the service group and the SIGTERM/SIGINT sequence.
        .package(url: "https://github.com/hummingbird-project/hummingbird.git", .upToNextMinor(from: "2.29.0")),
        .package(url: "https://github.com/swift-server/swift-service-lifecycle.git", .upToNextMinor(from: "2.13.0")),
        .package(url: "https://github.com/apple/swift-log.git", .upToNextMinor(from: "1.17.2")),
    ],
    targets: [
        // The kernel clock-error read behind the NTP gate (Swift's Glibc module has no sys/timex.h).
        .target(name: "CBrainClock"),
        .target(name: "BrainCore", dependencies: [
            "CBrainClock",
            .product(name: "HearthCore", package: "HearthCore"),
            .product(name: "SQLite", package: "SQLite.swift"),
            .product(name: "Hummingbird", package: "hummingbird"),
            .product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
            .product(name: "UnixSignals", package: "swift-service-lifecycle"),
            .product(name: "Logging", package: "swift-log"),
        ]),
        .executableTarget(name: "HearthBrain", dependencies: ["BrainCore"]),
        .testTarget(name: "BrainCoreTests", dependencies: [
            "BrainCore",
            .product(name: "SQLite", package: "SQLite.swift"),
            .product(name: "Hummingbird", package: "hummingbird"),
            .product(name: "HummingbirdTesting", package: "hummingbird"),
            .product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
        ]),
    ]
)
