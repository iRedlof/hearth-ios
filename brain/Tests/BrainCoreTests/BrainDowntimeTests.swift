import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// QA-127: the production brain was off for 9 h 34 min after an outage at home, and nothing recorded
/// the gap or told anyone. A start now says how long the brain was off, the daily self-check counts
/// it, calls that failed with no internet at home are told apart from ChargePoint's, and the owner
/// of a run that was going hears of it once.
@Suite struct BrainDowntimeTests {
    typealias T = DailyHealthTests
    static let account = PhoneRoutesTests.accountA
    static let install = UUID(uuidString: PushFixtures.deviceA)!
    static let phone = PushFixtures.device(activities: [])

    /// One account running under the host until its first step is done.
    static func running(_ h: HostHarness) async throws -> Task<Void, Never> {
        let task = Task { await h.host.run() }
        try #require(await eventually { h.accounts.all.flatMap(\.logs.lines).contains { $0.contains("Booted") } })
        // The first beat, which comes after the outage is said and the owner's alert is queued.
        let now = h.clock.now()
        #expect(await eventually { lastUp(h) == BrainLastUp(at: now, clean: false) }, "the first beat")
        return task
    }

    static func lastUp(_ h: HostHarness) -> BrainLastUp? {
        let file = h.root.appendingPathComponent("uptime.json")
        return try? JSONDecoder().decode(BrainLastUp.self, from: Data(contentsOf: file))
    }

    /// The host stopped: asked to (SIGTERM), or cut off (nothing written after the last beat).
    static func stop(_ h: HostHarness, _ running: Task<Void, Never>, clean: Bool) async {
        running.cancel()
        await running.value
        if clean { await h.host.shutdown() }
    }

    static func downtimes(_ h: HostHarness) async -> [JournalEntry] {
        guard let runtime = h.accounts[account]?.runtime else { return [] }
        await runtime.journal.flush()
        return await runtime.journal.entries(since: t0 - 60, limit: 5000).entries.filter { $0.kind == .downtime }
    }

    static func host() async throws -> HostHarness {
        let h = try await HostHarness.make(ids: [account])
        _ = try await h.linked(install, nickname: "Main")
        return h
    }

    // MARK: - The start says it

    @Test func aStartAfterAnOutageSaysHowLongTheBrainWasOff() async throws {
        let h = try await Self.host()
        defer { h.cleanup() }
        await Self.stop(h, try await Self.running(h), clean: false)
        h.clock.advance(9 * 3600 + 34 * 60)
        let back = try await h.restarted()
        let task = try await Self.running(back)
        #expect(await eventually { await Self.downtimes(back).count == 1 })
        await Self.stop(back, task, clean: true)
        let line = try #require(await Self.downtimes(back).first)
        #expect(line.ms == (9 * 60 + 34) * 60_000)
        #expect(line.outcome == "unclean")
        #expect(line.note == "Back after 9 h 34 min off (unclean stop)")
        #expect(back.allLogs.contains { $0.contains("WARN") && $0.contains("Back after 9 h 34 min off (unclean stop)") })

        // A quick restart after it: its own line, and the outage is never said twice.
        h.clock.advance(20)
        let again = try await back.restarted()
        let second = try await Self.running(again)
        #expect(await eventually { await Self.downtimes(again).count == 2 })
        await Self.stop(again, second, clean: false)
        #expect(await Self.downtimes(again).last?.note == "Back after 20 s off (clean stop)")
        #expect(!again.allLogs.contains { $0.contains("WARN") && $0.contains("Back after") }, "a restart is no warning")
    }

    @Test func aFirstStartSaysNothing() async throws {
        let h = try await Self.host()
        defer { h.cleanup() }
        await Self.stop(h, try await Self.running(h), clean: true)
        #expect(await Self.downtimes(h).isEmpty)
    }

    @Test func theHeartbeatIsWrittenEachMinute() async throws {
        let h = try await Self.host()
        defer { h.cleanup() }
        let task = try await Self.running(h)
        // The heartbeat's own sleep, next to the account's.
        #expect(await eventually { h.clock.sleeperCount >= 2 })
        for minute in 1...3 {
            h.clock.advance(60)
            let now = h.clock.now()
            #expect(await eventually { Self.lastUp(h) == BrainLastUp(at: now, clean: false) }, "minute \(minute)")
            #expect(await eventually { h.clock.sleeperCount >= 2 })
        }
        await Self.stop(h, task, clean: true)
        #expect(Self.lastUp(h)?.clean == true)
    }

