// swift-tools-version:6.0
import PackageDescription

// Hearth Brain: the Linux server (Home Assistant add-on) that watches the owner's ChargePoint
// waitlist. Watch-only in phase 1. It links the Foundation-only HearthCore package by path, never
// HearthKit (UI) or HearthCoreTestSupport. Server dependencies (Hummingbird, SQLite.swift) are added
// by the tasks that first use them.
let package = Package(
    name: "HearthBrain",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "HearthBrain", targets: ["HearthBrain"]),
        .library(name: "BrainCore", targets: ["BrainCore"]),
    ],
    dependencies: [
        .package(path: "../HearthCore"),
    ],
    targets: [
        .target(name: "BrainCore", dependencies: [
            .product(name: "HearthCore", package: "HearthCore"),
        ]),
        .executableTarget(name: "HearthBrain", dependencies: ["BrainCore"]),
        .testTarget(name: "BrainCoreTests", dependencies: ["BrainCore"]),
    ]
)
