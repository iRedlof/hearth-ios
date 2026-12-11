import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// The final live test of 0.3.2 (2026-12-11, hearth-sim-qa/live-e2e-0.3.2): a Join from the
/// in-widget step, with the app in the background, started no Live Activity. The app may not start
/// one from the background, and the brain push-started only runs that did not come from the
/// iPhone. A phone run now has its activity started by push when the Join came from a widget or a
/// Live Activity key, or when no activity token for it has arrived 10 s after it started; and only
/// one activity ever shows.
@Suite struct BrainLivePushStartTests {
    /// Registered with alerts and push-to-start, and no Live Activity token (the app is in the
    /// background), as the sim was.
    static let backgroundPhone = PushFixtures.device()

    static func run(via: BrainCommandVia?) async throws -> RuntimeHarness {
        let h = try await RuntimeHarness.auto(acceptMode: .lastTwoMinutes, run: false)
        try await h.setUpPushes([Self.backgroundPhone])
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        #expect(try await h.phoneCommand(.join, via: via).outcome == "finished")
        return h
    }

    static func starts(_ h: RuntimeHarness) async -> [SentPush] {
        await h.pushesSent().filter { $0.event == "start" }
    }

    @Test(arguments: [BrainCommandVia.widget, .liveActivity])
    func aJoinFromAWidgetOrALiveActivityKeyIsStartedByPush(_ via: BrainCommandVia) async throws {
        let h = try await Self.run(via: via)
        defer { h.cleanup() }
        await h.runFor(5)
        let started = await Self.starts(h)
        #expect(started.count == 1, "at the run's first reading: the app in the background cannot start it")
        #expect(started.first?.token == PushFixtures.start)
        #expect(started.first?.priority == "10")
    }

    /// A Join from the app itself: the app starts the activity, so the brain waits for its token.
    @Test func aJoinFromTheAppWaitsForItsOwnActivity() async throws {
        let h = try await Self.run(via: .card)
        defer { h.cleanup() }
        await h.runFor(5)
        #expect(await Self.starts(h).isEmpty)
        try await h.runtime.pushes.register(PushFixtures.device(activities: [PushFixtures.activity]))
        await h.runFor(31)
        let sent = await h.pushesSent()
        #expect(await Self.starts(h).isEmpty, "the app's own activity came: never a second")
        #expect(sent.last?.token == PushFixtures.activity && sent.last?.event == "update")
    }

    /// The fallback: no activity token 10 s after the run started (a Shortcut, an app that was sent
    /// to the background at once, a `via` the brain does not know): it is started by push, at the
    /// 10 s wake, once.
    @Test(arguments: [BrainCommandVia.card, .intent, nil] as [BrainCommandVia?])
    func noTokenTenSecondsAfterTheStartIsStartedByPush(_ via: BrainCommandVia?) async throws {
        let h = try await Self.run(via: via)
        defer { h.cleanup() }
        await h.runFor(5)
        #expect(await Self.starts(h).isEmpty, "within the grace: the app may still start it")
        await h.runFor(LivePushStartPolicy.tokenGrace - 5 + 1)
        #expect(await Self.starts(h).count == 1, "woken at the grace's end, not at the next reading")
        await h.runFor(120)
        #expect(await Self.starts(h).count == 1, "once")
    }

    /// The phone's own token arrives after the brain's push-start (two activities on the phone):
    /// nothing is started again; both tokens are updated until the app ends the extra
    /// (`CpLiveAdoption.duplicates`), and its token leaves the registration.
    @Test func aLateLocalTokenAfterAPushStartNeverStartsASecond() async throws {
        let h = try await Self.run(via: .widget)
        defer { h.cleanup() }
        await h.runFor(5)
        #expect(await Self.starts(h).count == 1)
        try await h.runtime.pushes.register(PushFixtures.device(activities: [PushFixtures.activity,
                                                                             PushFixtures.otherActivity]))
        await h.runFor(31)
        #expect(await Self.starts(h).count == 1)
        try await h.runtime.pushes.register(PushFixtures.device(activities: [PushFixtures.activity]))
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(31)
        let last = try #require(await h.pushesSent().last)
        #expect(last.token == PushFixtures.activity)
        #expect(try last.contentState().phase == .offer)
        #expect(await Self.starts(h).count == 1)
    }

    @Test func thePolicy() {
        let iphone = BrainRequestSource.iphone.rawValue
        let start = t0
        #expect(LivePushStartPolicy.startsByPush(source: iphone, retied: false, via: .widget, startedAt: start, now: start))
        #expect(LivePushStartPolicy.startsByPush(source: iphone, retied: false, via: .liveActivity, startedAt: start, now: start))
        #expect(!LivePushStartPolicy.startsByPush(source: iphone, retied: false, via: .card, startedAt: start, now: start + 9))
        #expect(LivePushStartPolicy.startsByPush(source: iphone, retied: false, via: .card, startedAt: start, now: start + 10))
        #expect(LivePushStartPolicy.startsByPush(source: iphone, retied: true, via: nil, startedAt: start, now: start))
        #expect(LivePushStartPolicy.startsByPush(source: BrainRequestSource.dashboard.rawValue, retied: false, via: nil,
                                                 startedAt: start, now: start))
    }
}