    @Test func aDamagedOrFutureHeartbeatIsNoOutage() {
        #expect(BrainDowntime(since: nil, at: t0) == nil)
        #expect(BrainDowntime(since: BrainLastUp(at: t0 + 60, clean: false), at: t0) == nil, "the clock went back")
        #expect(BrainDowntime.words(59_999) == "59 s")
        #expect(BrainDowntime.words(3_600_000) == "1 h")
        #expect(BrainDowntime.words(133_000) == "2 min")
    }

    // MARK: - The owner of a run hears of it

    /// A run with a phone, cut off, and started again `off` later. Returns the pushes since.
    static func pushesAfter(off: TimeInterval, run: Bool = true, alerts: Bool = true,
                            phase: String = "WAITING", clean: Bool = false) async throws -> [SentPush] {
        let h = try await host()
        defer { h.cleanup() }
        let task = try await running(h)
        let runtime = try #require(h.accounts[account]).runtime
        try await h.host.saveKey(try PushFixtures.key())
        try await runtime.pushes.register(phone)
        if run {
            var track = RunTrack()
            track.phase = phase
            try await runtime.saveRun(RunRecord(run: CpRun(armed: true), startedAt: h.clock.now(), source: "iphone",
                                                device: "iPhone", deviceId: PushFixtures.deviceA, track: track))
        }
        await stop(h, task, clean: clean)
        if !alerts {
            var none = await runtime.settings
            none.alerts.offer = false
            none.alerts.accepted = false
            none.alerts.snoozed = false
            none.alerts.second = false
            none.alerts.move = false
            try JSONEncoder().encode(none).write(to: try #require(h.accounts[account]).dir
                .appendingPathComponent("settings.json"))
        }
        // The harness's centers read the key from the account's folder; production's from the root.
        try FileManager.default.copyItem(at: h.root.appendingPathComponent("apns-key.json"),
                                         to: try #require(h.accounts[account]).dir.appendingPathComponent("apns-key.json"))
        h.clock.advance(off)
        let back = try await h.restarted()
        let again = try await running(back)
        #expect(await eventually { await downtimes(back).count == 1 })
        let pushes = try #require(back.accounts[account])
        await pushes.runtime.pushes.drain()
        await stop(back, again, clean: true)
        return pushes.apns.sent
    }

    /// The outage alerts sent, as the phone shows them: "title" or "title: body".
    static func back(_ sent: [SentPush]) -> [String] {
        sent.compactMap { $0.aps["alert"] as? [String: Any] }
            .filter { ($0["title"] as? String) == "Hearth is back" }
            .map { alert in ["Hearth is back", alert["body"] as? String].compactMap { $0 }.joined(separator: ": ") }
    }

    /// In line as the brain went off: waiting, snoozed (a place kept for later), or offered a charger.
    @Test(arguments: ["WAITING", "PENDING", "PASS", "ACCEPT_PENDING"])
    func aRunInLineIsToldItsPlaceMayBeGone(phase: String) async throws {
        #expect(Self.back(try await Self.pushesAfter(off: 9 * 3600, phase: phase))
            == ["Hearth is back: Hearth was offline 9 h; your place in line may be gone"])
    }

