import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// QA-49 (sandbox E2E 0.3.31): a Live Activity the brain started by push whose activity token had
/// not come could not be ended: the end needs an activity token, so it was dropped with no line and
/// no retry, and the activity stayed on the Lock Screen. Now the end is said once ("Live Activity
/// end skipped · no activity token"), owed to that install (`owed-live-end.json`), and sent,
/// dismissed at once, the moment that install registers an activity token; it lapses after 8 h,
/// never goes to another install, and a new run on the phone clears it.
@Suite struct BrainOwedLiveEndTests {
    /// The phone: alerts and push-to-start, no activity token yet.
    static let startable = PushFixtures.device(activities: [])

    /// A widget Join started by push, then a Leave before the activity token came.
    static func pushStartedThenLeft() async throws -> RuntimeHarness {
        let h = try await RuntimeHarness.auto(acceptMode: .lastTwoMinutes, run: false)
        try await h.setUpPushes([startable])
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        #expect(try await h.phoneCommand(.join, via: .widget).outcome == "finished")
        await h.runFor(60)
        #expect(await h.pushesSent().contains { $0.token == PushFixtures.start }, "started by push")
        h.stub.script(.userStatus, [.http(200, body: StubActionBodies.waiting), .http(200, body: StubBodies.idle)])
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        _ = try await h.phoneCommand(.leave)
        await h.runFor(31)
        #expect(await h.runtime.runRecord == nil, "the Leave ended the run")
        return h
    }

    static func ends(_ h: RuntimeHarness) async -> [SentPush] {
        await h.pushesSent().filter { $0.event == "end" }
    }

    static func registersActivity(_ h: RuntimeHarness, _ token: String = PushFixtures.activity,
                                  device: String = PushFixtures.deviceA) async throws {
        try await h.runtime.pushes.register(PushFixtures.device(device, activities: [token], at: h.clock.now()))
    }

    @Test func aPushStartedActivityLeftBeforeItsTokenIsEndedWhenTheTokenComes() async throws {
        let h = try await Self.pushStartedThenLeft()
        defer { h.cleanup() }
        #expect(await Self.ends(h).isEmpty, "nothing to end it with yet")
        let lines = await h.runtime.journal.entries(since: t0 - 60, limit: 5000).entries
        let skip = try #require(lines.last { $0.kind == .push && $0.push == "liveEnd" && $0.outcome == "skipped" })
        #expect(skip.note == "no activity token")
        #expect(JournalView(timeZone: losAngeles, secrets: []).event(skip).text.hasPrefix("Live Activity end skipped"))
        #expect(FileManager.default.fileExists(atPath: h.file(OwedLiveEnd.fileName).path), "owed, on disk")

        await h.runFor(600)
        try await Self.registersActivity(h)
        let ends = await Self.ends(h)
        #expect(ends.count == 1)
        #expect(ends.first?.token == PushFixtures.activity)
        #expect(ends.first?.aps["dismissal-date"] as? Int == 0, "gone at once (F-68)")
        #expect(!FileManager.default.fileExists(atPath: h.file(OwedLiveEnd.fileName).path), "paid")
        try await Self.registersActivity(h)
        #expect(await Self.ends(h).count == 1, "never twice")
    }

    @Test func noTokenEverSendsNothingAndTheDebtLapsesAfterEightHours() async throws {
        let h = try await Self.pushStartedThenLeft()
        defer { h.cleanup() }
        await h.runFor(OwedLiveEnd.lifetime + 120)
        #expect(await Self.ends(h).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: h.file(OwedLiveEnd.fileName).path), "lapsed")
        let lines = await h.runtime.journal.entries(since: t0 - 60, limit: 5000).entries
        #expect(lines.contains { $0.push == "liveEnd" && $0.note == "owed end cleared · lapsed after 8 h" })
        try await Self.registersActivity(h)
        #expect(await Self.ends(h).isEmpty, "a token after the lapse ends nothing")
    }

    @Test func aNewRunOnThePhoneClearsTheDebtAndIsNotEnded() async throws {
        let h = try await Self.pushStartedThenLeft()
        defer { h.cleanup() }
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.waiting))
        #expect(try await h.phoneCommand(.join).outcome == "finished")
        #expect(await h.runtime.runRecord != nil)
        #expect(!FileManager.default.fileExists(atPath: h.file(OwedLiveEnd.fileName).path), "cleared by the new run")
        // The phone's own activity for the new run registers its token: it is updated, not ended.
        try await Self.registersActivity(h, PushFixtures.otherActivity)
        await h.runFor(60)
        let sent = await h.pushesSent()
        #expect(!sent.contains { $0.event == "end" }, "the new run is not ended")
        #expect(sent.contains { $0.token == PushFixtures.otherActivity && $0.event == "update" })
    }

    @Test func theDebtSurvivesARestartAndGoesOnlyToItsOwnInstall() async throws {
        let h = try await Self.pushStartedThenLeft()
        defer { h.cleanup() }
        let again = try await h.restarted()
        await again.runtime.tick()
        // Another install registering an activity token is not owed anything.
        try await Self.registersActivity(again, PushFixtures.otherActivity, device: PushFixtures.deviceB)
        #expect(await Self.ends(again).isEmpty, "never sent to another install")
        try await Self.registersActivity(again)
        let ends = await Self.ends(again)
        #expect(ends.count == 1 && ends.first?.token == PushFixtures.activity)
    }

    @Test func aPhoneWithItsActivityTokenIsEndedAtOnceAsBefore() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        await h.runFor(31)
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        _ = try await h.phoneCommand(.leave)
        await h.runFor(31)
        #expect(await Self.ends(h).count == 1)
        #expect(!FileManager.default.fileExists(atPath: h.file(OwedLiveEnd.fileName).path), "nothing owed")
    }
}
