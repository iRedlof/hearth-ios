import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// The run's lifecycle (`trackLine`) at its edges, end to end against the stub ChargePoint and
/// stub APNs: a live session is never "out of line", a hold's plug-in is not ended by empty
/// readings before its deadline, a Leave that was sent is not told back as "Out of the waitlist",
/// and a restart or an upgrade from 0.2.15 sends no duplicate or stale note.
@Suite struct BrainLineTrackEdgeTests {
    static let session = 987_654

    /// In line at the run's charger in `phase`, the window `start`...`start + duration` (epoch s),
    /// with a live charging session when `charging`.
    static func line(_ phase: String, start: Int, duration: Int, charging: Bool = false) -> String {
        let session = charging ? #""charging":{"state":"in_use","sessionId":\#(Self.session)},"# : ""
        return #"{"user_status":{\#(session)"waitlist":{"state":{"state":"\#(phase)","startTimeUTC":\#(start),"#
            + #""duration":\#(duration),"deviceId":16235001,"portNo":1,"token":"T0K3N"},"#
            + #""stations":\#(StubAutoBodies.stations)}}}"#
    }

    /// A live charging session while the waitlist says NOT_QUEUED.
    static let chargingNotQueued =
        #"{"user_status":{"charging":{"state":"in_use","sessionId":\#(session)},"waitlist":{"state":"NOT_QUEUED"}}}"#

    private func alertTitles(_ h: RuntimeHarness) async -> [String] {
        await h.pushesSent().filter { $0.pushType == "alert" }
            .compactMap { ($0.aps["alert"] as? [String: Any])?["title"] as? String }
    }

    // MARK: - A live session is in line (#1)

    @Test func aSessionWithANotQueuedWaitlistDoesNotEndTheRun() async throws {
        let h = try await BrainRunPushTests.phoneRun(acceptMode: .rightAway, auto: true)
        defer { h.cleanup() }
        await h.runFor(60)
        h.stub.setDefault(.userStatus, .http(200, body: Self.chargingNotQueued))
        await h.runFor(300)

        #expect(await h.runtime.runRecord != nil, "charging: the run goes on")
        let titles = await alertTitles(h)
        #expect(!titles.contains("Out of the waitlist"), "\(titles)")
    }

    /// Plugged in at 5:07 for a 5:08 deadline, and the first reading with the session is
    /// CHARGING_FAULT at 5:09: no "Hold missed" (the run is still armed at that reading).
    @Test func aChargingFaultAfterThePlugInDeadlineIsNoMissedHold() async throws {
        let h = try await BrainRunPushTests.phoneRun(acceptMode: .rightAway, auto: true)
        defer { h.cleanup() }
        h.stub.setDefault(.snoozeDetail, .http(200, body: StubActionBodies.snoozeDetail(left: 0)))
        let start = Int(h.clock.now().timeIntervalSince1970) - 60
        h.stub.setDefault(.userStatus, .http(200, body: Self.line("PENDING_PLUG_IN", start: start, duration: 180)))
        await h.runFor(150)
        h.stub.setDefault(.userStatus, .http(200, body: Self.line("CHARGING_FAULT", start: start, duration: 180,
                                                                  charging: true)))
        await h.runFor(120)

        let titles = await alertTitles(h)
        #expect(!titles.contains("Hold missed"), "\(titles)")
        #expect(!titles.contains("Out of the waitlist"), "\(titles)")
        #expect(await h.runtime.runRecord != nil, "charging: the run goes on")
    }

    // MARK: - Empty readings at plug-in (#2)

