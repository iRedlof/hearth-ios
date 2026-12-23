import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore
import Testing
@testable import BrainCore

/// A hold's snoozes left, as Android decides them (brain 0.2.11). A hold uses only its own live
/// count: the offer's count is never carried into it (Android `cpSnoozesNow`, "a hold uses only
/// its own live snooze count, never one carried from the offer"). A count the hold's reply leaves
/// out is unknown, not 0, so Auto still tries the snooze (Android `cpAutoDecide`'s
/// `snoozesLeft != 0`, "an unknown hold count still snoozes since admission re-reads it, only a
/// known 0 skips it"); the snooze's own re-read (admission) refuses it only on an explicit 0
/// (QA-104, 0.3.42).
@Suite struct BrainHoldSnoozeCountTests {
    /// The offer's snooze detail with the count left out.
    static let noCount = #"{"response":{"token":"\#(StubActionBodies.offerToken)"}}"#

    /// Auto accepts an offer whose snooze detail says `offerLeft`, then the hold (600 s) is seen
    /// with `holdLeft` (nil: the reply leaves the count out). Returns when the hold began.
    private func acceptThenHold(_ h: RuntimeHarness, offerLeft: Int, holdLeft: Int?) async -> Date {
        h.stub.setDefault(.snoozeDetail, .http(200, body: StubActionBodies.snoozeDetail(left: offerLeft)))
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 600)))
        await h.runFor(40)
        #expect(h.stub.count(.accept) == 1)
        let held = h.clock.now()
        h.stub.setDefault(.snoozeDetail, .http(200, body: holdLeft.map { StubActionBodies.snoozeDetail(left: $0) }
            ?? Self.noCount))
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: held, secondsLeft: 600)))
        return held
    }

    @Test func aHoldWhoseReplyLeavesOutTheCountIsStillSnoozedTwoMinutesBeforeItsDeadline() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        let times = CallTimes(h)
        let held = await acceptThenHold(h, offerLeft: 1, holdLeft: nil)
        await h.runFor(470)
        #expect(h.stub.count(.snooze) == 0, "the hold is snoozed only in its last two minutes")
        #expect(await h.runtime.snapshot().alert?.contains("Drive now") != true, "unknown is not 0: no Drive now")

        // ChargePoint's word at the snooze itself (the admission re-read) is what lets it go.
        h.stub.setDefault(.snoozeDetail, .http(200, body: StubActionBodies.snoozeDetail(left: 1)))
        await h.runFor(60)

        #expect(h.stub.count(.snooze) == 1, "one snooze")
        #expect(times.times(.snooze).first == held + 480, "at the deadline − 2 min")
        #expect(await h.runtime.runRecord?.run.snoozeUsed == true)
        #expect(try await h.autoRows().map(\.command) == ["accept", "snooze"])
        #expect(try await h.autoRows().allSatisfy { $0.outcome == "finished" })
    }

    @Test func aHoldThatSays0IsNotOverriddenByTheOffersCount() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        _ = await acceptThenHold(h, offerLeft: 1, holdLeft: 0)
        await h.runFor(600)

        #expect(h.stub.count(.snooze) == 0, "ChargePoint's own 0 for the hold wins")
        #expect(try await h.autoRows().map(\.command) == ["accept"], "no snooze is even tried")
        let alert = try #require(await h.runtime.snapshot().alert)
        #expect(alert.contains("Drive now"), "\(alert)")
        #expect(h.logs.lines.filter { $0.contains("Auto alert:") && $0.contains("Drive now") }.count == 1, "once")
    }

    @Test func anOffersZeroIsNotCarriedIntoAHoldWhoseReplyLeavesOutTheCount() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        let times = CallTimes(h)
        let held = await acceptThenHold(h, offerLeft: 0, holdLeft: nil)
        await h.runFor(470)
        #expect(await h.runtime.snapshot().alert?.contains("Drive now") != true, "the offer's 0 is not the hold's")

        h.stub.setDefault(.snoozeDetail, .http(200, body: StubActionBodies.snoozeDetail(left: 1)))
        await h.runFor(60)

        #expect(h.stub.count(.snooze) == 1)
        #expect(times.times(.snooze).first == held + 480)
    }

    /// QA-104 (0.3.42): an unknown count snoozes at admission too (only an explicit 0 refuses),
    /// so a hold whose replies never say the count is still snoozed once, at the deadline − 2 min.
    /// (0.2.11 to 0.3.41 refused it at admission and said Drive now instead.)
    @Test func aHoldWhoseRepliesNeverSayTheCountIsStillSnoozedOnce() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        let times = CallTimes(h)
        let held = await acceptThenHold(h, offerLeft: 1, holdLeft: nil)
        await h.runFor(600)

        #expect(h.stub.count(.snooze) == 1, "ChargePoint, not a guessed 0, decides the snooze")
        #expect(times.times(.snooze).first == held + 480, "at the deadline − 2 min")
        #expect(try await h.autoRows().map(\.command) == ["accept", "snooze"])
        #expect(try await h.autoRows().allSatisfy { $0.outcome == "finished" })
        #expect(await h.runtime.snapshot().alert?.contains("Drive now") != true, "the snooze landed: no Drive now")
    }

    // MARK: - A snooze that didn't land is the owner's hold (Android `postFailedNote`)

    /// How the Auto snooze goes wrong: refused by ChargePoint, unconfirmed (it may have landed),
    /// or never sent because its own re-read of the count failed.
    enum Miss: String, CaseIterable, Sendable { case refused, uncertain, unread }

    /// The alert titles pushed to the run's phone.
    private static func titles(_ h: RuntimeHarness) async -> [String] {
        await h.pushesSent().compactMap { ($0.aps["alert"] as? [String: Any])?["title"] as? String }
    }

    @Test(arguments: Miss.allCases)
    func anAutoSnoozeThatDidNotLandSaysDriveNowOnce(miss: Miss) async throws {
        let h = try await BrainRunPushTests.phoneRun(auto: true)
        defer { h.cleanup() }
        switch miss {
        case .refused:
            h.stub.setDefault(.snoozeDetail, .http(200, body: StubActionBodies.snoozeDetail(left: 1)))
            h.stub.setDefault(.snooze, .http(200, body: StubActionBodies.declined))
        case .uncertain:
            h.stub.setDefault(.snoozeDetail, .http(200, body: StubActionBodies.snoozeDetail(left: 1)))
            h.stub.setDefault(.snooze, .offline(.timedOut))
        case .unread:
            h.stub.setDefault(.snoozeDetail, .http(500, body: "{}"))
        }
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: h.clock.now(), secondsLeft: 600)))
        await h.runFor(700)

        #expect(h.stub.count(.snooze) == (miss == .unread ? 0 : 1), "a sent snooze is never sent again")
        let titles = await Self.titles(h)
        #expect(titles.filter { $0.contains("Drive now") }.count == 1, "Drive now, once: \(titles)")
        #expect(!titles.contains("Couldn't do it — your turn"), "\(titles)")
        let alert = try #require(await h.runtime.snapshot().alert)
        #expect(alert.contains("Drive now"), "\(alert)")
    }
}
