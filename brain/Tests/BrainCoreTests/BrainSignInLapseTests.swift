import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// F-98a/F-98b: charging while the sign-in lapses. The card stays (Charging + the warning, the last
/// numbers), goes stale 30 min after the last GOOD read, keeps the warning after signing in again
/// until a good reading, ends at 60 min with no good reading (dismissed at once, logged), and an
/// owed end is neither paid nor dropped while lapsed.
@Suite struct BrainSignInLapseTests {
    static func lastState(_ h: RuntimeHarness) async throws -> (state: [String: Any], aps: [String: Any]) {
        let push = try #require(await BrainLiveReadsTests.liveUpdates(h).last)
        return (try #require(push.aps["content-state"] as? [String: Any]), push.aps)
    }

    static func ends(_ h: RuntimeHarness) async -> [SentPush] {
        await h.pushesSent().filter { $0.token == PushFixtures.activity && $0.event == "end" }
    }

    /// A phone run, charging (one good read), then the session lapses and signing in again fails.
    static func chargingThenLapsed() async throws -> (RuntimeHarness, checkedAt: Double) {
        let h = try await BrainRunPushTests.phoneRun()
        h.stub.setDefault(.userStatus, .http(200, body: BrainLiveReadsTests.chargingInLine))
        h.stub.setDefault(.chargingDetail, .http(200, body: BrainLiveReadsTests.detail(kwh: 2.5, kw: 6.6)))
        await h.runFor(31)
        let checked = try #require(try await Self.lastState(h).state["checkedAt"] as? Double)
        h.stub.setDefault(.userStatus, .http(401, body: ""))
        h.stub.setDefault(.login, .http(401, body: ""))
        await h.runFor(60)
        #expect(await h.runtime.session.isLive == false)
        return (h, checked)
    }

    /// The lapsed push goes stale 30 min after the last good read (ActivityKit's `stale-date`).
    @Test func aLapsedPushGoesStaleFromTheLastGoodRead() async throws {
        let (h, checked) = try await Self.chargingThenLapsed()
        defer { h.cleanup() }
        let (state, aps) = try await Self.lastState(h)
        #expect(state["signInLapsed"] as? Bool == true)
        let lastGood = Date(timeIntervalSinceReferenceDate: checked)
        #expect(aps["stale-date"] as? Int == Int(lastGood.addingTimeInterval(CP_LIVE_BRAIN_STALE_SECONDS).timeIntervalSince1970))
    }

    /// A lapse that never recovers: at 60 min with no good reading the card ends, dismissed at once,
    /// with the reason logged; nothing is pushed after.
    @Test func aLapseThatNeverRecoversEndsTheCardAtTheCap() async throws {
        let (h, _) = try await Self.chargingThenLapsed()
        defer { h.cleanup() }
        #expect(await Self.ends(h).isEmpty)
        await h.runFor(CP_LIVE_LAPSE_CAP_SECONDS)
        let ends = await Self.ends(h)
        #expect(ends.count == 1, "ended once: \(ends.count)")
        #expect(ends.first?.aps["dismissal-date"] as? Int == 0, "gone at once (F-68)")
        #expect(h.logs.lines.contains { $0.contains("lapsed 60 min with no good reading") }, "the reason is logged")
        let pushes = await h.pushesSent().count
        await h.runFor(1800)
        #expect(await h.pushesSent().count == pushes, "nothing after")
    }

    /// Signed in again: the warning stays until the first good reading; then it goes. And when that
    /// reading shows the charge ended during the lapse, the card ends as any run's end.
    @Test func signedInAgainTheWarningStaysUntilAGoodReadingThatMayEndTheCharge() async throws {
        let (h, _) = try await Self.chargingThenLapsed()
        defer { h.cleanup() }
        h.stub.setDefault(.login, StubChargePoint.signInReply(9))
        h.stub.setDefault(.userStatus, .http(503, body: "")) // signed in, but no good reading yet
        await h.runtime.signInNow(requestId: UUID())
        #expect(await h.runtime.session.isLive)
        let view = try #require(await h.runtime.phoneView(at: h.clock.now()))
        #expect(view.signInLapsed && view.liveContent?.signInLapsed == true, "kept until a good reading")
        // The charge ended during the lapse: the first good reading shows nothing live.
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        await h.runFor(600)
        #expect(await h.runtime.signInLapsedSinceRead == false, "a good reading clears it")
        #expect(await h.runtime.runRecord == nil, "the run ended")
        #expect(await Self.ends(h).count == 1, "the card ended with it")
    }

    /// A deliberate sign-out with nothing charging (F-98a: the lapse applies only while charging):
    /// an owed end is paid as before, signed out or not.
    @Test func signedOutWithNothingChargingAnOwedEndIsPaidAsBefore() async throws {
        let h = try await BrainOwedLiveEndTests.pushStartedThenLeft(try await BrainOwedLiveEndTests.make())
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(401, body: ""))
        h.stub.setDefault(.login, .http(401, body: ""))
        await h.runFor(310)
        #expect(await h.runtime.session.isLive == false)
        #expect(await h.runtime.phoneView(at: h.clock.now())?.signInLapsed == false, "not charging: no lapse")
        try await BrainOwedLiveEndTests.registers(h, startedAt: t0)
        await h.runFor(60)
        #expect(await BrainOwedLiveEndTests.ends(h).count == 1, "paid, as before")
    }

