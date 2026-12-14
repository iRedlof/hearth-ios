import Foundation
import Testing
@testable import HearthKit

/// The stored page record's App Group shape (`LightsPageStore` in Shared): a JSON object with
/// `page` and `onSignature`. A record that doesn't decode is cleared by the store, never guessed.
@Suite("The Lights page record survives the App Group in a fixed JSON shape")
struct LightsPageStateCodingTests {
    @Test func roundTripsThroughJSON() throws {
        let state = LightsPageState(page: 3, onSignature: "light.desk,light.porch")
        let data = try JSONEncoder().encode(state)
        #expect(try JSONDecoder().decode(LightsPageState.self, from: data) == state)
    }

    @Test func emptySignatureRoundTrips() throws {
        let state = LightsPageState(page: 0, onSignature: "")
        #expect(try JSONDecoder().decode(LightsPageState.self, from: JSONEncoder().encode(state)) == state)
    }

    @Test func decodesTheStoredShape() throws {
        let data = Data(#"{"page":1,"onSignature":"light.desk"}"#.utf8)
        #expect(try JSONDecoder().decode(LightsPageState.self, from: data) == .init(page: 1, onSignature: "light.desk"))
    }

    @Test func unreadableRecordFailsToDecode() {
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(LightsPageState.self, from: Data(#"{"page":"two"}"#.utf8))
        }
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(LightsPageState.self, from: Data("not json".utf8))
        }
    }
}
