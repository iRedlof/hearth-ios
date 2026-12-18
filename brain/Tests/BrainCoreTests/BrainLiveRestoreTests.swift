import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// QA-08 (2026-12-16, production): the Live Activity disappeared mid-charge (19:53:41 the phone
/// registered with no activity token) and nothing brought it back for 3.5 h. An app update ends an
/// app's Live Activities ("Stopping uninstalled activity", reproduced on the Simulator), and the
/// brain, which had pushed to that activity, went on "updating" an activity the phone no longer
/// had. Now an activity the phone had and lost mid-run is started again by push, once per run.
///
/// Review rulings (PR #203, F-57): a loss is a registration with no activity token that stands
/// `LiveRestorePolicy.grace` or more with no newer one naming an activity, so #204's replace (the app
/// ends the brain's activity, registers with none, then the new one's token moments later) never
/// starts a duplicate; and the
/// once-a-run mark is kept in run.json, so a restart never brings back one the owner swiped away.
@Suite struct BrainLiveRestoreTests {
    /// A Join from the app, whose own activity's token the phone registered.
    static func runWithActivity() async throws -> RuntimeHarness {
        let h = try await RuntimeHarness.auto(acceptMode: .lastTwoMinutes, run: false)
        try await h.setUpPushes([PushFixtures.device(activities: [PushFixtures.activity])])
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        #expect(try await h.phoneCommand(.join, via: .card).outcome == "finished")
        await h.runFor(31)
        #expect(await h.pushesSent().contains { $0.token == PushFixtures.activity }, "the phone's activity was pushed")
        return h
    }

    static func starts(_ h: RuntimeHarness) async -> [SentPush] {
        await h.pushesSent().filter { $0.event == "start" }
    }

    /// One registration from the phone, now, with `activities` (none: its activity is gone).
    /// `start: nil` registers without the push-to-start token AND clears the kept one (since QA-47
    /// a registration that only leaves it out keeps it).
    static func registers(_ h: RuntimeHarness, _ activities: [String] = [],
                          start: String? = PushFixtures.start) async throws {
        try await h.runtime.pushes.register(PushFixtures.device(start: start, activities: activities, at: h.clock.now()),
                                            merge: PushRegistrationMerge(clears: start == nil ? [.pushToStart] : []))
    }

    /// A genuine loss: two registrations with no activity token, 12 s apart.
    static func loses(_ h: RuntimeHarness, start: String? = PushFixtures.start) async throws {
        try await registers(h, start: start)
        await h.runFor(12)
        try await registers(h, start: start)
    }

    // MARK: - The loss

    @Test func aLostActivityIsStartedAgainOnceByPush() async throws {
        let h = try await Self.runWithActivity()
        defer { h.cleanup() }
        #expect(await Self.starts(h).isEmpty)

        try await Self.loses(h)
        await h.runFor(31)
        let started = await Self.starts(h)
        #expect(started.count == 1, "the run's activity is back on the phone, once")
        #expect(started.first?.token == PushFixtures.start)
        #expect(h.logs.lines.contains { $0.contains("starting it again by push") })
    }

    /// Ruling F-57 (a): one registration with no activity token, then silence for the grace (the app
    /// sends the same body again only on a change or once a day): exactly one restore.
    @Test func oneEmptyRegistrationThatStaysForTheGraceIsRestoredOnce() async throws {
        let h = try await Self.runWithActivity()
        defer { h.cleanup() }
        try await Self.registers(h)
        h.clock.advance(9)
        await h.runtime.pushRunState()
        #expect(await Self.starts(h).isEmpty, "9 s after it: not yet")
        h.clock.advance(1)
        await h.runtime.pushRunState()
        #expect(await Self.starts(h).count == 1, "10 s of silence: started")
        await h.runFor(10 * 60)
        #expect(await Self.starts(h).count == 1, "exactly once")
    }

    /// Ruling F-57 (b), #204's sequence: an empty registration, then the new activity's token 3 s
    /// later. No restore; the new activity gets the run's state.
    @Test func aTokenThreeSecondsAfterTheEmptyRegistrationStartsNothing() async throws {
        let h = try await Self.runWithActivity()
        defer { h.cleanup() }
        try await Self.registers(h)
        await h.runtime.pushRunState()
        h.clock.advance(3)
        try await Self.registers(h, [PushFixtures.otherActivity])
        await h.runtime.pushRunState()
        await h.runFor(10 * 60)
        #expect(await Self.starts(h).isEmpty)
        #expect(await h.pushesSent().contains { $0.token == PushFixtures.otherActivity && $0.event == "update" })
    }

