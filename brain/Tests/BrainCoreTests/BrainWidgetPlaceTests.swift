import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// 0.3.23: a new place in line reaches the widget by itself, within WidgetKit's budget (at most one
/// place-only push per 15 min and 16 a day; offers and command results are never rationed), and the
/// Live Activity is pushed only when what it shows changes. Stub ChargePoint and stub APNs.
@Suite struct BrainWidgetPlaceTests {
    static let phone = PushFixtures.device(activities: [PushFixtures.activity], widget: PushFixtures.widget)

    static func place(_ n: Int) -> StubChargePoint.Reply { .http(200, body: #"{"positionInline":\#(n)}"#) }

    /// A phone run in line whose join pushes have gone.
    static func inLine() async throws -> RuntimeHarness {
        let h = try await BrainRunPushTests.phoneRun([phone], runCadence: .production)
        await h.runFor(31)
        return h
    }

    static func widgetPushes(_ h: RuntimeHarness) async -> Int { await BrainWidgetPushTests.widgetPushes(h) }

    // MARK: - The widget

    @Test func aNewPlaceInLinePushesTheWidgetsOnceWithinFiveMinutes() async throws {
        let h = try await Self.inLine()
        defer { h.cleanup() }
        let before = await Self.widgetPushes(h)
        h.stub.setDefault(.inlineStatus, Self.place(2))
        await h.runFor(301 + 60)
        #expect(await Self.widgetPushes(h) == before + 1, "the place read at its 5-min pace, then one push")

        await h.runFor(900)
        #expect(await Self.widgetPushes(h) == before + 1, "the same place read again: nothing")
    }

    @Test func placePushesWaitOutTheirGapAndTheLatestPlaceGoes() async throws {
        let h = try await Self.inLine()
        defer { h.cleanup() }
        let times = CallTimes(h)
        h.stub.setDefault(.inlineStatus, Self.place(2))
        await h.runFor(361)
        let before = await Self.widgetPushes(h)
        let pushedAt = try #require(times.times(.inlineStatus).first, "the place read that found 2")

        h.stub.setDefault(.inlineStatus, Self.place(1))
        await h.runFor((pushedAt + 899).timeIntervalSince(h.clock.now()))
        #expect(await Self.widgetPushes(h) == before, "a second place within 15 min waits")
        await h.runFor(61)
        #expect(await Self.widgetPushes(h) == before + 1, "and goes at the first reading after the gap")
    }

    @Test func placePushesStopAtSixteenADayButAnOfferStillGoes() async throws {
        let h = try await Self.inLine()
        defer { h.cleanup() }
        let counter = Counter()
        // A new place at every place read, all day.
        h.stub.respond(.inlineStatus) { _ in Self.place(max(1, 500 - counter.next())) }
        let before = await Self.widgetPushes(h)
        // The push loop sends as it goes (here: a drain every minute), so no push collapses into another.
        for _ in 0..<(6 * 60) {
            await h.runFor(60)
            _ = await h.pushesSent()
        }
        let capped = await Self.widgetPushes(h)
        #expect(capped == before + 16, "16 place-only pushes, then none for the day (\(capped - before))")

        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(61)
        let offered = await Self.widgetPushes(h)
        #expect(offered == capped + 1, "an offer is never rationed")
    }

    @Test func aPlaceCarriedByAStatePushSpendsNoPlacePush() async throws {
        let h = try await Self.inLine()
        defer { h.cleanup() }
        let before = await Self.widgetPushes(h)
        // The place and the phase change in the same reading: one push carries both.
        h.stub.setDefault(.inlineStatus, Self.place(1))
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(61)
        #expect(await Self.widgetPushes(h) == before + 1)
        await h.runFor(600)
        #expect(await Self.widgetPushes(h) == before + 1, "the place it carried is not pushed again")
    }

    // MARK: - The Live Activity: only on a visible change

    @Test func theLiveActivityIsPushedOnlyWhenWhatItShowsChanges() async throws {
        let h = try await Self.inLine()
        defer { h.cleanup() }
        func live() async -> [SentPush] { await h.pushesSent().filter { $0.pushType == "liveactivity" } }
        let before = await live().count

        await h.runFor(30 * 60)
        let steady = await live().dropFirst(before)
        #expect(steady.allSatisfy { $0.priority == "5" }, "nothing visible changed: only the Checked time, unhurried")
        #expect(steady.count <= 3, "at most one Checked-time refresh per 10 min (\(steady.count))")

        let quiet = await live().count
        h.stub.setDefault(.inlineStatus, Self.place(2))
        await h.runFor(301 + 60)
        let moved = await live().dropFirst(quiet)
        #expect(moved.count == 1, "the new place: one update")
        let update = try #require(moved.first)
        #expect(update.priority == "10")
        #expect(try update.contentState().place == 2)
    }
}
