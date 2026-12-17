import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// QA-20 and QA-22 (QA sweep 2026-12-16).
/// - QA-20: one event, two alerts a second apart. Prod 12-16 18:34:43/44 (and 12-14 21:34:03/04):
///   Auto accepted the second offer ("Your turn again", the pass spent), so the phone got
///   "Accepted … I'll take the next step", and at the next reading the engine's "🚗 Drive now" for
///   the same hold. With the pass spent the next step is always Drive now: it is the one alert.
/// - QA-22: `joinAuto` logged "joined, Auto Auto is on".
@Suite struct BrainOneAlertPerEventTests {
    static func titles(_ h: RuntimeHarness) async -> [String] {
        await h.pushesSent().filter { $0.pushType == "alert" }.compactMap(BrainAutoOffOfferTests.title)
    }

    /// A run on Auto (alert pushes only), its pass spent when `passSpent`.
    static func autoRun(_ mode: CpAcceptMode, passSpent: Bool) async throws -> RuntimeHarness {
        let h = try await BrainRunPushTests.phoneRun([PushFixtures.device()], acceptMode: mode, auto: true)
        if passSpent {
            let started = try #require(await h.runtime.runRecord?.startedAt)
            _ = await h.runtime.keepRun(started: started) {
                var run = $0
                run.snoozeUsed = true
                return run
            }
        }
        await h.runFor(31)
        return h
    }

    /// Whether ChargePoint has taken the accept (the stub's responders may not call the stub).
    final class Accepted: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        var value: Bool { lock.withLock { done } }
        func set() { lock.withLock { done = true } }
    }

    /// ChargePoint offers, and once accepted holds the spot until `holdSeconds` from then.
    static func offerThenHold(_ h: RuntimeHarness, offerSeconds: Int, holdSeconds: Int = 1800) -> Date {
        let now = h.clock.now()
        let offer = StubAutoBodies.offer(now: now, secondsLeft: offerSeconds)
        let held = StubAutoBodies.held(now: now, secondsLeft: holdSeconds)
        let accepted = Accepted()
        h.stub.respond(.userStatus) { _ in .http(200, body: accepted.value ? held : offer) }
        h.stub.respond(.accept) { _ in
            accepted.set()
            return .http(200, body: StubActionBodies.acknowledged)
        }
        return Date(timeIntervalSince1970: TimeInterval(StubAutoBodies.deadlineMs(now: now, secondsLeft: holdSeconds)) / 1000)
    }

    @Test func anAcceptWithThePassSpentIsOneDriveNow() async throws {
        let h = try await Self.autoRun(.rightAway, passSpent: true)
        defer { h.cleanup() }
        let holdEnds = Self.offerThenHold(h, offerSeconds: 900)
        await h.runFor(5 * 60)

        #expect(h.stub.count(.accept) == 1)
        let alerts = await h.pushesSent().filter { $0.pushType == "alert" }
        #expect(alerts.compactMap(BrainAutoOffOfferTests.title) == ["🚗 Drive now"], "one alert for the accept and its hold")
        #expect(alerts.first.flatMap(BrainAutoOffOfferTests.body)
            == "Spot held — plug in by \(ActionAlerts.clockTime(holdEnds, in: losAngeles)). No snooze left.")
        #expect(await h.runtime.runRecord?.run.drivePushed == true, "the engine's own Drive now is spent")
    }

    /// Production's 12-16 sequence: "Your turn again" announced, accepted in the last 2 minutes.
    @Test func theSecondOfferAcceptedInTheLastTwoMinutesIsTwoAlertsNotThree() async throws {
        let h = try await Self.autoRun(.lastTwoMinutes, passSpent: true)
        defer { h.cleanup() }
        _ = Self.offerThenHold(h, offerSeconds: 600)
        await h.runFor(15 * 60)
        #expect(h.stub.count(.accept) == 1)
        let titles = await Self.titles(h)
        #expect(titles == ["Your turn again", "🚗 Drive now"], "\(titles)")
    }

    @Test func anAcceptWithASnoozeLeftStillSaysAccepted() async throws {
        let h = try await Self.autoRun(.rightAway, passSpent: false)
        defer { h.cleanup() }
        _ = Self.offerThenHold(h, offerSeconds: 900)
        await h.runFor(5 * 60)
        let titles = await Self.titles(h)
        #expect(titles == ["Accepted MG-29"], "Auto snoozes this hold later: \(titles)")
    }

    // MARK: - QA-22

    @Test func theJoinAutoLineSaysEachFactOnce() {
        let id = UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF")!
        #expect(AccountRuntime.joinAutoLine(id, from: .iphone, .finished(AutoNotes.on))
            == "joinAuto 6f9619ff-8b86-d011-b42d-00c04fc964ff from iphone: joined; Auto is on")
        #expect(AccountRuntime.joinAutoLine(id, from: .dashboard, .failed(AutoNotes.notInLine))
            == "joinAuto 6f9619ff-8b86-d011-b42d-00c04fc964ff from dashboard: joined, but Auto didn't start: "
                + AutoNotes.notInLine)
    }

    @Test func aJoinAutoLogsOneConsistentStory() async throws {
        let h = try await RuntimeHarness.auto(run: false)
        defer { h.cleanup() }
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        #expect(try await h.command(.joinAuto).outcome == "finished")
        let lines = h.logs.lines.filter { $0.contains("Run started from") || $0.contains("joinAuto ") }
        #expect(lines.count == 2, "\(lines)")
        #expect(lines.first?.contains("Run started from dashboard; Auto on") == true, "\(lines)")
        #expect(lines.last?.hasSuffix(": joined; Auto is on") == true, "\(lines)")
        #expect(!h.logs.lines.contains { $0.contains("Auto Auto") || $0.contains("Auto off") }, "\(lines)")
    }
}