    /// Ruling F-57 (c): the token comes only at 11 s, after the restore at 10 s. The restore
    /// happened once; the token arriving, and anything later, starts no second one.
    @Test func aTokenAfterTheGraceFollowsOneRestoreAndNoSecond() async throws {
        let h = try await Self.runWithActivity()
        defer { h.cleanup() }
        try await Self.registers(h)
        h.clock.advance(10)
        await h.runtime.pushRunState()
        #expect(await Self.starts(h).count == 1, "restored at 10 s")
        h.clock.advance(1)
        try await Self.registers(h, [PushFixtures.otherActivity])
        await h.runtime.pushRunState()
        await h.runFor(10 * 60)
        #expect(await h.pushesSent().contains { $0.token == PushFixtures.otherActivity && $0.event == "update" },
                "the restored activity's token gets the run's state")
        #expect(await Self.starts(h).count == 1, "no second start when its token comes")
        try await Self.registers(h)
        await h.runFor(10 * 60)
        #expect(await Self.starts(h).count == 1, "nor later: once a run")
    }

    /// Two in a row, but the first under the grace ago: not yet. Once the grace has passed: started.
    @Test func twoRegistrationsWithinTheGraceWaitForIt() async throws {
        let h = try await Self.runWithActivity()
        defer { h.cleanup() }
        try await Self.registers(h)
        h.clock.advance(3)
        try await Self.registers(h)
        h.clock.advance(6)   // 9 s after the first
        await h.runtime.pushRunState()
        #expect(await Self.starts(h).isEmpty, "9 s after the first: not yet")
        h.clock.advance(1.5)
        await h.runtime.pushRunState()
        #expect(await Self.starts(h).count == 1, "10.5 s after the first: started")
    }

    /// #204's replace: the app ends the brain's activity and starts its own. The phone registers with
    /// no token (twice, with a push between), then the new activity's token moments later. Nothing is
    /// started; the new activity gets the run's state.
    @Test func theAppReplacingItsActivityStartsNoDuplicate() async throws {
        let h = try await Self.runWithActivity()
        defer { h.cleanup() }
        try await Self.registers(h)
        await h.runtime.pushRunState()
        h.clock.advance(2)
        try await Self.registers(h)
        await h.runtime.pushRunState()
        h.clock.advance(2)
        try await Self.registers(h, [PushFixtures.otherActivity])
        await h.runtime.pushRunState()
        await h.runFor(10 * 60)

        #expect(await Self.starts(h).isEmpty, "no push-to-start: the phone has its own activity")
        #expect(await h.pushesSent().contains { $0.token == PushFixtures.otherActivity && $0.event == "update" },
                "the new activity is updated")
    }

    // MARK: - Once a run

    /// Lost again (the owner swiped the restored one away): it is not started a second time.
    @Test func itIsRestoredOncePerRun() async throws {
        let h = try await Self.runWithActivity()
        defer { h.cleanup() }
        try await Self.loses(h)
        await h.runFor(31)
        try await Self.registers(h, [PushFixtures.otherActivity])
        await h.runFor(31)
        try await Self.loses(h)
        await h.runFor(120)
        #expect(await Self.starts(h).count == 1, "once")
    }

    /// The brain restarted after the restore: the mark is in run.json, so the activity the owner
    /// then swipes away is not brought back.
    @Test func aRestartKeepsTheOnce() async throws {
        let h = try await Self.runWithActivity()
        defer { h.cleanup() }
        try await Self.loses(h)
        await h.runFor(31)
        #expect(await Self.starts(h).count == 1)
        let run = try String(decoding: Data(contentsOf: h.file("run.json")), as: UTF8.self)
        #expect(run.contains("\"liveRestored\":true"), "kept in run.json")

        let again = try await h.restarted()
        try await Self.registers(again, [PushFixtures.otherActivity])
        await again.runFor(31)
        #expect(await again.pushesSent().contains { $0.token == PushFixtures.otherActivity }, "the run goes on")
        try await Self.loses(again)
        await again.runFor(120)
        #expect(await Self.starts(again).isEmpty, "not brought back after the restart")
    }

    /// Without a push-to-start token there is nothing to start it with: nothing is sent.
    @Test func withoutAPushToStartTokenNothingIsStarted() async throws {
        let h = try await Self.runWithActivity()
        defer { h.cleanup() }
        try await Self.loses(h, start: nil)
        await h.runFor(31)
        #expect(await Self.starts(h).isEmpty)
    }

    // MARK: - No run, no restore

    @Test func nothingAfterLeave() async throws {
        let h = try await Self.runWithActivity()
        defer { h.cleanup() }
        h.stub.script(.userStatus, [.http(200, body: StubActionBodies.waiting)])
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        #expect(try await h.phoneCommand(.leave).outcome == "finished")
        #expect(await h.runtime.runRecord == nil)
        try await Self.loses(h)
        await h.runFor(10 * 60)
        #expect(await Self.starts(h).isEmpty)
    }

    @Test func nothingAfterAFinishedRun() async throws {
        let h = try await Self.runWithActivity()
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.charging))
        await h.runFor(31)
        h.stub.setDefault(.userStatus, .http(200, body: BrainRunPushTests.plugOut))
        await h.runFor(31)
        #expect(await h.runtime.runRecord == nil, "charging finished ends the run")
        try await Self.loses(h)
        await h.runFor(10 * 60)
        #expect(await Self.starts(h).isEmpty)
    }

    /// The owner's Forget (sign-out) ends the run: nothing is started.
    @Test func nothingAfterSignOut() async throws {
        let h = try await Self.runWithActivity()
        defer { h.cleanup() }
        try await h.runtime.forgetCredentials()
        #expect(await h.runtime.runRecord == nil)
        try await Self.loses(h)
        await h.runFor(10 * 60)
        #expect(await Self.starts(h).isEmpty)
    }

    /// Signed out for a while (ChargePoint ended the session; the sign-in cannot reach it): nothing
    /// is pushed, so nothing is started.
    @Test func nothingWhileSignedOut() async throws {
        let h = try await Self.runWithActivity()
        defer { h.cleanup() }
        h.stub.script(.userStatus, [.http(401, body: "{}")])
        h.stub.setDefault(.login, .offline(.timedOut))
        await h.runFor(31)
        try await Self.loses(h)
        await h.runFor(120)
        #expect(await h.runtime.runRecord != nil, "the run goes on")
        #expect(await Self.starts(h).isEmpty)
    }
}

