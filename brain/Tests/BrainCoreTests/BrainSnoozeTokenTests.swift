import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore
import Testing
@testable import BrainCore

/// The held spot's snooze, incident 2026-12-09 (brain 0.2.11): after Auto accepted, the hold's
/// `get_notification_detail` answered 200, but the card said "Check snoozes", and at the deadline
/// the snooze's own re-read refused it ("no snoozes are left"), so the owner was told to drive now.
///
/// ChargePoint's `user_status` gives the offer token already percent-encoded (`%2B`, `%3D`).
/// Android (`PORTAL + "community/get_notification_detail/" + token`) and the Python daemon (fixed
/// 2026-04-25, "turning %2B into %252B ... ArgumentError") send it as given. 0.2.10 encoded it
/// again (`%` to `%25`), so ChargePoint found no offer for it, and its 200 reply carried no count.
@Suite struct BrainSnoozeTokenTests {
    static let token = StubActionBodies.encodedToken
    static let detailSuffix = "/community/get_notification_detail/" + token

    private func percentEncodedPath(_ sent: StubChargePoint.Sent) -> String {
        sent.request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.percentEncodedPath ?? ""
    }

    @Test func aHeldSpotIsSnoozedWithTheOfferTokenAsChargePointGaveIt() async throws {
        let token = Self.token
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        let times = CallTimes(h)
        h.stub.answerSnoozeDetailAsChargePoint(token: token, left: 1)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 600,
                                                                             token: token)))
        await h.runFor(40)
        #expect(h.stub.count(.accept) == 1)

        let held = h.clock.now()
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: held, secondsLeft: 600, token: token)))
        await h.runFor(60)
        let card = try #require(await h.runtime.snapshot().phone)
        #expect(card.state.snoozesLeft == 1, "the hold's own count, not \"Check snoozes\"")
        #expect(!card.display.railNotes.contains("Check snoozes"))

        await h.runFor(470)
        #expect(h.stub.count(.snooze) == 1, "the hold is snoozed once")
        #expect(times.times(.snooze).first == held + 480, "at the deadline - 2 min")
        let details = h.stub.requests(.snoozeDetail)
        #expect(!details.isEmpty)
        for detail in details {
            #expect(percentEncodedPath(detail).hasSuffix(Self.detailSuffix), "Android's request: the token as given")
        }
        #expect(!h.logs.lines.contains { $0.contains("couldn't read the snoozes left") })
        #expect(!h.logs.lines.contains { $0.contains(token) }, "the token never reaches a log line")
        #expect(try await h.autoRows().map(\.command) == ["accept", "snooze"])
        #expect(try await h.autoRows().allSatisfy { $0.outcome == "finished" })
    }

    /// The owner's own snooze of the hold: the preflight's re-read names the same offer, so
    /// ChargePoint's count lets it go (Android's admission: a count above 0).
    @Test func theOwnersSnoozeOfAHoldIsSentOnChargePointsCount() async throws {
        let h = try await RuntimeHarness.auto(run: false)
        defer { h.cleanup() }
        h.stub.answerSnoozeDetailAsChargePoint(token: Self.token, left: 1)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: h.clock.now(), secondsLeft: 600,
                                                                            token: Self.token)))
        let row = try await h.command(.snooze, minutes: 15)

        #expect(row.outcome == "finished", "\(row.note)")
        #expect(h.stub.count(.snooze) == 1)
        let detail = try #require(h.stub.requests(.snoozeDetail).last)
        #expect(percentEncodedPath(detail).hasSuffix(Self.detailSuffix))
    }

    /// Still here and Done answer with the same token: sent as ChargePoint gave it too.
    @Test func stillAndDoneSendTheTokenAsChargePointGaveIt() async throws {
        for (kind, prefix) in [(BrainCommandKind.still, "/community/process_rehold/1/"),
                               (.done, "/community/process_rehold/0/")] {
            let h = try await RuntimeHarness.auto(run: false)
            defer { h.cleanup() }
            h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.prompt(fault: false, token: Self.token)))

            let row = try await h.command(kind)

            #expect(row.outcome == "finished", "\(kind): \(row.note)")
            let sent = try #require(h.stub.actionRequests.first)
            #expect(percentEncodedPath(sent).hasSuffix(prefix + Self.token), "\(kind)")
        }
    }

    /// A detail reply with no count is logged by its shape only, key paths and value types, so
    /// the next incident shows what ChargePoint sent without a value or token in the log.
    @Test func aDetailWithoutACountIsLoggedByItsShapeOnly() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        let secret = "SECRET-tok%2Ben"
        h.stub.setDefault(.snoozeDetail, .http(200, body:
            #"{"status":0,"response":{"token":"\#(secret)","subscriberQueueState":"PENDING_PLUG_IN"}}"#))
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: h.clock.now(), secondsLeft: 600,
                                                                            token: secret)))
        await h.runFor(60)

        let line = try #require(h.logs.lines.first { $0.contains("snooze detail has no count") })
        #expect(line.contains("response.remainingSnoozeCount: expected integer, absent"), "\(line)")
        #expect(line.contains("response.token:string"), "\(line)")
        #expect(line.contains("status:number"), "\(line)")
        #expect(!line.contains("SECRET") && !line.contains("PENDING_PLUG_IN"), "no value: \(line)")
    }
}
