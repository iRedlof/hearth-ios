import XCTest
@testable import HearthCore

/// Hearth Brain's golden `phone` views (brain/Tests/BrainCoreTests/Fixtures/phone/) decode with
/// HearthCore's own types, so a change here that breaks the brain's wire fails here first. Any
/// change to the wire of `CpProviderReading`, `CpState` or `CpSnapshot` bumps the brain's
/// `BrainPhoneView.version` and rewrites the fixtures.
final class BrainPhoneFixtureTests: XCTestCase {
    private struct PhoneWire: Decodable {
        let version: Int
        let state: CpState
        let display: CpSnapshot
        let observedAt: Date
    }

    private static let expected: Set<String> = ["not-queued", "waiting-3", "accept-pending", "pending-plug-in",
                                                 "pass", "charging-fault", "charging"]

    private var directory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("brain/Tests/BrainCoreTests/Fixtures/phone", isDirectory: true)
    }

    func testEveryBrainPhoneFixtureDecodesAsVersionOne() throws {
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        XCTAssertEqual(Set(files.map { $0.deletingPathExtension().lastPathComponent }), Self.expected)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        for file in files {
            let phone = try decoder.decode(PhoneWire.self, from: Data(contentsOf: file))
            XCTAssertEqual(phone.version, 1, file.lastPathComponent)
            XCTAssertNotNil(phone.state.location, file.lastPathComponent)
            // The state survives this package's own wire unchanged.
            XCTAssertEqual(try JSONDecoder().decode(CpState.self, from: JSONEncoder().encode(phone.state)), phone.state,
                           file.lastPathComponent)
        }
    }
}
