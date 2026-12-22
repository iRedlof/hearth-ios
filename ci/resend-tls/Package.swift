// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "ResendTLS", platforms: [.iOS(.v17), .macOS(.v14)], products: [.library(name: "ResendTLS", targets: ["ResendTLS"])],
                      targets: [.target(name: "ResendTLS"), .testTarget(name: "ResendTLSTests", dependencies: ["ResendTLS"])])
