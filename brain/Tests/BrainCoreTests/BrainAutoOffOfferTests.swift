import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// QA-01 (P0, 2026-12-16): with Auto off, an offer sent no alert. The dashboard and the app
/// promise "Auto is off · you'll get an alert to answer", but the only offer alerts were Auto's
/// own (`autoStep` returned at once for a run Auto was off for). Now the owner is told once per
/// offer, by the Live Activity when the phone has one, else by an alert push, with the deadline on
/// the activity and the widgets, as the owner's offer toggles allow. Auto's own copy is unchanged.
@Suite struct BrainAutoOffOfferTests {
    static let withActivity = PushFixtures.device(activities: [PushFixtures.activity], widget: PushFixtures.widget)
    static let alertOnly = PushFixtures.device(widget: PushFixtures.widget)

    static func title(_ push: SentPush) -> String? { (push.aps["alert"] as? [String: Any])?["title"] as? String }
    static func body(_ push: SentPush) -> String? { (push.aps["alert"] as? [String: Any])?["body"] as? String }

    /// The alerts sent so far that name an offer for the owner to answer (alert pushes and
    /// activity alerts alike).
    static func offerAlerts(_ h: RuntimeHarness) async -> [SentPush] {
        await h.pushesSent().filter { title($0)?.hasPrefix("You're up at ") == true }
    }

    static func by(_ ms: Int64) -> String {
        ActionAlerts.clockTime(Date(timeIntervalSince1970: TimeInterval(ms) / 1000), in: losAngeles)
    }

    // MARK: - The alert

