import Foundation
import HearthCore
import Hummingbird
import HummingbirdTesting
import Testing
@testable import BrainCore

/// The daily self-check in the runtime: at 08:00 the previous day is checked from the journal,
/// kept 30 days, logged, and a P0 is told to the owner's phone once, never time-sensitive. And the
/// admin route that reads it.
@Suite struct BrainSelfCheckTests {
    static let phone = PushFixtures.device(activities: [PushFixtures.activity])

    /// QA-01's day: an offer told with only a widget push (t0 is 2026-12-08 09:00 in Los Angeles).
    /// `fields`: the line says (0.3.24) the alert was on and a run's phone was there; without them
    /// it is a 0.3.22 line.
    static func logOfferWithNoAlert(_ journal: EventJournal, at base: Date = t0, fields: Bool = true) {
        journal.log(JournalEntry(t: base + 60, kind: .state).with {
            $0.to = "ACCEPT_PENDING"
            $0.deadline = base + 1260
            if fields {
                $0.offerAlert = true
                $0.owned = true
            }
        })
        journal.log(JournalEntry(t: base + 64, kind: .push).with {
            $0.push = "widgets"
            $0.outcome = "sent"
        })
    }

    static func healthFiles(_ h: RuntimeHarness) -> [String] {
        let dir = h.dir.appendingPathComponent("health")
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0.hasPrefix(SelfCheckPolicy.filePrefix) }.sorted()
    }

    /// Moves the clock to `seconds` after t0 and runs one step: the check runs off the clock, so a
    /// day need not be ticked through (a full day of ticks per test only loads the suite).
    static func jump(_ h: RuntimeHarness, to seconds: TimeInterval) async {
        h.clock.set(t0 + seconds)
        await h.runtime.tick()
    }

    /// 12-09 08:00:01, just past the morning check after t0's day.
    static let checkTime: TimeInterval = 23 * 3600 + 1

    static func alerts(_ h: RuntimeHarness) async -> [SentPush] {
        await h.pushesSent().filter { $0.headers["apns-collapse-id"] == SelfCheckPolicy.alertId }
    }

    @Test func at8amYesterdayIsCheckedKeptLoggedAndAP0IsToldOnce() async throws {
        let h = try await RuntimeHarness.auto(run: false)
        defer { h.cleanup() }
        try await h.setUpPushes([Self.phone])
        Self.logOfferWithNoAlert(h.runtime.journal)
        await Self.jump(h, to: 22 * 3600) // 07:00 on 12-09
        #expect(Self.healthFiles(h).isEmpty, "not before 08:00")
        let before = await h.pushesSent().count

        await Self.jump(h, to: Self.checkTime) // past 08:00
        #expect(Self.healthFiles(h) == ["health-2026-12-08.json"])
        #expect(h.logs.lines.contains { $0.contains("Daily self-check 2026-12-08: p0 (p0 offersWithoutAlert ×1)") })
        let alerts = await h.pushesSent().dropFirst(before).filter { $0.pushType == "alert" }
        #expect(alerts.count == 1)
        let alert = try #require(alerts.first)
        #expect(alert.headers["apns-collapse-id"] == SelfCheckPolicy.alertId)
        #expect(alert.aps["interruption-level"] as? String == "active", "never time-sensitive")
        let check = await h.runtime.journal.entries(since: t0, limit: 5000).entries.filter { $0.kind == .selfCheck }
        #expect(check.map(\.outcome) == ["p0"])

        await Self.jump(h, to: 30 * 3600) // later the same day: nothing more
        await Self.jump(h, to: 40 * 3600)
        #expect(await h.pushesSent().dropFirst(before).filter { $0.pushType == "alert" }.count == 1)
        let kept = await h.runtime.dailyHealth(of: t0)
        #expect(kept?.status == "p0" && kept?.partial == false)
    }

    /// Regression (coordinator ruling 2026-12-17): with the offer alert turned off, an offer sent
    /// with no alert is no P0; the offer's journal line says the alert was off.
    @Test func anOfferWithTheOfferAlertOffIsNoP0() async throws {
        let h = try await RuntimeHarness.auto(run: true, auto: false)
        defer { h.cleanup() }
        try await h.setUpPushes([Self.phone])
        var settings = await h.runtime.settings
        settings.alerts.offer = false
        settings.alerts.second = false
        try await h.runtime.saveSettings(settings)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(61)
        _ = await h.pushesSent()

        let lines = await h.runtime.journal.entries(since: t0, limit: 5000).entries
        let offer = try #require(lines.first { $0.kind == .state && $0.to == "ACCEPT_PENDING" })
        #expect(offer.offerAlert == false && offer.owned == true)
        #expect(!lines.contains { $0.kind == .push && $0.outcome == "sent" && $0.alert != nil })
        let report = try #require(await h.runtime.dailyHealth(of: h.clock.now()))
        #expect(report.status != "p0", "\(report.findings)")
        #expect(report.metrics.offers == 1 && report.metrics.offersNotAlerted == 1)
        #expect(report.metrics.offersWithoutAlert == 0)
    }

    @Test func anOfferWithTheOfferAlertOnIsRecordedAsOn() async throws {
        let h = try await RuntimeHarness.auto(run: true, auto: false)
        defer { h.cleanup() }
        try await h.setUpPushes([Self.phone])
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(61)
        let lines = await h.runtime.journal.entries(since: t0, limit: 5000).entries
        let offer = try #require(lines.first { $0.kind == .state && $0.to == "ACCEPT_PENDING" })
        #expect(offer.offerAlert == true && offer.owned == true)
    }

    /// Independent review: `owned` is whether the run had a phone to tell (`runPushDevice`). A run
    /// started from the dashboard with no phone registered and no APNs key tells nobody, so its
    /// offer is never a P0.
    @Test func aDashboardRunWithNoPhoneIsNotDueAnAlert() async throws {
        let h = try await RuntimeHarness.auto(run: true, auto: false)
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(61)
        let lines = await h.runtime.journal.entries(since: t0, limit: 5000).entries
        let offer = try #require(lines.first { $0.kind == .state && $0.to == "ACCEPT_PENDING" })
        #expect(offer.owned == false && offer.offerAlert == true)
        let report = try #require(await h.runtime.dailyHealth(of: h.clock.now()))
        #expect(report.status != "p0" && report.metrics.offersNotAlerted == 1)
    }

    /// Scoped re-review: the offer's `owned` is a read-only lookup. Logging the reading never ties
    /// the run to a phone or writes run.json (`runPushDevice` would, for a dashboard run).
    @Test func loggingAnOfferNeverWritesRunJson() async throws {
        let h = try await RuntimeHarness.auto(run: true, auto: false)
        defer { h.cleanup() }
        try await h.setUpPushes([Self.phone]) // a phone registers after the dashboard's run began
        let runFile = h.file("run.json")
        let before = try Data(contentsOf: runFile)
        #expect(await h.runtime.runRecord?.deviceId == nil)

        await h.runtime.journalReadingIfChanged(JournalReading(waitlist: "ACCEPT_PENDING", deadline: t0 + 900))
        await h.runtime.journal.flush()

        #expect(try Data(contentsOf: runFile) == before, "logging changed run.json")
        #expect(await h.runtime.runRecord?.deviceId == nil, "logging tied the run to a phone")
        let lines = await h.runtime.journal.entries(since: t0, limit: 5000).entries
        let offer = try #require(lines.last { $0.kind == .state && $0.to == "ACCEPT_PENDING" })
        #expect(offer.owned == true, "the off-phone choice is a phone to tell")
    }

    /// Independent review (CRITICAL): the first check after the upgrade reads yesterday's 0.3.22
    /// lines, which say nothing of the alert: no P0 and no alert.
    @Test func theFirstCheckAfterAnUpgradeIsNoFalseP0() async throws {
        let h = try await RuntimeHarness.auto(run: false)
        defer { h.cleanup() }
        try await h.setUpPushes([Self.phone])
        Self.logOfferWithNoAlert(h.runtime.journal, fields: false)
        await Self.jump(h, to: Self.checkTime) // past 08:00 on 12-09
        let report = try #require(await h.runtime.dailyHealth(of: t0))
        #expect(report.status != "p0", "\(report.findings)")
        #expect(await Self.alerts(h).isEmpty)
    }

    /// Independent review: a brain started after 08:00 checks yesterday at once (when it has not
    /// been checked), and only once however often it restarts.
    @Test func aRestartAt10amChecksYesterdayOnce() async throws {
        let h = try await RuntimeHarness.auto(run: false)
        defer { h.cleanup() }
        try await h.setUpPushes([Self.phone])
        Self.logOfferWithNoAlert(h.runtime.journal)
        await h.runtime.journal.flush()
        h.clock.set(t0 + 25 * 3600) // 12-09 10:00: the brain was down at 08:00
        let restarted = try await h.restarted()
        await restarted.runtime.tick()
        #expect(Self.healthFiles(restarted) == ["health-2026-12-08.json"])
        #expect(restarted.logs.lines.contains { $0.contains("Daily self-check 2026-12-08: p0") })
        #expect(await Self.alerts(restarted).count == 1)

        let again = try await restarted.restarted()
        await again.runtime.tick()
        await again.runFor(3600)
        #expect(await Self.alerts(again).isEmpty, "no second alert after another restart")
        #expect(!again.logs.lines.contains { $0.contains("Daily self-check") }, "not checked again")
    }

    /// Independent review: the alerted day is kept, so a clock stepped back across 08:00 never
    /// alerts the same day twice.
    @Test func aClockSteppedBackNeverAlertsTwice() async throws {
        let h = try await RuntimeHarness.auto(run: false)
        defer { h.cleanup() }
        try await h.setUpPushes([Self.phone])
        Self.logOfferWithNoAlert(h.runtime.journal)
        await Self.jump(h, to: Self.checkTime) // the 08:00 check on 12-09 alerts
        #expect(await Self.alerts(h).count == 1)
        h.clock.set(t0 + 22 * 3600) // back to 07:00 on 12-09
        await h.runtime.tick()
        await Self.jump(h, to: Self.checkTime + 5)
        await Self.jump(h, to: 25 * 3600)
        #expect(await Self.alerts(h).count == 1)
    }

    @Test func aGoodDayIsOkAndTellsNobody() async throws {
        let h = try await RuntimeHarness.auto(run: false)
        defer { h.cleanup() }
        try await h.setUpPushes([Self.phone])
        await h.runFor(600) // a few reads on 12-08
        await Self.jump(h, to: Self.checkTime)
        let report = try #require(await h.runtime.dailyHealth(of: t0))
        #expect(report.status == "ok", "\(report.findings)")
        #expect(report.metrics.cpCalls > 0, "the day's reads were counted")
        #expect(await h.pushesSent().filter { $0.headers["apns-collapse-id"] == SelfCheckPolicy.alertId }.isEmpty)
    }

    @Test func todayIsTheDaySoFarAndNotKept() async throws {
        let h = try await RuntimeHarness.auto(run: false)
        defer { h.cleanup() }
        await h.runFor(600)
        let today = try #require(await h.runtime.dailyHealth(of: h.clock.now()))
        #expect(today.partial)
        #expect(Self.healthFiles(h).isEmpty)
        #expect(await h.runtime.dailyHealth(of: t0 + 86_400) == nil, "tomorrow has no report")
        #expect(await h.runtime.dailyHealth(of: t0 - 86_400) == nil, "nor a day before the journal")
    }

    @Test func reportsArePrunedAfter30Days() async throws {
        let h = try await RuntimeHarness.auto(run: false)
        defer { h.cleanup() }
        let dir = h.dir.appendingPathComponent("health")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        for day in ["2026-11-08", "2026-11-09", "2026-11-10"] {
            try Data("{}".utf8).write(to: dir.appendingPathComponent("health-\(day).json"))
        }
        await Self.jump(h, to: Self.checkTime) // the check on 12-09 keeps the 30 days before
        #expect(Self.healthFiles(h) == ["health-2026-11-09.json", "health-2026-11-10.json", "health-2026-12-08.json"],
                "the 30 days before 12-09: 11-09 to 12-08")
    }

    // MARK: - The admin route

    @Test func theRouteAnswersEveryAccountsDay() async throws {
        let api = try await APIHarness.make()
        defer { api.cleanup() }
        Self.logOfferWithNoAlert(api.runtime.runtime.journal)
        try await api.test { client in
            try await client.execute(uri: "/v1/health/daily?date=2026-12-08", method: .get,
                                     headers: authorized()) { response in
                #expect(response.status == .ok)
                let body = try response.jsonObject()
                #expect(body["date"] as? String == "2026-12-08")
                let accounts = try #require(body["accounts"] as? [[String: Any]])
                #expect(accounts.count == 1)
                #expect(accounts[0]["account"] as? String == harnessAccount.rawValue)
                let report = try #require(accounts[0]["report"] as? [String: Any])
                #expect(report["status"] as? String == "p0")
                #expect(report["day"] as? String == "2026-12-08")
            }
            try await client.execute(uri: "/v1/health/daily?date=2026-11-01", method: .get,
                                     headers: authorized()) { response in
                let accounts = try #require(try response.jsonObject()["accounts"] as? [[String: Any]])
                #expect(accounts[0]["report"] is NSNull, "no journal that day")
            }
            for date in ["yesterday", "2026-13-01", "2026-02-30", "20261208"] {
                try await client.execute(uri: "/v1/health/daily?date=\(date)", method: .get,
                                         headers: authorized()) { response in
                    #expect(response.status == .badRequest, "\(date)")
                }
            }
            try await client.execute(uri: "/v1/health/daily", method: .get) { response in
                #expect(response.status == .unauthorized, "only /v1/health itself is open")
            }
            try await client.execute(uri: "/v1/health/daily", method: .get, headers: authorized()) { response in
                let body = try response.jsonObject()
                #expect(body["date"] as? String == "2026-12-07", "yesterday by the brain's clock")
            }
            try await client.execute(uri: "/v1/health", method: .get) { response in
                #expect(response.status == .ok)
            }
        }
    }
}
