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
        #expect(alerts.compactMap(BrainAutoOffOfferTests.title) == ["Drive now · MG-29"], "one alert for the accept and its hold")
        #expect(alerts.first.flatMap(BrainAutoOffOfferTests.body)
            == "Spot held · plug in by \(ActionAlerts.clockTime(holdEnds, in: losAngeles)) · no snoozes left")
        #expect(alerts.first?.headers["apns-collapse-id"] == "cp.accepted")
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
        #expect(titles == ["Your turn again", "Drive now · MG-29"], "\(titles)")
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

/// The follow-up's shared copy (2026-12-17, Android matches): Drive now in place of the accept's
/// alert, and an Auto-off offer that became ChargePoint's pass.
@Suite struct BrainDriveNowAndMissedOfferTests {
    static func pushes(_ h: RuntimeHarness, _ prefix: String) async -> [SentPush] {
        await h.pushesSent().filter { $0.pushType == "alert" && BrainAutoOffOfferTests.title($0)?.hasPrefix(prefix) == true }
    }

    @Test func driveNowAfterARefusedSnoozeHasNoNoSnoozesLine() async throws {
        let h = try await BrainOneAlertPerEventTests.autoRun(.rightAway, passSpent: false)
        defer { h.cleanup() }
        h.stub.setDefault(.snooze, .http(200, body: StubActionBodies.declined))
        let holdEnds = BrainOneAlertPerEventTests.offerThenHold(h, offerSeconds: 900, holdSeconds: 300)
        await h.runFor(6 * 60)
        #expect(h.stub.count(.snooze) == 1, "Auto tried the hold's snooze")
        let drive = await Self.pushes(h, "Drive now")
        #expect(drive.count == 1)
        #expect(drive.first.flatMap(BrainAutoOffOfferTests.body)
            == "Spot held · plug in by \(ActionAlerts.clockTime(holdEnds, in: losAngeles))", "the snooze failed: not 'no snoozes left'")
        #expect(drive.first?.headers["apns-collapse-id"] == "cp.accepted", "in place of the accept's alert")
    }

    /// Auto off: the first offer goes unanswered, ChargePoint keeps you in line on its 30-min pass.
    @Test func autoOffOfferThatBecomesAPassIsToldOnce() async throws {
        let h = try await BrainRunPushTests.phoneRun([PushFixtures.device()])
        defer { h.cleanup() }
        await h.runFor(31)
        let offered = h.clock.now()
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: offered, secondsLeft: 120)))
        await h.runFor(200)
        // The deadline passed a minute ago: ChargePoint's own 30-min pass, starting then.
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.snoozed(now: h.clock.now(), secondsLeft: 1740)))
        await h.runFor(10 * 60)

        let missed = await Self.pushes(h, "Offer missed")
        #expect(missed.count == 1)
        #expect(missed.first.flatMap(BrainAutoOffOfferTests.body) == "You're still in line at \(BrainActionsTests.location.title).")
        #expect(missed.first?.aps["interruption-level"] as? String == "time-sensitive")
        #expect(await h.runtime.runRecord != nil, "still in line: the run goes on")
        #expect(h.stub.count(.accept) == 0 && h.stub.count(.snooze) == 0)
    }

    @Test func autoOnOfferThatBecomesAPassKeepsAndroidsNote() async throws {
        let h = try await BrainRunPushTests.phoneRun([PushFixtures.device()], acceptMode: .lastTwoMinutes, auto: true)
        defer { h.cleanup() }
        h.stub.setDefault(.accept, .http(200, body: StubActionBodies.declined))
        await h.runFor(31)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 150)))
        await h.runFor(230)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.snoozed(now: h.clock.now(), secondsLeft: 1740)))
        await h.runFor(5 * 60)
        let missed = await Self.pushes(h, "Offer missed")
        #expect(missed.count == 1)
        #expect(missed.first.flatMap(BrainAutoOffOfferTests.body)?.hasPrefix("The offer ran out at ") == true,
                "Auto on: Android's own words")
    }
}