    @Test func anOfferWithAutoOffAlertsThePhone() async throws {
        let h = try await BrainRunPushTests.phoneRun([Self.alertOnly])
        defer { h.cleanup() }
        #expect(await h.runtime.runRecord?.run.armed == false, "Auto is off")
        await h.runFor(31)
        let now = h.clock.now()
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: now, secondsLeft: 900)))
        await h.runFor(31)

        let alerts = await h.pushesSent().filter { $0.pushType == "alert" }
        #expect(alerts.count == 1, "\(alerts.map(Self.title))")
        let alert = try #require(alerts.first)
        #expect(alert.token == PushFixtures.alert)
        #expect(Self.title(alert) == "You're up at MG-29")
        let deadline = StubAutoBodies.deadlineMs(now: now, secondsLeft: 900)
        #expect(Self.body(alert) == "Accept by \(Self.by(deadline)) · 2 snoozes left")
        #expect(alert.headers["apns-collapse-id"] == "cp.offer")
        #expect(alert.aps["interruption-level"] as? String == "time-sensitive")
        #expect(h.stub.count(.accept) == 0 && h.stub.count(.snooze) == 0, "Auto is off: nothing is answered")
    }

    @Test func anOfferWithAutoOffRidesOnTheActivityWithItsDeadline() async throws {
        let h = try await BrainRunPushTests.phoneRun([Self.withActivity])
        defer { h.cleanup() }
        await h.runFor(31)
        let before = await h.pushesSent().count
        let now = h.clock.now()
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: now, secondsLeft: 900)))
        await h.runFor(31)

        let sent = await h.pushesSent().dropFirst(before)
        let update = try #require(sent.first { $0.event == "update" })
        let content = try update.contentState()
        #expect(content.phase == .offer)
        let deadline = StubAutoBodies.deadlineMs(now: now, secondsLeft: 900)
        #expect(content.deadline == Date(timeIntervalSince1970: TimeInterval(deadline) / 1000), "the deadline is shown")
        #expect(update.priority == "10")
        #expect(Self.title(update) == "You're up at MG-29", "the activity carries the offer alert")
        #expect(!sent.contains { $0.pushType == "alert" }, "one alert, not two")
        #expect(sent.contains { $0.pushType == "widgets" }, "the widgets are told of the offer")
    }

    @Test func theOfferToggleIsRespected() async throws {
        let h = try await BrainRunPushTests.phoneRun([Self.withActivity])
        defer { h.cleanup() }
        var settings = await h.runtime.settings
        settings.alerts.offer = false
        try await h.runtime.saveSettings(settings)
        await h.runFor(31)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(31)

        let sent = await h.pushesSent()
        #expect(try sent.last { $0.event == "update" }?.contentState().phase == .offer, "the activity still shows it")
        #expect(sent.allSatisfy { $0.aps["alert"] == nil }, "but says nothing")
    }

    @Test func theSecondOfferToggleIsRespected() async throws {
        let h = try await BrainRunPushTests.phoneRun([Self.alertOnly])
        defer { h.cleanup() }
        var settings = await h.runtime.settings
        settings.alerts.second = false
        try await h.runtime.saveSettings(settings)
        _ = try await h.runtime.keepRun(started: try #require(await h.runtime.runRecord?.startedAt)) {
            var run = $0
            run.snoozeUsed = true
            return run
        }
        await h.runFor(31)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(31)
        #expect(await Self.offerAlerts(h).isEmpty, "a second offer follows its own switch")
    }

    @Test func oneAlertPerOffer() async throws {
        let h = try await BrainRunPushTests.phoneRun([Self.alertOnly])
        defer { h.cleanup() }
        await h.runFor(31)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(5 * 60)
        #expect(await Self.offerAlerts(h).count == 1, "read again and again, told once")
    }

    @Test func anUnknownCountIsLeftOutAndNoneLeftIsSaid() async throws {
        let unknown = try await BrainRunPushTests.phoneRun([Self.alertOnly])
        defer { unknown.cleanup() }
        unknown.stub.setDefault(.snoozeDetail, .http(200, body: StubActionBodies.unknownOfferDetail))
        await unknown.runFor(31)
        let at = unknown.clock.now()
        unknown.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: at, secondsLeft: 900)))
        await unknown.runFor(31)
        let deadline = StubAutoBodies.deadlineMs(now: at, secondsLeft: 900)
        #expect(await Self.offerAlerts(unknown).map(Self.body) == ["Accept by \(Self.by(deadline))"])

        let none = try await BrainRunPushTests.phoneRun([Self.alertOnly])
        defer { none.cleanup() }
        none.stub.setDefault(.snoozeDetail, .http(200, body: StubActionBodies.snoozeDetail(left: 0)))
        await none.runFor(31)
        let then = none.clock.now()
        none.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: then, secondsLeft: 900)))
        await none.runFor(31)
        let due = StubAutoBodies.deadlineMs(now: then, secondsLeft: 900)
        #expect(await Self.offerAlerts(none).map(Self.body) == ["Accept by \(Self.by(due)) · no snoozes left"])
    }

    @Test func autoOnKeepsItsOwnCopy() async throws {
        let h = try await BrainRunPushTests.phoneRun([Self.alertOnly], acceptMode: .lastTwoMinutes, auto: true)
        defer { h.cleanup() }
        await h.runFor(31)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(31)
        let titles = await h.pushesSent().filter { $0.pushType == "alert" }.compactMap(Self.title)
        #expect(titles == ["Your turn"], "Auto's announcement only: \(titles)")
    }

    @Test func watchOnlyStillTellsTheOwner() async throws {
        let h = try await BrainRunPushTests.phoneRun([Self.alertOnly])
        defer { h.cleanup() }
        try await h.runtime.setWatchOnly(true)
        await h.runFor(31)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(31)
        #expect(await Self.offerAlerts(h).count == 1, "the place is the owner's to keep, in any app")
    }

    // MARK: - The whole offer, unanswered (fake ChargePoint, fake clock)

    /// Auto off: join → offer → told once (activity, deadline, widgets) → no answer → it lapses
    /// and the run ends. Nothing is ever sent to ChargePoint on the owner's behalf.
    @Test func autoOffOfferNoAnswerLapse() async throws {
        let h = try await BrainRunPushTests.phoneRun([Self.withActivity])
        defer { h.cleanup() }
        await h.runFor(60)
        let offered = h.clock.now()
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: offered, secondsLeft: 600)))
        await h.runFor(60)
        let deadline = Date(timeIntervalSince1970: TimeInterval(StubAutoBodies.deadlineMs(now: offered,
                                                                                          secondsLeft: 600)) / 1000)
        let told = await Self.offerAlerts(h)
        #expect(told.count == 1)
        #expect(try told.first?.contentState().deadline == deadline)

        // No answer: ChargePoint keeps offering it until the deadline, then lets it go.
        await h.runFor(deadline.timeIntervalSince(h.clock.now()) + 1)
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        // The run reads at its cadence; the first empty reading is confirmed 20 s later (QA-10).
        await h.runFor(TimeInterval(RunCadence.activeRange.upperBound) + 60)

        #expect(await Self.offerAlerts(h).count == 1, "told once for the whole offer")
        #expect(h.stub.count(.accept) == 0 && h.stub.count(.snooze) == 0)
        #expect(await h.runtime.runRecord == nil, "out of the line: the run is over")
        #expect(await h.pushesSent().contains { $0.event == "end" })
        // QA-10: losing the place is never silent. One alert, as an alert push (the activity ends).
        let lost = await h.pushesSent().filter { Self.title($0) == "Offer ran out" }
        #expect(lost.count == 1)
        #expect(lost.first?.pushType == "alert" && lost.first?.token == PushFixtures.alert)
        #expect(lost.first.flatMap(Self.body) == "You're out of the line at \(BrainActionsTests.location.title).")
        #expect(lost.first?.aps["interruption-level"] as? String == "time-sensitive")
        let ended = try #require(h.logs.lines.first { $0.contains("Run ended: out of line (offer ran out)") })
        let firstEmpty = try #require(h.logs.lines.first { $0.contains("out of line after ACCEPT_PENDING: confirming") })
        #expect(Self.seconds(firstEmpty, ended) <= 30,
                "the empty line is confirmed at once, not at the next 5-min read: \(firstEmpty) / \(ended)")
    }

    /// Seconds between two log lines' ISO times.
    static func seconds(_ a: String, _ b: String) -> TimeInterval {
        let f = ISO8601DateFormatter()
        guard let x = f.date(from: String(a.prefix(20))), let y = f.date(from: String(b.prefix(20))) else { return .infinity }
        return y.timeIntervalSince(x)
    }

    /// Auto on, the same offer: Auto announces it in its own words, its accept is refused, the
    /// owner is told it couldn't, the offer lapses and the line alert says so. No Auto-off alert.
    @Test func autoOnOfferNoAnswerLapse() async throws {
        let h = try await BrainRunPushTests.phoneRun([Self.alertOnly], acceptMode: .lastTwoMinutes, auto: true)
        defer { h.cleanup() }
        h.stub.setDefault(.accept, .http(200, body: StubActionBodies.declined))
        await h.runFor(60)
        let offered = h.clock.now()
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: offered, secondsLeft: 600)))
        let deadline = Date(timeIntervalSince1970: TimeInterval(StubAutoBodies.deadlineMs(now: offered,
                                                                                          secondsLeft: 600)) / 1000)
        await h.runFor(deadline.timeIntervalSince(h.clock.now()) + 1)
        #expect(h.stub.count(.accept) == 1, "Auto tried once, in the last two minutes")
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        await h.runFor(3 * 60)

        let titles = await h.pushesSent().filter { $0.pushType == "alert" }.compactMap(Self.title)
        #expect(titles == ["Your turn", "Couldn't do it — your turn", "Offer missed"], "\(titles)")
        #expect(await h.runtime.runRecord == nil)
    }
}
