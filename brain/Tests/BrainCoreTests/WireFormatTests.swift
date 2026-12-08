import Foundation
import Logging
import Testing
@testable import BrainCore

/// The small contracts under the API: date strings, the store's at-most-once requests, and the
/// swift-log bridge's redaction.
@Suite struct WireFormatTests {
    private func encoded(_ date: Date, in zone: String) throws -> String {
        let data = try BrainJSON.encoder(timeZone: try #require(TimeZone(identifier: zone))).encode([date])
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String]).first ?? ""
    }

    @Test func datesAlwaysCarryANumericOffset() throws {
        #expect(try encoded(t0, in: "UTC") == "2026-12-08T17:00:00+00:00", "never Z")
        #expect(try encoded(t0, in: "GMT") == "2026-12-08T17:00:00+00:00")
        #expect(try encoded(t0, in: "America/Los_Angeles") == "2026-12-08T09:00:00-08:00")
        #expect(try encoded(t0, in: "Asia/Kolkata") == "2026-12-08T22:30:00+05:30")
        let july = Date(timeIntervalSince1970: 1_783_000_000) // 2026-07-02, daylight time in Los Angeles
        #expect(try encoded(july, in: "America/Los_Angeles").hasSuffix("-07:00"))
        // Sub-second times are cut to whole seconds, never rounded up into the next one.
        #expect(try encoded(t0 + 0.999, in: "UTC") == "2026-12-08T17:00:00+00:00")
        #expect(try encoded(t0, in: "UTC").wholeMatch(of: isoWithOffset) != nil)
    }

    @Test func storeAcceptsARequestIdOnce() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        let id = UUID()
        #expect(try await h.store.receive(id: id, source: "dashboard", command: "signIn",
                                          label: "Received from Dashboard", at: t0))
        #expect(try await h.store.receive(id: id, source: "iphone", command: "signIn",
                                          label: "Received from iPhone", at: t0 + 1) == false)
        try await h.store.append(.requestFinished(id: id, outcome: "finished", note: "Signed in"), at: t0 + 2)
        #expect(try await h.store.receive(id: id, source: "dashboard", command: "signIn",
                                          label: "Received from Dashboard", at: t0 + 3) == false)
        // A step or finish for a request that is over is refused: the row stays as it ended.
        try await h.store.append(.requestStep(id: id, label: "Late", detail: nil, tone: "plain"), at: t0 + 4)
        try await h.store.append(.requestFinished(id: id, outcome: "failed", note: "Late"), at: t0 + 5)
        let row = try #require(try await h.store.requests(filter: nil, limit: 5).first)
        #expect(row.steps.map(\.label) == ["Received from Dashboard"])
        #expect(row.outcome == "finished" && row.note == "Signed in" && row.source == "dashboard")
        #expect(try await h.store.totals(day: t0).requests == 1)
    }

    @Test func swiftLogLinesAreRedactedThroughTheRelay() async {
        let secrets = SecretRegistry()
        await secrets.add(credentials: [apiSecret])
        let capture = LogCapture()
        let relay = LogRelay()
        let logger = relay.logger(label: "server", level: .info)
        logger.info("Server started with \(apiSecret)", metadata: ["error": "\(apiSecret)"])
        logger.debug("below the level")
        relay.finish()
        await relay.run(into: BrainLog(secrets: secrets, clock: ManualClock(t0), sink: capture.sink))
        #expect(capture.lines.count == 1)
        let line = capture.lines.first ?? ""
        #expect(line.contains("[INFO] [server] Server started with [redacted]"))
        #expect(line.contains("error=[redacted]"))
        #expect(!line.contains(apiSecret))
    }
}
