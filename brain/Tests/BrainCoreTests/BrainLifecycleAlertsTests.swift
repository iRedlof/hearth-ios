import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// Two lifecycle alerts the QA sweep found missing (2026-12-16), on a fake ChargePoint and clock:
/// - QA-10: with Auto off, an offer that ran out and took you out of the line ended the run in
///   silence (`alert=false`). Now one "Offer ran out" alert, always sent.
/// - QA-07: a session that went straight from charging to out of line (prod 12-14 and 12-16) never
///   reached `PENDING_PLUG_OUT`, so "done charging" was never said. Now "Charging done" is told
///   once per session, whichever way it ends, under the move switch.
@Suite struct BrainLifecycleAlertsTests {
    static func titles(_ h: RuntimeHarness) async -> [String] {
        await h.pushesSent().filter { $0.pushType == "alert" }.compactMap(BrainAutoOffOfferTests.title)
    }

    static func told(_ h: RuntimeHarness, _ title: String) async -> [SentPush] {
        await h.pushesSent().filter { BrainAutoOffOfferTests.title($0) == title }
    }

    // MARK: - QA-10, an offer that ran out with Auto off

    @Test func ranOutWithAutoOffIsSentWithEveryAlertSwitchOff() async throws {
        let h = try await BrainRunPushTests.phoneRun([PushFixtures.device()])
        defer { h.cleanup() }
        var settings = await h.runtime.settings
        settings.alerts = BrainAlertPrefs(CpAlertPrefs(offer: false, accepted: false, snoozed: false, second: false,
                                                       move: false))
        try await h.runtime.saveSettings(settings)
        await h.runFor(31)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 120)))
        await h.runFor(150)
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        await h.runFor(TimeInterval(RunCadence.activeRange.upperBound) + 60)

        #expect(await Self.titles(h) == ["Offer ran out"], "losing the place is never silent")
        #expect(await h.runtime.runRecord == nil)
    }

    @Test func autoOffLeavingTheLineAnotherWayStaysSilent() async throws {
        let h = try await BrainRunPushTests.phoneRun([PushFixtures.device()])
        defer { h.cleanup() }
        await h.runFor(31)
        // Waiting in line, then out of it (another phone's Leave): not an offer that ran out.
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        await h.runFor(TimeInterval(RunCadence.activeRange.upperBound) * 2 + 60)
        #expect(await h.runtime.runRecord == nil)
        let titles = await Self.titles(h)
        #expect(titles.isEmpty, "\(titles)")
    }

    @Test func autoOnRanOutKeepsItsOwnWords() async throws {
        let h = try await BrainRunPushTests.phoneRun([PushFixtures.device()], acceptMode: .lastTwoMinutes, auto: true)
        defer { h.cleanup() }
        h.stub.setDefault(.accept, .http(200, body: StubActionBodies.declined))
        await h.runFor(31)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 300)))
        await h.runFor(330)
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        await h.runFor(120)
        let titles = await Self.titles(h)
        #expect(titles.last == "Offer missed" && !titles.contains("Offer ran out"), "\(titles)")
    }

    // MARK: - QA-07, charging done

    /// The owner's 12-16 session: charging, then out of line with no `PENDING_PLUG_OUT`. Whether the
    /// car is still plugged in is not known, so no move line (2026-12-17, Android's rule), even with
    /// a move-by known.
    @Test func chargingThatEndsOutOfLineSaysChargingFinished() async throws {
        let h = try await PowerTrackTests.charging(shared: [])
        defer { h.cleanup() }
        try await h.setUpPushes([PushFixtures.device()])
        let now = h.clock.now()
        h.stub.setDefault(.chargingDetail, .http(200, body: PowerTrackTests.chargingDetail(
            now: now, elapsed: 600, kw: 6.6, points: PowerTrackTests.series(dropAt: 4000, until: 540))))
        await h.runFor(31)
        #expect(await h.runtime.phoneView(at: h.clock.now())?.chargingPower?.moveBy != nil, "a move-by is known")
        await h.runFor(20 * 60)
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        await h.runFor(60)

        #expect(await h.runtime.runRecord == nil, "charging finished ends the run")
        let done = await Self.told(h, "Charging done")
        #expect(done.count == 1)
        let body = try #require(done.first.flatMap(BrainAutoOffOfferTests.body))
        #expect(body.hasPrefix("Charging finished at ") && body.hasSuffix(".") && !body.contains("Move"), "\(body)")
        #expect(done.first?.headers["apns-collapse-id"] == "cp.doneCharging")
        #expect(done.first?.aps["interruption-level"] as? String == "time-sensitive")
        #expect(h.logs.lines.contains { $0.contains("Charging alert: Charging done") })
    }

    /// The move-by of one run's session never reaches the next run's "Charging done" (review).
    @Test func aLaterRunNeverTellsAnEarlierSessionsMoveBy() async throws {
        let h = try await PowerTrackTests.charging(shared: [])
        defer { h.cleanup() }
        try await h.setUpPushes([PushFixtures.device()])
        h.stub.setDefault(.chargingDetail, .http(200, body: PowerTrackTests.chargingDetail(
            now: h.clock.now(), elapsed: 600, kw: 6.6, points: PowerTrackTests.series(dropAt: 4000, until: 540))))
        await h.runFor(31)
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        await h.runFor(60)
        #expect(await h.runtime.runRecord == nil)

        // A second run that charges with no move-by known (its detail is not read).
        h.stub.setDefault(.chargingDetail, .http(500, body: "{}"))
        // Another session (its own id), whose detail is not read.
        let next = #"{"user_status":{"charging":{"state":"in_use","sessionId":987655}}}"#
        h.stub.setDefault(.userStatus, .http(200, body: next))
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle), .http(200, body: StubActionBodies.waiting)])
        #expect(try await h.command(.join).outcome == "finished")
        await h.runFor(31)
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        await h.runFor(60)
        #expect(await h.runtime.runRecord == nil)
        let bodies = await Self.told(h, "Charging done").map(BrainAutoOffOfferTests.body)
        #expect(bodies.count == 2 && bodies.last == "Charging finished at your charger.", "\(bodies)")
    }

    /// Plug state unknown, charger not named: "Charging finished at your charger."
    @Test func outOfLineWithNoChargerNamedSaysYourCharger() async throws {
        let h = try await BrainRunPushTests.phoneRun([PushFixtures.device()])
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.charging))
        await h.runFor(31)
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        await h.runFor(60)
        #expect(await h.runtime.runRecord == nil)
        let done = await Self.told(h, "Charging done")
        #expect(done.map(BrainAutoOffOfferTests.body) == ["Charging finished at your charger."])
    }

    @Test func plugOutThenTheEndSaysItOnce() async throws {
        let h = try await BrainRunPushTests.phoneRun([PushFixtures.device()])
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.charging))
        await h.runFor(31)
        // ChargePoint shows the session done (`PENDING_PLUG_OUT`, the session still open), then
        // the car leaves and the line empties.
        h.stub.setDefault(.userStatus, .http(200, body: Self.plugOutWithSession))
        await h.runFor(120)
        let told = await Self.told(h, "Charging done")
        #expect(told.count == 1, "said when it was done")
        #expect(told.first.flatMap(BrainAutoOffOfferTests.body) == "Move your car to free the charger.",
                "known plugged in: the move line stays")
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        await h.runFor(60)
        #expect(await h.runtime.runRecord == nil)
        #expect(await Self.told(h, "Charging done").count == 1, "and not again at the end")
    }

    /// The owner unplugged before the session ended (ChargePoint showed `DIB_PLUG_OUT`,
    /// "Unplugged"): there is no car to move, so no "Charging done" (coordinator, 2026-12-17).
    @Test(arguments: [true, false])
    func anOwnerWhoAlreadyUnpluggedIsNotTold(sessionStillOpen: Bool) async throws {
        let h = try await BrainRunPushTests.phoneRun([PushFixtures.device()])
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.charging))
        await h.runFor(31)
        h.stub.setDefault(.userStatus, .http(200, body: sessionStillOpen ? Self.unpluggedWithSession
                                                                       : StubActionBodies.prompt(fault: false)))
        await h.runFor(60)
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        await h.runFor(60)
        #expect(await h.runtime.runRecord == nil)
        #expect(await Self.told(h, "Charging done").isEmpty, "already unplugged: nothing to move")
        #expect(h.logs.lines.contains { $0.contains("Charging done") && $0.contains("already unplugged") })
    }

    /// Unplugged, then plugged back in ("Keep charging"): the session that then ends is told.
    @Test func pluggedBackInIsToldAgain() async throws {
        let h = try await BrainRunPushTests.phoneRun([PushFixtures.device()])
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.charging))
        await h.runFor(31)
        h.stub.setDefault(.userStatus, .http(200, body: Self.unpluggedWithSession))
        await h.runFor(60)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.charging))
        await h.runFor(60)
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        await h.runFor(60)
        #expect(await h.runtime.runRecord == nil)
        #expect(await Self.told(h, "Charging done").count == 1)
    }

    /// ChargePoint's "still here?" prompt after an unplug, the session still open.
    static let unpluggedWithSession =
        #"{"user_status":{"charging":{"state":"in_use","sessionId":987654},"#
            + #""waitlist":{"state":{"state":"DIB_PLUG_OUT","deviceId":16235001,"portNo":1,"token":"PR0MPT-t0k"},"#
            + #""stations":\#(StubAutoBodies.stations)}}}"#

    @Test func theMoveSwitchIsRespected() async throws {
        let h = try await BrainRunPushTests.phoneRun([PushFixtures.device()])
        defer { h.cleanup() }
        var settings = await h.runtime.settings
        settings.alerts.move = false
        try await h.runtime.saveSettings(settings)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.charging))
        await h.runFor(31)
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        await h.runFor(60)
        #expect(await h.runtime.runRecord == nil)
        #expect(await Self.told(h, "Charging done").isEmpty)
    }

    /// Done charging, the session still open: `PENDING_PLUG_OUT` with the session.
    static let plugOutWithSession =
        #"{"user_status":{"charging":{"state":"fully_charged","sessionId":987654},"#
            + #""waitlist":{"state":{"state":"PENDING_PLUG_OUT","deviceId":16235001,"portNo":1},"#
            + #""stations":\#(StubAutoBodies.stations)}}}"#
}
