import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore
import Testing
@testable import BrainCore

/// The held spot's snooze (incident 2026-12-09, brain 0.2.8): ChargePoint's offer token carried a
/// character outside the URL-unreserved set, so the brain refused to read the hold's snoozes left
/// ("the offer token is not usable in a request"), Auto decided without them and told the owner to
/// drive now, and the hold lapsed unsnoozed. The iPhone percent-encodes the token into the path
/// (`CpOwnedHTTP`'s `.allowance`, `cpPathComponent`); the brain must send that same request.
@Suite struct BrainHoldSnoozeTests {
    /// A base64-shaped token (`+`, `/`, `=`) and one longer than the old 512-character bound.
    static let tokens: [(raw: String, path: String)] = [
        ("q1W2+e3R/t4Y5u==", "q1W2%2Be3R%2Ft4Y5u%3D%3D"),
        (String(repeating: "Ab9-", count: 150), String(repeating: "Ab9-", count: 150)),
    ]

    @Test(arguments: 0..<tokens.count)
    func aHeldSpotIsSnoozedWhateverTheTokenLooksLike(index: Int) async throws {
        let (token, path) = Self.tokens[index]
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        let times = CallTimes(h)
        h.stub.setDefault(.snoozeDetail, .http(200, body: StubActionBodies.snoozeDetail(left: 1, token: token)))
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 600,
                                                                             token: token)))
        await h.runFor(40)
        #expect(h.stub.count(.accept) == 1)

        let held = h.clock.now()
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: held, secondsLeft: 600, token: token)))
        await h.runFor(530)

        #expect(h.stub.count(.snooze) == 1, "the hold is snoozed once, as on the iPhone")
        #expect(times.times(.snooze).first == held + 480)
        #expect(await h.runtime.runRecord?.run.snoozeUsed == true)
        let details = h.stub.requests(.snoozeDetail)
        #expect(!details.isEmpty)
        for detail in details {
            let sent = try #require(detail.request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) })
            #expect(sent.percentEncodedPath.hasSuffix("/community/get_notification_detail/" + path),
                    "the iPhone's own request: the token percent-encoded as one path segment")
        }
        #expect(!h.logs.lines.contains { $0.contains("couldn't read the snoozes left") })
        #expect(!h.logs.lines.contains { $0.contains("not usable in a request") })
        #expect(!h.logs.lines.contains { $0.contains(token) }, "the token never reaches a log line")
        #expect(try await h.autoRows().map(\.command) == ["accept", "snooze"])
        #expect(try await h.autoRows().allSatisfy { $0.outcome == "finished" })
    }

    /// Auto's own snoozes-left read refused with a 401: once a new session is signed in, the read
    /// is made again (as `lapse` promises its caller), not remembered as unreadable for the hold.
    @Test func aHoldWhoseSnoozeReadWasRefusedWith401IsSnoozedOnceSignedInAgain() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 600)))
        await h.runFor(40)
        #expect(h.stub.count(.accept) == 1)

        // The hold's first reading: the phone view's read, then Auto's, both refused.
        let logins = h.stub.count(.login)
        h.stub.script(.snoozeDetail, [.http(401, body: "{}"), .http(401, body: "{}")])
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: h.clock.now(), secondsLeft: 600)))
        await h.runFor(530)

        #expect(h.stub.count(.login) == logins + 1, "one new sign-in")
        #expect(h.stub.count(.snooze) == 1)
        #expect(!h.logs.lines.contains { $0.contains("couldn't read the snoozes left") })
        #expect(try await h.autoRows().map(\.command) == ["accept", "snooze"])
    }
}