    /// A hold, then empty readings before the session shows: neither ended nor told while its
    /// deadline is ahead. Once the deadline passes, Android's rule: two empty readings end it,
    /// with "Hold ran out".
    @Test func emptyReadingsDuringAHoldBeforeItsDeadlineNeitherEndNorAlert() async throws {
        let h = try await BrainRunPushTests.phoneRun(acceptMode: .rightAway, auto: true)
        defer { h.cleanup() }
        h.stub.setDefault(.snoozeDetail, .http(200, body: StubActionBodies.snoozeDetail(left: 0)))
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: h.clock.now(), secondsLeft: 600)))
        await h.runFor(60)
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        await h.runFor(300)

        var titles = await alertTitles(h)
        #expect(!titles.contains("Out of the waitlist"), "\(titles)")
        #expect(!titles.contains("Hold ran out"), "\(titles)")
        #expect(await h.runtime.runRecord != nil, "the hold's deadline is ahead: the run goes on")

        await h.runFor(600)
        titles = await alertTitles(h)
        #expect(await h.runtime.runRecord == nil, "past the deadline, still empty: the run is over")
        #expect(titles.filter { $0 == "Hold ran out" }.count == 1, "\(titles)")
        #expect(!titles.contains("Out of the waitlist"), "\(titles)")
    }

    // MARK: - A Leave that was sent (#5)

    @Test func aLeaveSentWithAnUnclearReplyIsNotToldBackAsOutOfTheWaitlist() async throws {
        let h = try await BrainRunPushTests.phoneRun(acceptMode: .rightAway, auto: true)
        defer { h.cleanup() }
        await h.runFor(60)
        h.stub.setDefault(.leave, .http(500, body: "{}"))
        h.stub.script(.userStatus, [.http(200, body: StubActionBodies.waiting)])
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        #expect(try await h.phoneCommand(.leave).outcome == "failed")
        #expect(h.stub.count(.leave) == 1)
        await h.runFor(120)

        #expect(await h.runtime.runRecord == nil, "out of line: the run is over")
        let titles = await alertTitles(h)
        #expect(!titles.contains("Out of the waitlist"), "the phone that left is not told it left: \(titles)")
    }

    // MARK: - A snooze sent with an unclear reply

    /// Auto's snooze of the hold may have reached ChargePoint: the empty line after it is the
    /// snooze's doing, so the run ends at once with "You lost your place", not a late "Hold ran out".
    @Test func anAutoSnoozeWithAnUnclearReplyEndsWithLostYourPlace() async throws {
        let h = try await BrainRunPushTests.phoneRun(acceptMode: .rightAway, auto: true)
        defer { h.cleanup() }
        h.stub.setDefault(.snoozeDetail, .http(200, body: StubActionBodies.snoozeDetail(left: 1)))
        h.stub.setDefault(.snooze, .http(500, body: "{}"))
        // Auto snoozes 2 min before the deadline: 30 s from now.
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: h.clock.now(), secondsLeft: 150)))
        await h.runFor(50)
        #expect(h.stub.count(.snooze) == 1)
        #expect(await h.runtime.runRecord?.track.lastAct == CP_ACT_SNOOZE)
        try await Self.emptyLineEndsWithLostPlace(h)
    }

    @Test func aManualSnoozeWithAnUnclearReplyEndsWithLostYourPlace() async throws {
        let h = try await BrainRunPushTests.phoneRun(acceptMode: .rightAway, auto: false)
        defer { h.cleanup() }
        h.stub.setDefault(.snoozeDetail, .http(200, body: StubActionBodies.snoozeDetail(left: 1)))
        h.stub.setDefault(.snooze, .http(500, body: "{}"))
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(40)
        #expect(try await h.phoneCommand(.autoOn).outcome == "finished")
        #expect(try await h.phoneCommand(.snooze, minutes: 15).note == CP_ACTION_UNCERTAIN)
        #expect(await h.runtime.runRecord?.track.lastAct == CP_ACT_SNOOZE)
        try await Self.emptyLineEndsWithLostPlace(h)
    }

    private static func emptyLineEndsWithLostPlace(_ h: RuntimeHarness) async throws {
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        await h.runFor(120)
        #expect(await h.runtime.runRecord == nil, "the hold's deadline is ahead, but the snooze emptied the line")
        let titles = await h.pushesSent().filter { $0.pushType == "alert" }
            .compactMap { ($0.aps["alert"] as? [String: Any])?["title"] as? String }
        #expect(titles.contains("You lost your place"), "\(titles)")
        #expect(!titles.contains("Hold ran out"), "\(titles)")
    }

    // MARK: - A phase this build does not know

    /// A hold past its deadline, then a phase this build does not know: not the run's phase, and
    /// no "Hold missed"; the hold is still what later readings are judged against.
    @Test func anUnknownPhaseIsNotTracked() async throws {
        let h = try await BrainRunPushTests.phoneRun(acceptMode: .rightAway, auto: true)
        defer { h.cleanup() }
        h.stub.setDefault(.snoozeDetail, .http(200, body: StubActionBodies.snoozeDetail(left: 0)))
        let start = Int(h.clock.now().timeIntervalSince1970) - 60
        h.stub.setDefault(.userStatus, .http(200, body: Self.line("PENDING_PLUG_IN", start: start, duration: 180)))
        await h.runFor(150)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.unknownPhase))
        await h.runFor(120)

        let titles = await alertTitles(h)
        #expect(!titles.contains("Hold missed"), "\(titles)")
        #expect(await h.runtime.runRecord?.track.phase == "PENDING_PLUG_IN")
        #expect(await h.runtime.runRecord != nil)
    }

    // MARK: - Restarts and the upgrade from 0.2.15 (#3, #7)

    /// "Hold missed" was told, then the brain restarted: the saved notice and phase send no second.
    @Test func aRestartAfterAMissedHoldSendsNoSecondNote() async throws {
        let first = try await BrainRunPushTests.phoneRun(acceptMode: .rightAway, auto: true)
        defer { first.cleanup() }
        first.stub.setDefault(.snoozeDetail, .http(200, body: StubActionBodies.snoozeDetail(left: 0)))
        first.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: first.clock.now(), secondsLeft: 200)))
        await first.runFor(260)
        first.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.waiting))
        await first.runFor(60)
        #expect(await alertTitles(first).filter { $0 == "Hold missed" }.count == 1)
        #expect(await first.runtime.runRecord?.track.notice.hasPrefix("missed:") == true)

        let h = try await first.restarted()
        await h.runFor(600)
        #expect(await h.runtime.runRecord != nil)
        #expect(await alertTitles(h).filter { $0 == "Hold missed" }.isEmpty)
    }

    /// The first reading after long downtime shows you waiting, after an offer whose deadline
    /// passed while the brain was down: what became of it is unknown, so no "Offer missed".
    @Test func theFirstReadingAfterLongDowntimeIsNoOfferMissed() async throws {
        let first = try await BrainRunPushTests.phoneRun(acceptMode: .lastTwoMinutes, auto: true)
        defer { first.cleanup() }
        first.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: first.clock.now(), secondsLeft: 900)))
        await first.runFor(60)
        #expect(await first.runtime.runRecord?.track.phase == "ACCEPT_PENDING")

        first.clock.advance(3600)
        let h = try await first.restarted()
        h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.waiting))
        await h.runFor(120)
        let titles = await alertTitles(h)
        #expect(!titles.contains("Offer missed"), "\(titles)")
        #expect(await h.runtime.runRecord?.run.snoozeUsed == true, "the unseen pass is still spent")
    }

    /// A run.json from 0.2.15 written mid-offer (no `track`): the offer was already announced, so
    /// the upgrade announces it no second time.
    @Test func anUpgradeMidOfferSendsNoSecondOfferPush() async throws {
        let first = try await BrainRunPushTests.phoneRun(acceptMode: .lastTwoMinutes, auto: true)
        defer { first.cleanup() }
        first.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: first.clock.now(), secondsLeft: 900)))
        await first.runFor(60)
        #expect(await first.runtime.runRecord?.run.offerPushed == true)
        #expect(first.logs.lines.filter { $0.contains("Auto alert: Your turn") }.count == 1)
        try Self.dropTrack(first.file("run.json"))

        let h = try await first.restarted()
        await h.runFor(120)
        #expect(await h.runtime.runRecord?.track.phase == "ACCEPT_PENDING", "the reading records the phase")
        #expect(await h.runtime.runRecord?.run.offerPushed == true)
        #expect(!h.logs.lines.contains { $0.contains("Auto alert: Your turn") }, "announced once, before the upgrade")
    }

    /// Rewrites `file` as 0.2.15 wrote it: no `track` key.
    static func dropTrack(_ file: URL) throws {
        var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect(json["track"] != nil)
        json["track"] = nil
        try JSONSerialization.data(withJSONObject: json).write(to: file)
    }
}