    /// An end owed (a push-started activity left before its token came); the owner charges (no run,
    /// no token yet, so the debt stands); then the sign-in lapses and the phone registers its token:
    /// while lapsed and charging the debt is neither paid nor dropped; after the sign-in, the next
    /// good reading pays it.
    @Test func anOwedEndWaitsOutALapsedChargeAndIsPaidAfter() async throws {
        let h = try await BrainOwedLiveEndTests.pushStartedThenLeft(try await BrainOwedLiveEndTests.make())
        defer { h.cleanup() }
        #expect(BrainOwedLiveEndTests.owedExists(h))
        h.stub.setDefault(.userStatus, .http(200, body: BrainLiveReadsTests.chargingInLine))
        h.stub.setDefault(.chargingDetail, .http(200, body: BrainLiveReadsTests.detail(kwh: 2.5, kw: 6.6)))
        await h.runFor(310)
        #expect(BrainOwedLiveEndTests.owedExists(h), "no token yet: the debt stands")
        h.stub.setDefault(.userStatus, .http(401, body: ""))
        h.stub.setDefault(.login, .http(401, body: ""))
        await h.runFor(310)
        #expect(await h.runtime.session.isLive == false)
        #expect(await h.runtime.phoneView(at: h.clock.now())?.signInLapsed == true, "charging: lapsed")
        try await BrainOwedLiveEndTests.registers(h, startedAt: t0)
        await h.runFor(600)
        #expect(await BrainOwedLiveEndTests.ends(h).isEmpty, "not paid while lapsed")
        #expect(BrainOwedLiveEndTests.owedExists(h), "and never dropped")
        h.stub.setDefault(.login, StubChargePoint.signInReply(9))
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        await h.runtime.signInNow(requestId: UUID())
        await h.runFor(310)
        #expect(await BrainOwedLiveEndTests.ends(h).count == 1, "paid after the sign-in and a good reading")
        #expect(!BrainOwedLiveEndTests.owedExists(h))
    }

    /// Only a reading that MAPPED ends the warning: a 200 ChargePoint answers with nothing the
    /// mapping reads keeps it.
    @Test func onlyAMappedReadingEndsTheWarning() async throws {
        let (h, _) = try await Self.chargingThenLapsed()
        defer { h.cleanup() }
        #expect(await h.runtime.signInLapsedSinceRead)
        h.stub.setDefault(.login, StubChargePoint.signInReply(9))
        h.stub.setDefault(.userStatus, .http(200, body: "not json"))
        await h.runtime.signInNow(requestId: UUID())
        await h.runFor(120)
        #expect(await h.runtime.signInLapsedSinceRead, "a reading that did not map is no good reading")
        h.stub.setDefault(.userStatus, .http(200, body: BrainLiveReadsTests.chargingInLine))
        let reads = h.stub.count(.userStatus)
        await h.runFor(600)
        #expect(h.stub.count(.userStatus) > reads, "read again")
        #expect(await h.runtime.signInLapsedSinceRead == false, "a mapped one is: \(h.logs.lines.suffix(6))")
    }

    /// The lapse survives a restart, counted from the LAST GOOD READ (kept in run.json): the
    /// restarted brain (no reading, still signed out) ends the card at that read + 60 min, once, says
    /// why, and clears the kept time, so a second restart sends no other end.
    @Test func theCapStillAppliesAfterARestartFromTheLastGoodRead() async throws {
        let (h, checked) = try await Self.chargingThenLapsed()
        defer { h.cleanup() }
        let lastGood = Date(timeIntervalSinceReferenceDate: checked)
        let kept = try #require(await h.runtime.runRecord?.lapseCheckedAt, "the last good read is kept")
        #expect(abs(kept.timeIntervalSince(lastGood)) < 1, "the last good read, not when the lapse was seen")
        let restarted = try await h.restarted()
        await restarted.runtime.tick()
        #expect(await restarted.runtime.runRecord?.lapseCheckedAt == kept)
        // Just before the cap from the last good read: not yet.
        let early = lastGood.addingTimeInterval(CP_LIVE_LAPSE_CAP_SECONDS - 30).timeIntervalSince(restarted.clock.now())
        await restarted.runFor(early)
        #expect(await Self.ends(restarted).isEmpty, "not before the cap")
        await restarted.runFor(60)
        let ends = await Self.ends(restarted)
        #expect(ends.count == 1, "ended at the last good read + 60 min: \(ends.count)")
        #expect(ends.last?.aps["dismissal-date"] as? Int == 0)
        #expect(restarted.logs.lines.contains { $0.contains("lapsed 60 min with no good reading") })
        #expect(await restarted.runtime.runRecord?.lapseCheckedAt == nil, "cleared once ended")
        // A second restart, still signed out: no other end.
        let again = try await restarted.restarted()
        await again.runtime.tick()
        await again.runFor(CP_LIVE_LAPSE_CAP_SECONDS)
        #expect(await Self.ends(again).isEmpty, "never a second end")
    }
}
