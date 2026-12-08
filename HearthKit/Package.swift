// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "HearthKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "HearthKit", targets: ["HearthKit"]),
    ],
    dependencies: [
        // Foundation-only core (ChargePoint engine/client/parsers, HA client) that the
        // Linux Hearth Brain server links too. HearthKit re-exports it.
        .package(path: "../HearthCore"),
    ],
    targets: [
        // Pure, UI-free logic ported from the Android app: the Home Assistant client,
        // the Car model + parsing, and the Car Beacon view-model. Builds and unit-tests
        // on macOS via `swift test` (no iOS Simulator runtime required).
        .target(
            name: "HearthKit",
            dependencies: [.product(name: "HearthCore", package: "HearthCore")],
            resources: [.process("Resources")]
        ),
        .testTarget(
            name: "HearthKitTests",
            dependencies: [
                "HearthKit",
                .product(name: "HearthCore", package: "HearthCore"),
                .product(name: "HearthCoreTestSupport", package: "HearthCore"),
            ],
            // The brain's phone-view wire samples (Phase 2 Task 6b's goldens join them).
            resources: [.copy("Fixtures")]
        ),
    ]
)
