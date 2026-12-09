// swift-tools-version:6.1
import PackageDescription

// Hearth Brain: the Linux server (Home Assistant add-on) that watches the owner's ChargePoint
// waitlist. Watch-only in phase 1. It links the Foundation-only HearthCore package by path, never
// HearthKit (UI) or HearthCoreTestSupport. Server dependencies are added by the tasks that first use them:
// SQLite.swift (event store, Task 4); Hummingbird, its ServiceLifecycle and swift-log (HTTP API, Task 6);
// AsyncHTTPClient, swift-nio and swift-nio-extras (the ChargePoint transport, Phase 2 Task 1b);
// APNSwift (pushes, Phase 3b).
let package = Package(
    name: "HearthBrain",
    platforms: [.macOS(.v15)],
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
        // The ChargePoint transport (ruling R20): swift-nio's HTTP client, so a cancelled call never
        // goes through FoundationNetworking's URLSessionTask.cancel(), which crashed on Linux.
        .package(url: "https://github.com/swift-server/async-http-client.git", .upToNextMinor(from: "1.37.1")),
        .package(url: "https://github.com/apple/swift-nio.git", .upToNextMinor(from: "2.105.3")),
        // NIOHTTPCompression: the limit on inflated (gzip/deflate) ChargePoint replies.
        .package(url: "https://github.com/apple/swift-nio-extras.git", .upToNextMinor(from: "1.35.4")),
        // APNs (Phase 3b): Live Activity and alert pushes over HTTP/2 with ES256 JWT, refreshed
        // every 55 min (APNSwift's own token manager). The default trait is off: the brain runs
        // the client inside its own service, not as a ServiceLifecycle service.
        .package(url: "https://github.com/swift-server-community/APNSwift.git", .upToNextMinor(from: "8.0.0"),
                 traits: []),
        // P256 for checking the owner's APNs key before it is kept (APNSwift signs with it).
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0"..<"6.0.0"),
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
            .product(name: "AsyncHTTPClient", package: "async-http-client"),
            .product(name: "NIOCore", package: "swift-nio"),
            .product(name: "NIOHTTP1", package: "swift-nio"),
            .product(name: "NIOHTTPCompression", package: "swift-nio-extras"),
            .product(name: "APNS", package: "APNSwift"),
            .product(name: "APNSCore", package: "APNSwift"),
            .product(name: "Crypto", package: "swift-crypto"),
        ]),
        .executableTarget(name: "HearthBrain", dependencies: ["BrainCore"]),
        // Fixtures/ is read from the source tree by the tests (the golden phone views), never bundled.
        .testTarget(name: "BrainCoreTests", dependencies: [
            "BrainCore",
            .product(name: "SQLite", package: "SQLite.swift"),
            .product(name: "Hummingbird", package: "hummingbird"),
            .product(name: "HummingbirdTesting", package: "hummingbird"),
            .product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
            .product(name: "AsyncHTTPClient", package: "async-http-client"),
            .product(name: "NIOCore", package: "swift-nio"),
            .product(name: "NIOHTTP1", package: "swift-nio"),
            .product(name: "NIOHTTPCompression", package: "swift-nio-extras"),
            .product(name: "APNSCore", package: "APNSwift"),
            .product(name: "Crypto", package: "swift-crypto"),
        ], exclude: ["Fixtures"]),
    ]
)