/// The rule itself (`LiveRestorePolicy`, `ActivityLoss`) and its mark in run.json.
@Suite struct LiveRestorePolicyTests {
    static let at = Date(timeIntervalSince1970: 1_700_000_000)
    static let empty = PushFixtures.device(activities: [])
    static let showing = PushFixtures.device(activities: [PushFixtures.activity])

    @Test func aLossRunsFromTheFirstEmptyRegistrationUntilATokenComes() {
        let one = ActivityLoss.after(nil, registering: Self.empty, at: Self.at)
        #expect(one == ActivityLoss(since: Self.at))
        let again = ActivityLoss.after(one, registering: Self.empty, at: Self.at + 5)
        #expect(again == ActivityLoss(since: Self.at), "another empty one keeps the first's time")
        #expect(ActivityLoss.after(again, registering: Self.showing, at: Self.at + 6) == nil, "a token ends it")
        #expect(ActivityLoss.after(nil, registering: Self.showing, at: Self.at) == nil)
    }

    @Test func aLossIsRestoredOnceItHasStoodForTheGrace() {
        #expect(LiveRestorePolicy.grace == LivePushStartPolicy.tokenGrace)
        #expect(LiveRestorePolicy.grace == 10)
        let loss = ActivityLoss(since: Self.at)
        #expect(!LiveRestorePolicy.restores(loss, now: Self.at + 9.999))
        #expect(LiveRestorePolicy.restores(loss, now: Self.at + 10))
        #expect(LiveRestorePolicy.restores(loss, now: Self.at + 3600))
        #expect(!LiveRestorePolicy.restores(nil, now: Self.at + 3600), "no loss, no restore")
    }

    @Test func theRestoreMarkRoundTripsAndOlderFilesReadWithout() throws {
        let record = RunRecord(run: CpRun(armed: true), startedAt: Self.at, source: "iphone", device: "iphone",
                               deviceId: PushFixtures.deviceA)
        let plain = String(decoding: try JSONEncoder().encode(record), as: UTF8.self)
        #expect(!plain.contains("liveRestored"), "left out until set: the file is as before")
        #expect(try JSONDecoder().decode(RunRecord.self, from: Data(plain.utf8)).liveRestored == false)

        let restored = record.restoringLive()
        let decoded = try JSONDecoder().decode(RunRecord.self, from: JSONEncoder().encode(restored))
        #expect(decoded == restored && decoded.liveRestored)
        #expect(restored.with(liveStampedAt: Self.at).with(track: RunTrack(phase: "WAITING"))
            .tied(to: PushFixtures.deviceB).liveRestored, "every copy keeps it")
    }
}
