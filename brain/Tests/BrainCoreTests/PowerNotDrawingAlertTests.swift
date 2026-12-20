import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// F-66b (owner-approved 2026-12-20, QA-76): once the not-drawing state has held
/// `CP_NOT_DRAWING_ALERT_SECONDS` (15 min), ONE alert per session, under the done-charging
/// setting, as the other charging alerts. Never once the session ends or power returns first, never
/// again in the session, and never twice across a restart. The phase stays Charging.
@Suite(.serialized) struct PowerNotDrawingAlertTests {
    typealias F = PowerNotDrawingFlapTests

    static let title = "Not drawing power for 15 min"

    static func alerts(_ h: RuntimeHarness) async -> [SentPush] { await BrainLifecycleAlertsTests.told(h, title) }

    /// When the alert is due: the stop the runtime follows, its state earned 5 min later, + 15 min.
    static func due(_ h: RuntimeHarness) async throws -> Date {
        let since = try #require(await h.runtime.power.notDrawingSince, "not drawing yet")
        return since + CP_NOT_DRAWING_SECONDS + CP_NOT_DRAWING_ALERT_SECONDS
    }

    @Test func theConstantsAndWordsArePinned() {
        #expect(CP_NOT_DRAWING_SECONDS == 300 && CP_DRAWING_AGAIN_SECONDS == 300 && CP_NOT_DRAWING_ALERT_SECONDS == 900)
        #expect(PowerRules.drawingAgainFor == CP_DRAWING_AGAIN_SECONDS)
        let content = cpNotDrawingAlert(since: "2:15 PM", charger: "MG - 29 P3")
        #expect(content.title == "Not drawing power for 15 min")
        #expect(content.body == "MG - 29 P3 · 0 kW since 2:15 PM. Move your car when you're done.")
        #expect(content.id == "cp.notDrawing")
        #expect(!(content.title + content.body).lowercased().contains("full"), "never \"car full\" (F-66)")
    }

    @Test func fifteenMinutesNotDrawingAlertsOnceAndNotAt1459() async throws {
        let (h, session) = try await F.charging(F.stopResume)
        defer { h.cleanup() }
        var taken = 0
        _ = await F.run(h, session, until: 40, taken: &taken)
        let due = try await Self.due(h)
        await h.runFor(due.timeIntervalSince(h.clock.now()) - 1)
        #expect(await Self.alerts(h).isEmpty, "14:59 into the state: nothing yet")
        await h.runFor(2)
        let sent = await Self.alerts(h)
        #expect(sent.count == 1)
        #expect(BrainAutoOffOfferTests.body(try #require(sent.first))?.hasSuffix("Move your car when you're done.") == true)
        // As the other charging alerts: an alert push, time-sensitive, under its own id.
        #expect(sent.first?.pushType == "alert" && sent.first?.token == PushFixtures.alert)
        #expect(sent.first?.headers["apns-collapse-id"] == "cp.notDrawing")
        #expect(sent.first?.aps["interruption-level"] as? String == "time-sensitive")
        // Still not drawing at 59 min: no second alert; the phase is still charging.
        _ = await F.run(h, session, until: 59, taken: &taken)
        #expect(await Self.alerts(h).count == 1)
        #expect(await h.runtime.phoneView(at: h.clock.now())?.state.charging != nil, "the phase stays Charging")
        #expect(h.logs.lines.filter { $0.contains("Charging alert: \(Self.title)") }.count == 1)
    }

    @Test func aTopUpWithinTheWayBackDoesNotResetIt() async throws {
        // A stop at 30 min with a 2.5 min top-up at 1 kW at 40 min (under the 5 min way back).
        let (h, session) = try await F.charging { m in m < 30 ? 6.6 : (m >= 40 && m < 42.5) ? 1.0 : 0 }
        defer { h.cleanup() }
        var taken = 0
        _ = await F.run(h, session, until: 36, taken: &taken)
        let due = try await Self.due(h)
        _ = await F.run(h, session, until: 45, taken: &taken)
        #expect(try await Self.due(h) == due, "the top-up kept the stop")
        await h.runFor(due.timeIntervalSince(h.clock.now()) + 1)
        #expect(await Self.alerts(h).count == 1)
    }

    @Test func powerReturningFirstCancelsItAndALaterStopMayStillAlertOnce() async throws {
        // A stop at 30, power back at 40 (held: the state ends at 45), a second stop at 60.
        let (h, session) = try await F.charging { m in m < 30 ? 6.6 : m < 40 ? 0 : m < 60 ? 6.6 : 0 }
        defer { h.cleanup() }
        var taken = 0
        _ = await F.run(h, session, until: 59, taken: &taken)
        #expect(await Self.alerts(h).isEmpty, "power came back before 15 min")
        _ = await F.run(h, session, until: 110, taken: &taken)
        #expect(await Self.alerts(h).count == 1, "the session's one alert, for its second stop")
    }

    /// Re-review: power back at 47 min, before the alert's 50 min, while the state still holds
    /// (its 5 min way back): no alert. Repro of the alert sent at 17:52 with "Drawing power again"
    /// at 17:54:30.
    @Test func powerBackBeforeItIsDueNeverAlertsInsideTheWayBack() async throws {
        let (h, session) = try await F.charging { m in m < 30 ? 6.6 : m < 47 ? 0 : 6.6 }
        defer { h.cleanup() }
        var taken = 0
        _ = await F.run(h, session, until: 70, taken: &taken)
        #expect(await Self.alerts(h).isEmpty, "\(h.logs.lines.filter { $0.contains("drawing") || $0.contains("Drawing") })")
        #expect(!h.logs.lines.contains { $0.contains("Charging alert: \(Self.title)") })
        #expect(h.logs.lines.filter { $0.contains("Drawing power again") }.count == 1)
        #expect(await h.runtime.power.notDrawingTold == false, "never spent: a later stop may still alert")
    }

