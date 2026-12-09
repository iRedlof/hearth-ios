import Foundation
import Testing
@testable import HearthCore

/// The brain-mode key origin is a wire contract between the iPhone (which reads it from a key)
/// and Hearth Brain (which writes it into the Live Activity it pushes): one encoding, here.
@Suite struct CpBrainKeyOriginTests {
    static let target = HaBrainTarget(phase: "ACCEPT_PENDING", stationIds: .value([13104611, 16235001]),
                                      deviceId: .value(16235001), port: .value(1), startMs: .null)

    @Test func keyOriginEncodingIsStable() throws {
        let origin = try #require(CpBrainKeyOrigin(scope: "scope-a", target: Self.target).encoded)
        #expect(origin.hasPrefix("hearth-brain-v1:"))
        let json = try #require(try JSONSerialization.jsonObject(
            with: Data(origin.dropFirst(CpBrainKeyOrigin.prefix.count).utf8)) as? [String: Any])
        #expect(json["scope"] as? String == "scope-a")
        let target = try #require(json["target"] as? [String: Any])
        #expect(target["phase"] as? String == "ACCEPT_PENDING")
        #expect(target["deviceId"] as? Int == 16235001)
        #expect(target["startMs"] is NSNull)
        #expect(CpBrainKeyOrigin.decode(origin) == CpBrainKeyOrigin(scope: "scope-a", target: Self.target))
    }

    @Test func anOriginWithoutTheBrainPrefixIsNotOne() {
        #expect(CpBrainKeyOrigin.decode(#"{"scope":"a","target":null}"#) == nil)
    }
}
