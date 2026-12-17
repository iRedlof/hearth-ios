import Foundation
import Testing
@testable import BrainCore

/// The daily self-check's arithmetic on hand-made journal lines: each budget, each finding's
/// severity, the percentiles and the look past midnight. The budgets are pinned: a change to one
/// is a deliberate change to this file.
@Suite struct DailyHealthTests {
    // t0 is 2026-12-08 09:00 in Los Angeles.
    static let day = "2026-12-08"

    static func line(_ kind: JournalEntry.Kind, at seconds: TimeInterval,
                     _ change: (inout JournalEntry) -> Void = { _ in }) -> JournalEntry {
        JournalEntry(t: t0 + seconds, kind: kind).with(change)
    }

    static func request(_ id: String, _ command: String, at seconds: TimeInterval, source: String = "iphone")
        -> JournalEntry {
        line(.request, at: seconds) {
            $0.request = id
            $0.command = command
            $0.source = source
        }
    }

    static func done(_ id: String, _ command: String, at seconds: TimeInterval, ms: Int, outcome: String = "finished")
        -> JournalEntry {
        line(.requestDone, at: seconds) {
            $0.request = id
            $0.command = command
            $0.outcome = outcome
            $0.ms = ms
        }
    }

    static func push(_ type: String, at seconds: TimeInterval, alert: String? = nil, outcome: String = "sent")
        -> JournalEntry {
        line(.push, at: seconds) {
            $0.push = type
            $0.outcome = outcome
            $0.alert = alert
        }
    }

    /// A reading line. An offer's says by default that its alert was on and a run's phone was there
    /// (0.3.24); `alert: nil, owned: nil` is a line from before 0.3.24.
    static func state(_ from: String?, _ to: String, at seconds: TimeInterval, deadline: TimeInterval? = nil,
                      charging: Bool = false, alert: Bool? = true, owned: Bool? = true) -> JournalEntry {
        line(.state, at: seconds) {
            $0.from = from
            $0.to = to
            $0.deadline = deadline.map { t0 + $0 }
            $0.charging = charging
            if to == "ACCEPT_PENDING" {
                $0.offerAlert = alert
                $0.owned = owned
            }
        }
    }

    static func call(_ name: String, at seconds: TimeInterval, http: Int = 200, outcome: String = "ok") -> JournalEntry {
        line(.cpCall, at: seconds) {
            $0.call = name
            $0.http = http
            $0.outcome = outcome
        }
    }

    static func report(_ lines: [JournalEntry], after: [JournalEntry] = [], partial: Bool = false,
                       at seconds: TimeInterval = 86_400) -> DailyHealthReport {
        DailyHealth.report(day: day, lines: lines.sorted { $0.t < $1.t }, after: after, partial: partial,
                           at: t0 + seconds)
    }

    /// A good day: a join pushed within a second, an offer told by the Live Activity's alert, a
    /// plug-in seen 30 s after the read before it, the charging numbers every 150 s, and the run's
    /// end told.
    static var goodDay: [JournalEntry] {
        var lines: [JournalEntry] = [
            request("r1", "join", at: 0), done("r1", "join", at: 1.2, ms: 1200), push("liveUpdate", at: 2),
            line(.run, at: 1.2) { $0.outcome = "started" },
            state(nil, "WAITING", at: 30),
            state("WAITING", "ACCEPT_PENDING", at: 600, deadline: 1800),
            push("liveUpdate", at: 601, alert: "cp.offer"),
            request("r2", "accept", at: 700), done("r2", "accept", at: 702, ms: 2000), push("widgets", at: 703),
            state("ACCEPT_PENDING", "PENDING_PLUG_IN", at: 703, deadline: 3000),
            call("userStatus", at: 1000), call("userStatus", at: 1030),
            state("PENDING_PLUG_IN", "NOT_QUEUED", at: 1031, charging: true),
        ]
        for n in 0..<6 { lines.append(call("chargingDetail", at: 1031 + Double(n) * 150)) }
        lines += [line(.run, at: 2000) { $0.outcome = "ended" }, push("liveEnd", at: 2001)]
        return lines
    }

    @Test func theBudgetsArePinned() {
        #expect(DailyHealthBudget.commandPush == 5)
        #expect(DailyHealthBudget.offerAlert == 60)
        #expect(DailyHealthBudget.runEndTold == 60)
        #expect(DailyHealthBudget.plugInDetectMs == 75_000)
        #expect(DailyHealthBudget.chargingDetailGapMs == 330_000)
        #expect(DailyHealthBudget.commandP90Ms == 10_000)
        #expect(DailyHealthBudget.signInsPerDay == 10)
        #expect(SelfCheckPolicy.hour == 8 && SelfCheckPolicy.keepDays == 30)
    }