    @Test func aCarThatWasChargingIsToldToCheckIt() async throws {
        #expect(Self.back(try await Self.pushesAfter(off: 3 * 3600, phase: "CHARGING"))
            == ["Hearth is back: Hearth was offline 3 h; check your car's charging"])
    }

    /// Neither in line nor charging (a hold, a fault, a charge that had ended, nothing read yet): no
    /// claim about a place or a charge.
    @Test(arguments: ["PENDING_PLUG_IN", "DIB_PENDING_PLUG_IN", "CHARGING_FAULT", "DIB_PLUG_OUT", "PENDING_PLUG_OUT",
                      "OVER_STAYED", "BLOCKED", "NOT_QUEUED", ""])
    func anyOtherRunIsToldOnlyThatHearthIsBack(phase: String) async throws {
        #expect(Self.back(try await Self.pushesAfter(off: 3 * 3600, phase: phase)) == ["Hearth is back"])
    }

    @Test(arguments: ["WAITING", "CHARGING", "PENDING_PLUG_IN"])
    func aPlannedRestartOrUpdateSendsNothing(phase: String) async throws {
        for minutes in [2.0, 5, 15] {
            let sent = try await Self.pushesAfter(off: minutes * 60, phase: phase, clean: true)
            #expect(Self.back(sent).isEmpty, "\(minutes) min")
        }
    }

    @Test func aCrashRestartOrAnOutageWithNoRunTellsNoOne() async throws {
        #expect(Self.back(try await Self.pushesAfter(off: 120)).isEmpty, "back at once")
        #expect(Self.back(try await Self.pushesAfter(off: 9 * 3600, run: false)).isEmpty, "no run")
        #expect(Self.back(try await Self.pushesAfter(off: 9 * 3600, alerts: false)).isEmpty, "every alert is off")
    }

    // MARK: - The morning of 2026-12-22 (off 09:09:50Z-12:56:09Z and 13:35:02Z-13:37:14Z)

    static func morning(_ time: String) throws -> Date {
        try Date("2026-12-22T\(time)Z", strategy: .iso8601)
    }

    @Test func theMorningOf22DecemberIsAP2AndToldOnce() async throws {
        let h = try await Self.host()
        defer { h.cleanup() }
        h.clock.set(try Self.morning("09:09:50"))
        await Self.stop(h, try await Self.running(h), clean: false)
        h.clock.set(try Self.morning("12:56:09"))
        let back = try await h.restarted()
        let task = try await Self.running(back)
        h.clock.set(try Self.morning("13:35:02"))
        await Self.stop(back, task, clean: true)
        h.clock.set(try Self.morning("13:37:14"))
        let again = try await back.restarted()
        let last = try await Self.running(again)
        #expect(await eventually { await Self.journalled(again).count == 2 })
        await Self.stop(again, last, clean: true)
        #expect(await Self.journalled(again).map(\.note)
            == ["Back after 3 h 46 min off (unclean stop)", "Back after 2 min off (clean stop)"])
        let runtime = try #require(again.accounts[Self.account]).runtime
        let report = try #require(await runtime.dailyHealth(of: h.clock.now()))
        #expect(report.metrics.brainDownMin == 228)
        #expect(report.findings.first { $0.check == "brainDown" }?.text
            == "the brain was off for 3 h 48 min (budget 15 min)")
        #expect(report.status == "p2")

        // A run in line then: the long gap is told, the short one is not.
        #expect(Self.back(try await Self.pushesAfter(off: 3 * 3600 + 46 * 60 + 19))
            == ["Hearth is back: Hearth was offline 3 h 46 min; your place in line may be gone"])
        #expect(Self.back(try await Self.pushesAfter(off: 132, clean: true)).isEmpty)
    }

    /// The day's `downtime` lines, whatever the day.
    static func journalled(_ h: HostHarness) async -> [JournalEntry] {
        guard let runtime = h.accounts[account]?.runtime else { return [] }
        await runtime.journal.flush()
        return await runtime.journal.entries(onDayOf: h.clock.now()).filter { $0.kind == .downtime }
    }

    /// The same morning as 0.3.41 wrote it (calls, then nothing, then calls): the gap alone is not
    /// graded, which is why that report said ok. With the lines a start now writes, it is a P2.
    @Test func thatMorningsJournalIsGradedByItsDowntimeLines() throws {
        func call(_ time: String) throws -> JournalEntry {
            JournalEntry(t: try Self.morning(time), kind: .cpCall).with { $0.host = "map"; $0.outcome = "ok" }
        }
        func off(_ time: String, _ seconds: Int, _ stop: String) throws -> JournalEntry {
            JournalEntry(t: try Self.morning(time), kind: .downtime).with { $0.ms = seconds * 1000; $0.outcome = stop }
        }
        let calls = try ["09:05:00", "09:09:30", "12:56:20", "13:34:50", "13:37:20"].map(call)
        let day = DateInterval(start: try Self.morning("08:00:00"), duration: 86_400)
        func graded(_ lines: [JournalEntry]) -> DailyHealthReport {
            DailyHealth.report(day: "2026-12-22", lines: lines.sorted { $0.t < $1.t }, after: [], partial: false,
                               at: day.end, bounds: day)
        }
        #expect(graded(calls).status == "ok")
        let now = graded(calls + [try off("12:56:09", 13_579, "unclean"), try off("13:37:14", 132, "clean")])
        #expect(now.status == "p2" && now.metrics.brainDownMin == 228)
    }

    // MARK: - The daily self-check counts it

    static func down(_ minutes: Int, endingAt seconds: TimeInterval) -> JournalEntry {
        T.line(.downtime, at: seconds) {
            $0.ms = minutes * 60_000
            $0.outcome = "unclean"
        }
    }

    /// The Los Angeles day of `t0` (09:00 there).
    static let bounds = DateInterval(start: t0 - 9 * 3600, end: t0 + 15 * 3600)

    static func report(_ lines: [JournalEntry], after: [JournalEntry] = []) -> DailyHealthReport {
        DailyHealth.report(day: T.day, lines: lines, after: after, partial: false, at: t0 + 86_400, bounds: bounds)
    }

    @Test func aDayWithAThreeHourGapIsAP2() {
        let r = Self.report([Self.down(180, endingAt: 5 * 3600)])
        #expect(r.metrics.brainDownMin == 180)
        #expect(r.status == "p2")
        #expect(r.findings.first { $0.check == "brainDown" }?.text == "the brain was off for 3 h (budget 15 min)")
    }

    @Test func restartsWithinTheBudgetAreOk() {
        let r = Self.report([Self.down(5, endingAt: 0), Self.down(10, endingAt: 3600)])
        #expect(r.metrics.brainDownMin == 15 && r.status == "ok")
    }

    @Test func anOutageOverMidnightCountsInEachDayByItsPart() {
        // Off from 22:00 to 04:00: 2 h of this day (the line is the next day's), 4 h of the next.
        let overnight = Self.down(360, endingAt: 19 * 3600)
        #expect(Self.report([], after: [overnight]).metrics.brainDownMin == 120)
        let next = DateInterval(start: Self.bounds.end, duration: 86_400)
        let r = DailyHealth.report(day: "2026-12-09", lines: [overnight], after: [], partial: false,
                                   at: t0 + 2 * 86_400, bounds: next)
        #expect(r.metrics.brainDownMin == 240)
    }

    /// Off for three days: the day it began on still counts its own part.
    @Test func theDayAnOutageBeganOnCountsItAfterSeveralDays() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        await h.runtime.tick()
        h.clock.advance(3 * 86_400) // off from 09:00 on the first day
        h.runtime.journal.log(Self.down(3 * 1440, endingAt: 3 * 86_400))
        await h.runtime.journal.flush()
        let report = try #require(await h.runtime.dailyHealth(of: t0))
        #expect(report.metrics.brainDownMin == 15 * 60)
        #expect(report.findings.contains { $0.check == "brainDown" && $0.severity == "p2" })
    }

    @Test func aReportFromBeforeKeepsItsGrade() throws {
        let old = try JSONDecoder().decode(DailyHealthMetrics.self, from: Data(#"{"unreachable":3}"#.utf8))
        #expect(old.brainDownMin == 0 && old.unreachableOffline == 0 && old.unreachable == 3)
    }

    // MARK: - No internet at home is not ChargePoint's fault

    static func call(_ host: String, at seconds: TimeInterval, _ outcome: String = "unreachable") -> JournalEntry {
        T.line(.cpCall, at: seconds) {
            $0.host = host
            $0.outcome = outcome
        }
    }

    static func unreachable(_ lines: [JournalEntry]) -> String? {
        report(lines).findings.first { $0.check == "unreachable" }?.text
    }

    @Test func everyHostUnreachableReadsAsNoInternetAtHome() {
        let lines = (0..<10).map { Self.call($0 % 2 == 0 ? "map" : "account", at: Double($0) * 240) }
        #expect(Self.unreachable(lines) == "10 calls had no reply: no host answered, likely no internet at home (budget 5)")
        #expect(Self.report(lines).metrics.unreachableOffline == 10)
    }

    @Test func oneHostDownWhileAnotherAnswersIsChargePoints() {
        let lines = (0..<10).flatMap { [Self.call("map", at: Double($0) * 240),
                                        Self.call("account", at: Double($0) * 240 + 1, "ok")] }
        #expect(Self.unreachable(lines) == "10 ChargePoint calls had no reply (budget 5)", "as before")
    }

    @Test func aMixedDaySaysHowMany() {
        let offline = (0..<4).map { Self.call($0 % 2 == 0 ? "map" : "account", at: Double($0) * 60) }
        let single = (0..<3).flatMap { [Self.call("map", at: 3600 + Double($0) * 60),
                                        Self.call("map", at: 3630 + Double($0) * 60, "ok")] }
        let text = "7 ChargePoint calls had no reply, 4 of them while no host answered, likely no internet at home (budget 5)"
        #expect(Self.unreachable([Self.call("map", at: -60, "ok")] + offline + [Self.call("map", at: 300, "ok")] + single)
            == text)
    }
}
