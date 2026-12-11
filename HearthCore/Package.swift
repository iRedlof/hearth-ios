// swift-tools-version:6.0
import PackageDescription

// Foundation-only core shared by the iPhone app (through HearthKit) and the Linux
// Hearth Brain server: the ChargePoint client, parsers, engine and session policy,
// plus the Home Assistant REST client. No UI framework may be imported here, so
// this package builds and tests on Linux (`swift test --package-path HearthCore`).
let package = Package(
    name: "HearthCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "HearthCore", targets: ["HearthCore"]),
        // Test fixtures shared by HearthCoreTests and HearthKitTests (public HearthCore API only).
        // Never linked by an app or by brain/, which use the HearthCore product alone.
        .library(name: "HearthCoreTestSupport", targets: ["HearthCoreTestSupport"]),
    ],
    targets: [
        .target(name: "HearthCore"),
        .target(name: "HearthCoreTestSupport", dependencies: ["HearthCore"]),
        // The brain's 0.3 wire fixtures, copied from brain/Tests/Fixtures/wire-0.3 (a test keeps the
        // copy identical), so this package's tests read them on their own.
        .testTarget(name: "HearthCoreTests", dependencies: ["HearthCore", "HearthCoreTestSupport"],
                    resources: [.copy("Fixtures")]),
    ]
)
