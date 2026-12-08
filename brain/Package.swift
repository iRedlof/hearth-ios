// swift-tools-version:6.1
import PackageDescription

// Hearth Brain: the Linux server (Home Assistant add-on) that watches the owner's ChargePoint
// waitlist. Watch-only in phase 1. It links the Foundation-only HearthCore package by path, never
// HearthKit (UI) or HearthCoreTestSupport. Server dependencies are added by the tasks that first use them:
// SQLite.swift (event store, Task 4); Hummingbird (HTTP API, Task 6).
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
    ],
    targets: [
        // The kernel clock-error read behind the NTP gate (Swift's Glibc module has no sys/timex.h).
        .target(name: "CBrainClock"),
        .target(name: "BrainCore", dependencies: [
            "CBrainClock",
            .product(name: "HearthCore", package: "HearthCore"),
            .product(name: "SQLite", package: "SQLite.swift"),
        ]),
        .executableTarget(name: "HearthBrain", dependencies: ["BrainCore"]),
        .testTarget(name: "BrainCoreTests", dependencies: [
            "BrainCore",
            .product(name: "SQLite", package: "SQLite.swift"),
        ]),
    ]
)