    @Test func aGoodDayIsOk() {
        let r = Self.report(Self.goodDay)
        #expect(r.status == "ok", "\(r.findings)")
        #expect(r.findings.isEmpty)
        let m = r.metrics
        #expect(m.requests == 2 && m.commands == 2 && m.commandsWithoutPush == 0)
        #expect(m.commandPushMs.p50 == 800 && m.commandPushMs.max == 1000, "pushed 0.8 s and 1 s after they ended")
        #expect(m.offers == 1 && m.offersWithoutAlert == 0)
        #expect(m.plugIns == 1 && m.plugInDetectMs.max == 30_000)
        #expect(m.chargingDetailGapMs.count == 5 && m.chargingDetailGapMs.max == 150_000)
        #expect(m.commandMs["join"]?.p50 == 1200 && m.commandMs["accept"]?.p90 == 2000)
        #expect(m.runs == 1 && m.runsEndedSilently == 0 && m.requestsNeverClosed == 0)
    }

    /// QA-01 (2026-12-16, production): with Auto off an offer sent only a widget push.
    @Test func anOfferWithOnlyAWidgetPushIsP0() {
        let lines = [Self.state(nil, "WAITING", at: 0), Self.state("WAITING", "ACCEPT_PENDING", at: 60, deadline: 1260),
                     Self.push("widgets", at: 64), Self.push("liveUpdate", at: 65),
                     Self.state("ACCEPT_PENDING", "ACCEPT_PENDING", at: 95, deadline: 1260)]
        let r = Self.report(lines)
        #expect(r.status == "p0")
        #expect(r.metrics.offers == 1, "the same offer read again is one offer")
        #expect(r.findings.first == DailyHealthFinding(severity: "p0", check: "offersWithoutAlert", count: 1,
                                                       text: "1 of 1 offers had no alert within 60 s"))
    }

    /// Coordinator ruling 2026-12-17: an offer whose alert the owner turned off, or one seen with no
    /// run (no run's phone to tell), is never a P0.
    @Test func anOfferWithItsAlertOffOrNoRunIsNotP0() {
        let off = Self.state("WAITING", "ACCEPT_PENDING", at: 60, deadline: 1260).with {
            $0.offerAlert = false
            $0.owned = true
        }
        let r = Self.report([Self.state(nil, "WAITING", at: 0), off, Self.push("widgets", at: 64)])
        #expect(r.status == "ok", "\(r.findings)")
        #expect(r.metrics.offers == 1 && r.metrics.offersNotAlerted == 1 && r.metrics.offersWithoutAlert == 0)

        let noRun = Self.state(nil, "ACCEPT_PENDING", at: 60, deadline: 1260).with {
            $0.offerAlert = true
            $0.owned = false
        }
        #expect(Self.report([noRun]).status == "ok")

        let on = Self.state(nil, "ACCEPT_PENDING", at: 60, deadline: 1260).with {
            $0.offerAlert = true
            $0.owned = true
        }
        let missed = Self.report([on, Self.push("widgets", at: 64)])
        #expect(missed.status == "p0", "the alert was on and due: a miss")
    }

    /// Independent review (CRITICAL): a line from before 0.3.24 says neither field, so its offer is
    /// not due an alert. The first check after an upgrade is never a false P0.
    @Test func anOfferLineWithoutTheNewFieldsIsNotDue() {
        let old = Self.state("WAITING", "ACCEPT_PENDING", at: 60, deadline: 1260, alert: nil, owned: nil)
        let r = Self.report([Self.state(nil, "WAITING", at: 0), old, Self.push("widgets", at: 64)])
        #expect(r.status == "ok", "\(r.findings)")
        #expect(r.metrics.offersNotAlerted == 1 && r.metrics.offersWithoutAlert == 0)
        let halfOld = Self.state(nil, "ACCEPT_PENDING", at: 60, deadline: 1260, alert: true, owned: nil)
        #expect(Self.report([halfOld]).status == "ok")
    }

    @Test func aSecondOfferIsCountedAndAnAlertPushTellsIt() {
        let lines = [Self.state(nil, "ACCEPT_PENDING", at: 0, deadline: 1200), Self.push("alert", at: 3, alert: "cp.offer"),
                     Self.state("ACCEPT_PENDING", "PASS", at: 100), Self.state("PASS", "ACCEPT_PENDING", at: 2000, deadline: 3200),
                     Self.push("alert", at: 2070, alert: "cp.offer")]
        let r = Self.report(lines)
        #expect(r.metrics.offers == 2)
        #expect(r.metrics.offersWithoutAlert == 1, "the second alert came after 70 s")
    }

    @Test func aCommandWithNoPushWithinFiveSecondsIsP1() {
        let lines = [Self.request("r1", "leave", at: 0), Self.done("r1", "leave", at: 1, ms: 1000),
                     Self.push("widgets", at: 6.5)]
        let r = Self.report(lines)
        #expect(r.status == "p1")
        #expect(r.metrics.commandsWithoutPush == 1)
        #expect(r.findings.map(\.check) == ["commandsWithoutPush"])
    }

    @Test func noPhoneToPushToOrAnAutoStepIsNotACommand() {
        let noPhone = [Self.request("r1", "join", at: 0), Self.done("r1", "join", at: 1, ms: 1000)]
        #expect(Self.report(noPhone).metrics.commands == 0, "no push line at all: nothing to push to")
        let auto = [Self.request("r1", "accept", at: 0, source: "auto"), Self.done("r1", "accept", at: 1, ms: 900),
                    Self.push("widgets", at: 100)]
        #expect(Self.report(auto).metrics.commands == 0, "Auto's own steps are not the owner's commands")
    }

    @Test func aPushJustAfterMidnightCounts() {
        let lines = [Self.request("r1", "join", at: 15 * 3600 - 3), Self.done("r1", "join", at: 15 * 3600 - 2, ms: 1000)]
        let r = Self.report(lines, after: [Self.push("liveUpdate", at: 15 * 3600 + 1)])
        #expect(r.metrics.commandsWithoutPush == 0)
    }

    @Test func aRunThatEndedUntoldIsP1() {
        let lines = [Self.line(.run, at: 0) { $0.outcome = "started" }, Self.push("liveUpdate", at: 1),
                     Self.line(.run, at: 500) { $0.outcome = "ended" }, Self.push("widgets", at: 502)]
        let r = Self.report(lines)
        #expect(r.metrics.runsEndedSilently == 1)
        #expect(r.status == "p1")
    }

    @Test func aRequestThatNeverClosedIsP1UnlessItIsStillRunning() {
        let lines = [Self.request("r1", "join", at: 0)]
        #expect(Self.report(lines).metrics.requestsNeverClosed == 1)
        #expect(Self.report(lines, partial: true, at: 300).metrics.requestsNeverClosed == 0, "5 min in: still running")
        #expect(Self.report(lines, partial: true, at: 700).metrics.requestsNeverClosed == 1)
    }

    @Test func callsSignInsAndDataDomeAreCounted() {
        var lines = [Self.call("userStatus", at: 0, http: 401, outcome: "unauthorized"),
                     Self.call("profile", at: 1, http: 504, outcome: "http"),
                     Self.call("userStatus", at: 2, http: 403, outcome: "dataDome"),
                     Self.line(.cpCall, at: 3) { $0.outcome = "held" }]
        for n in 0..<11 { lines.append(Self.line(.signIn, at: 10 + Double(n)) { $0.outcome = n == 0 ? "failed" : "ok" }) }
        let r = Self.report(lines)
        let m = r.metrics
        #expect(m.cpCalls == 4 && m.http401 == 1 && m.http504 == 1 && m.dataDomeBlocks == 1 && m.gateHeld == 1)
        #expect(m.signIns == 11 && m.signInFailures == 1)
        #expect(r.status == "p1")
        #expect(r.findings.map(\.check) == ["dataDomeBlocks", "signIns"])
    }

    @Test func slowCadencesAreP2() {
        let lines = [Self.call("userStatus", at: 0), Self.call("userStatus", at: 90),
                     Self.state("PENDING_PLUG_IN", "NOT_QUEUED", at: 91, charging: true),
                     Self.call("chargingDetail", at: 100), Self.call("chargingDetail", at: 500)]
        let r = Self.report(lines)
        #expect(r.status == "p2")
        #expect(r.findings.map(\.check) == ["plugInDetect", "chargingDetailCadence"])
        #expect(r.metrics.plugInDetectMs.max == 90_000 && r.metrics.chargingDetailGapMs.max == 400_000)
    }

    @Test func aSlowCommandIsP2() {
        var lines: [JournalEntry] = []
        for n in 0..<10 {
            let at = Double(n) * 100
            lines += [Self.request("r\(n)", "snooze", at: at), Self.done("r\(n)", "snooze", at: at + 1, ms: n == 9 ? 12_000 : 900),
                      Self.push("liveUpdate", at: at + 2)]
        }
        let r = Self.report(lines)
        #expect(r.metrics.commandMs["snooze"] == DailyHealthStat(Array(repeating: 900, count: 9) + [12_000]))
        #expect(r.metrics.commandMs["snooze"]?.p90 == 900, "nearest rank: the 9th of 10")
        #expect(r.findings.isEmpty)
        lines += [Self.request("x", "snooze", at: 1990), Self.done("x", "snooze", at: 2000, ms: 15_000),
                  Self.push("liveUpdate", at: 2001)]
        let slow = Self.report(lines)
        #expect(slow.findings.map(\.check) == ["snoozeLatency"])
    }

    @Test func percentilesAreNearestRank() {
        let stat = DailyHealthStat(Array(stride(from: 1000, through: 100, by: -100)))
        #expect(stat == DailyHealthStat([100, 200, 300, 400, 500, 600, 700, 800, 900, 1000]))
        #expect(stat.count == 10 && stat.p50 == 500 && stat.p90 == 900 && stat.max == 1000)
        #expect(DailyHealthStat([]).p50 == nil)
        #expect(DailyHealthStat([7]).p90 == 7)
    }
}
