// swift-tools-version:6.0
import PackageDescription
// Throwaway: the re-send test alone, so it also builds for the iOS Simulator (HearthCoreTests uses Process).
let package = Package(name: "Resend", platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "Resend", targets: ["Resend"])],
    dependencies: [.package(path: "../../HearthCore")],
    targets: [.target(name: "Resend"),
              .testTarget(name: "ResendTests", dependencies: ["Resend", .product(name: "HearthCore", package: "HearthCore")])])