    /// M5: the session ends while not drawing: the state goes with it, and nothing is told.
    @Test func theSessionEndingWhileNotDrawingClearsItWithNoAlert() async throws {
        let (h, session) = try await F.charging(F.stopResume)
        defer { h.cleanup() }
        var taken = 0
        _ = await F.run(h, session, until: 40, taken: &taken)
        #expect(await h.runtime.power.notDrawingSince != nil)
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        _ = await F.run(h, session, until: 70, taken: &taken)
        let power = await h.runtime.power
        #expect(power.notDrawingSince == nil && power.sessionId == nil)
        #expect(await Self.alerts(h).isEmpty)
    }

    /// M2: told only once power.json says so. A save that fails sends nothing (a restart would
    /// send it again); once a save succeeds it is sent, once.
    @Test func itIsSentOnlyOnceItsTellingIsSaved() async throws {
        let failing = HeldFlag()
        failing.on = false
        let (h, session) = try await F.charging(F.stopResume, directorySync: { _ in failing.on ? EIO : 0 })
        defer { h.cleanup() }
        var taken = 0
        _ = await F.run(h, session, until: 45, taken: &taken)
        failing.on = true
        _ = await F.run(h, session, until: 56, taken: &taken)
        #expect(await Self.alerts(h).isEmpty, "due at ~50 min, but power.json could not be saved")
        failing.on = false
        _ = await F.run(h, session, until: 60, taken: &taken)
        #expect(await Self.alerts(h).count == 1)
        _ = await F.run(h, session, until: 65, taken: &taken)
        #expect(await Self.alerts(h).count == 1)
    }

    /// M2 for the move-by alert too: unsaved, it waits; saved, it goes once.
    @Test func theMoveByAlertIsSentOnlyOnceSavedToo() async throws {
        let failing = HeldFlag()
        failing.on = false
        let h = try await PowerTrackTests.charging(shared: [], directorySync: { _ in failing.on ? EIO : 0 })
        defer { h.cleanup() }
        h.stub.setDefault(.chargingDetail, .http(200, body: PowerTrackTests.chargingDetail(
            now: h.clock.now(), elapsed: 600, kw: 6.6, points: PowerTrackTests.series(dropAt: 4000, until: 540))))
        await h.runFor(31)
        let moveBy = try #require(await h.runtime.phoneView(at: h.clock.now())?.chargingPower?.moveBy)
        failing.on = true
        h.clock.set(moveBy - 15 * 60 - 1)
        await h.runFor(120)
        #expect(!h.logs.lines.contains { $0.contains("Charging alert: Move your car by") }, "not saved: not told")
        failing.on = false
        await h.runFor(400)
        #expect(h.logs.lines.filter { $0.contains("Charging alert: Move your car by") }.count == 1)
    }

    @Test func aSecondStopAfterTheAlertNeverAlertsAgain() async throws {
        // A stop at 30 (alert ~50), power back at 60, a second stop at 80 held to 130.
        let (h, session) = try await F.charging { m in m < 30 ? 6.6 : m < 60 ? 0 : m < 80 ? 6.6 : 0 }
        defer { h.cleanup() }
        var taken = 0
        _ = await F.run(h, session, until: 130, taken: &taken)
        #expect(await Self.alerts(h).count == 1)
        #expect(h.logs.lines.filter { $0.contains("Charging alert: \(Self.title)") }.count == 1)
    }

    @Test func theDoneChargingSettingOffSendsNoAlert() async throws {
        let (h, session) = try await F.charging(F.stopResume)
        defer { h.cleanup() }
        try await AvoidSharedTests.set(h) { $0.alerts = BrainAlertPrefs(CpAlertPrefs(move: false)) }
        var taken = 0
        _ = await F.run(h, session, until: 59, taken: &taken)
        #expect(await Self.alerts(h).isEmpty)
    }

    @Test func aRestartNeverSendsItTwice() async throws {
        let (h, session) = try await F.charging(F.stopResume)
        defer { h.cleanup() }
        var taken = 0
        _ = await F.run(h, session, until: 56, taken: &taken)
        #expect(await Self.alerts(h).count == 1)
        let restarted = try await h.restarted()
        var after = 0
        _ = await F.run(restarted, session, until: 59, taken: &after)
        #expect(await restarted.runtime.power.notDrawingSince != nil, "rebuilt from the series")
        #expect(await Self.alerts(restarted).isEmpty, "told before the restart, kept in power.json")
    }

    @Test func aRestartBeforeItIsDueStillSendsItOnce() async throws {
        let (h, session) = try await F.charging(F.stopResume)
        defer { h.cleanup() }
        var taken = 0
        _ = await F.run(h, session, until: 40, taken: &taken)
        let restarted = try await h.restarted()
        var after = 0
        _ = await F.run(restarted, session, until: 59, taken: &after)
        let before = await Self.alerts(h)
        let afterRestart = await Self.alerts(restarted)
        #expect(before.isEmpty && afterRestart.count == 1)
    }
}

