import Foundation
import Testing
@testable import BrainCore

/// The dashboard checks `=== null`, so a missing optional must be encoded as an explicit null.
@Suite struct RowEncodingTests {
    private func object(_ value: some Encodable) throws -> [String: Any] {
        let data = try JSONEncoder().encode(value)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private let at = Date(timeIntervalSince1970: 1_796_749_200)

    @Test func inFlightRequestEncodesNullDuration() throws {
        let row = RequestRow(id: UUID(), at: at, source: "iphone", command: "signIn", title: "Sign in now",
                             outcome: "received", durationMs: nil, note: "",
                             steps: [RequestStepRow(at: at, label: "Started", detail: nil, tone: "plain")])
        let json = try object(row)

        #expect(json["durationMs"] is NSNull)
        let steps = try #require(json["steps"] as? [[String: Any]])
        #expect(steps.first?["detail"] is NSNull)
        #expect(Set(json.keys) == ["id", "at", "source", "command", "title", "outcome", "durationMs", "note", "steps"])
    }

    @Test func liveSessionEncodesNullEnd() throws {
        let json = try object(SessionSpanRow(start: at, end: nil))
        #expect(json["end"] is NSNull)
        #expect(Set(json.keys) == ["start", "end", "endReason"])
    }

    @Test func neverSignedInEncodesNullLastSignIn() throws {
        let stats = SignInStatsRow(loginsToday: 0, failedLoginsToday: 0, logoutsToday: 0, longestEndedMin: 0,
                                   typicalMin: 0, lastSignIn: nil, sessions: [SessionSpanRow(start: at, end: nil)],
                                   marks: [])
        let json = try object(stats)

        #expect(json["lastSignIn"] is NSNull)
        let sessions = try #require(json["sessions"] as? [[String: Any]])
        #expect(sessions.first?["end"] is NSNull)
    }

    @Test func presentValuesStillEncodeAndRoundTrip() throws {
        let row = RequestRow(id: UUID(), at: at, source: "iphone", command: "signIn", title: "Sign in now",
                             outcome: "finished", durationMs: 450, note: "ok",
                             steps: [RequestStepRow(at: at, label: "Call", detail: "200", tone: "ok")])
        let json = try object(row)

        #expect(json["durationMs"] as? Int == 450)
        #expect(try JSONDecoder().decode(RequestRow.self, from: JSONEncoder().encode(row)) == row)
        let span = SessionSpanRow(start: at, end: nil)
        #expect(try JSONDecoder().decode(SessionSpanRow.self, from: JSONEncoder().encode(span)) == span)
    }
}
