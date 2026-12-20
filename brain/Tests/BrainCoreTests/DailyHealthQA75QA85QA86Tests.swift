import Foundation
import Testing
@testable import BrainCore

/// QA-75, QA-85 and QA-86 (0.3.41):
/// - a widget joinAuto is a timed command like a join: its latency is followed, and its push
///   against the 5 s budget;
/// - a slow ChargePoint call is split into ChargePoint's time on the wire and the brain's own
///   queueing: one slow only on ChargePoint's side is "external" and never raises the grade;
/// - a phone read the phone cancelled itself (URLError -999) is counted apart, never as failed.
@Suite struct DailyHealthQA75QA85QA86Tests {
    typealias T = DailyHealthTests

    static func report(_ lines: [JournalEntry], phone: [JournalEntry] = []) -> DailyHealthReport {
        DailyHealth.report(day: T.day, lines: lines.sorted { $0.t < $1.t }, after: [], partial: false,
                           at: t0 + 86_400, phone: phone)
    }

    // MARK: - QA-75

    /// The 12-18 widget joinAuto: request 16:38:01, done 2.7 s later, the widget push 2 s after.
    static func widgetJoinAuto(at seconds: TimeInterval = 0, ms: Int = 2700, pushAfter: TimeInterval = 2.1)
        -> [JournalEntry] {
        let done = seconds + Double(ms) / 1000
        return [T.request("ja", "joinAuto", at: seconds).with { $0.via = "widget" },
                T.done("ja", "joinAuto", at: done, ms: ms), T.push("widgets", at: done + pushAfter)]
    }

    @Test func aWidgetJoinAutoIsACommandWithItsPushAndLatency() {
        let m = Self.report(Self.widgetJoinAuto()).metrics
        #expect(m.commands == 1 && m.commandsWithoutPush == 0)
        #expect(m.commandPushMs.count == 1 && m.commandPushMs.max == 2100)
        #expect(m.commandMs["joinAuto"] == DailyHealthStat([2700]), "\(m.commandMs)")
    }

    @Test func aJoinAutoWithNoPushWithinFiveSecondsIsAP1() {
        let r = Self.report(Self.widgetJoinAuto(pushAfter: 6))
        #expect(r.metrics.commandsWithoutPush == 1)
        #expect(r.findings.contains { $0.check == "commandsWithoutPush" && $0.severity == "p1" })
    }

    @Test func aSlowJoinAutoIsOverItsLatencyBudget() {
        let r = Self.report(Self.widgetJoinAuto(ms: 11_000))
        #expect(r.findings.contains { $0.check == "joinAutoLatency" && $0.severity == "p2" }, "\(r.findings)")
    }

    @Test func theTimedCommandsArePinned() {
        #expect(DailyHealthBudget.timedCommands == ["join", "joinAuto", "leave", "accept", "snooze"])
    }

    // MARK: - QA-85

    static func call(at seconds: TimeInterval, ms: Int, gateWaitMs: Int?, outcome: String = "ok") -> JournalEntry {
        T.line(.cpCall, at: seconds) {
            $0.call = "userStatus"
            $0.lane = "background"
            $0.outcome = outcome
            $0.http = 200
            $0.ms = ms
            $0.gateWaitMs = gateWaitMs
        }
    }

    /// The 12-19 day: 14 idle user-status reads of 3–7 s on the wire, none waiting over 74 ms.
    static let twelveNineteen: [JournalEntry] = (0..<14).map {
        call(at: Double($0) * 3600, ms: 3021 + $0 * 280, gateWaitMs: [0, 12, 74][$0 % 3])
    }

    @Test func slowCallsOnlyOnChargePointsSideAreExternalAndKeepTheGrade() {
        let r = Self.report(Self.twelveNineteen)
        let m = r.metrics
        #expect(m.slowCalls == 14 && m.slowCallsExternal == 14 && m.slowCallsBrain == 0)
        #expect(r.status == "ok", "\(r.findings)")
        #expect(!r.findings.contains { $0.check == "slowCalls" })
        let external = try? #require(r.findings.first { $0.check == "slowCallsExternal" })
        #expect(external?.severity == "external" && external?.count == 14)
        #expect(external?.text == "14 ChargePoint calls took over 3 s on ChargePoint's side "
            + "(external, budget 10; on the wire up to 6.7 s, queued up to 74 ms)")
    }

    @Test func bothNumbersOfTheSlowCallsAreShown() {
        let m = Self.report(Self.twelveNineteen).metrics
        #expect(m.slowCallWireMs == ["external": DailyHealthStat((0..<14).map { 3021 + $0 * 280 })])
        #expect(m.slowCallGateWaitMs == ["external": DailyHealthStat((0..<14).map { [0, 12, 74][$0 % 3] })])
    }

    /// Each finding's "on the wire up to / queued up to" is over its own calls only.
    @Test func eachFindingsDetailIsOverItsOwnCalls() {
        let external = (0...DailyHealthBudget.slowCallsPerDay).map { Self.call(at: Double($0) * 60, ms: 6000, gateWaitMs: 10) }
        let brain = (0...DailyHealthBudget.slowCallsPerDay).map {
            Self.call(at: 5000 + Double($0) * 60, ms: 2500, gateWaitMs: 2000)
        }
        let r = Self.report(external + brain)
        #expect(r.metrics.slowCallWireMs["external"]?.max == 6000 && r.metrics.slowCallWireMs["brain"]?.max == 2500)
        #expect(r.metrics.slowCallGateWaitMs["external"]?.max == 10 && r.metrics.slowCallGateWaitMs["brain"]?.max == 2000)
        let texts = Dictionary(uniqueKeysWithValues: r.findings.map { ($0.check, $0.text) })
        #expect(texts["slowCallsExternal"]?.hasSuffix("(external, budget 10; on the wire up to 6.0 s, queued up to 10 ms)") == true,
                "\(texts)")
        #expect(texts["slowCalls"]?.hasSuffix("(budget 10; on the wire up to 2.5 s, queued up to 2.0 s)") == true, "\(texts)")
    }

    /// A 0.3.40 report kept on disk has none of 0.3.41's keys: it still decodes (each new key at
    /// its default), so its day is neither graded again nor lost from `/health/daily`.
    @Test func aReportKeptByTheVersionBeforeStillDecodes() throws {
        let phone = [Self.read(outcome: "failed", code: "URLError -1001", at: 10)]
        let current = Self.report(Self.twelveNineteen + phone, phone: phone)
        var json = try #require(try JSONSerialization.jsonObject(
            with: BrainJSON.encoder(timeZone: losAngeles).encode(current)) as? [String: Any])
        var metrics = try #require(json["metrics"] as? [String: Any])
        for key in ["slowCallsExternal", "slowCallsBrain", "slowCallWireMs", "slowCallGateWaitMs"] {
            #expect(metrics.removeValue(forKey: key) != nil, "\(key) is written")
        }
        var phoneMetrics = try #require(metrics["phone"] as? [String: Any])
        #expect(phoneMetrics.removeValue(forKey: "readsCancelled") != nil)
        metrics["phone"] = phoneMetrics
        json["metrics"] = metrics
        let old = try BrainJSON.decoder().decode(DailyHealthReport.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.status == current.status && old.findings == current.findings && old.day == current.day)
        #expect(old.metrics.slowCalls == 14 && old.metrics.cpCalls == current.metrics.cpCalls)
        #expect(old.metrics.slowCallsExternal == 0 && old.metrics.slowCallsBrain == 0)
        #expect(old.metrics.slowCallWireMs.isEmpty && old.metrics.slowCallGateWaitMs.isEmpty)
        #expect(old.metrics.phone?.readsFailed == 1 && old.metrics.phone?.readsCancelled == 0)
    }

    @Test func slowCallsTheBrainQueuedRaiseTheGrade() {
        // Queued 1 s or more, or tipped over the budget by the queue: the brain's own.
        let queued = (0...DailyHealthBudget.slowCallsPerDay).map {
            Self.call(at: Double($0) * 60, ms: $0 % 2 == 0 ? 4000 : 2500, gateWaitMs: 1500)
        }
        let r = Self.report(queued)
        #expect(r.metrics.slowCallsBrain == DailyHealthBudget.slowCallsPerDay + 1 && r.metrics.slowCallsExternal == 0)
        let finding = try? #require(r.findings.first { $0.check == "slowCalls" })
        #expect(finding?.severity == "p2" && r.status == "p2")
        #expect(finding?.text == "11 ChargePoint calls took over 3 s with the brain's queueing "
            + "(budget 10; on the wire up to 4.0 s, queued up to 1.5 s)")
    }

    @Test func aCallTheQueueTippedOverTheBudgetIsTheBrains() {
        let m = Self.report([Self.call(at: 0, ms: 2600, gateWaitMs: 600)]).metrics
        #expect(m.slowCalls == 1 && m.slowCallsBrain == 1 && m.slowCallsExternal == 0)
        let fast = Self.report([Self.call(at: 0, ms: 2000, gateWaitMs: 900)]).metrics
        #expect(fast.slowCalls == 0, "2.9 s in all is under the budget")
    }

    @Test func externalSlowCallsUnderTheBudgetAreNotAFinding() {
        let r = Self.report(Array(Self.twelveNineteen.prefix(DailyHealthBudget.slowCallsPerDay)))
        #expect(r.findings.isEmpty && r.metrics.slowCallsExternal == DailyHealthBudget.slowCallsPerDay)
    }

    @Test func aLineFromBeforeTheGateWaitIsExternalOnlyWhenTheWireWasSlow() {
        let m = Self.report([Self.call(at: 0, ms: 4000, gateWaitMs: nil)]).metrics
        #expect(m.slowCallsExternal == 1, "no gate wait recorded: none was spent")
    }

    @Test func theSlowCallBudgetsArePinned() {
        #expect(DailyHealthBudget.slowCallMs == 3000 && DailyHealthBudget.slowCallsPerDay == 10)
        #expect(DailyHealthBudget.queuedCallMs == 1000)
    }

    // MARK: - QA-86

    static func read(outcome: String, code: String?, http: Int? = nil, at seconds: TimeInterval) -> JournalEntry {
        JournalEntry(t: t0 + seconds, kind: .phone).with {
            $0.source = "phone"
            $0.phoneEvent = "read"
            $0.name = "snapshot"
            $0.outcome = outcome
            $0.code = code
            $0.http = http
            $0.ms = 120
            $0.phoneAt = t0 + seconds
        }
    }

    @Test func aReadThePhoneCancelledIsNotAFailedRead() {
        let phone = [Self.read(outcome: "cancelled", code: "URLError -999", at: 10)]
        let p = try? #require(Self.report(phone, phone: phone).metrics.phone)
        #expect(p?.readsFailed == 0 && p?.readsCancelled == 1)
    }

    @Test func anOlderPhonesCancelledReadIsKnownByItsCode() {
        // Before the phone said "cancelled", the read's outcome was "failed" with the same code.
        let phone = [Self.read(outcome: "failed", code: "URLError -999", at: 10),
                     Self.read(outcome: "failed", code: "CancellationError", at: 20)]
        let p = try? #require(Self.report(phone, phone: phone).metrics.phone)
        #expect(p?.readsFailed == 0 && p?.readsCancelled == 2)
    }

    @Test func realFailedReadsStillCount() {
        let phone = [Self.read(outcome: "failed", code: "URLError -1001", at: 10),
                     Self.read(outcome: "failed", code: "HaError", http: 502, at: 20),
                     Self.read(outcome: "done", code: nil, http: 200, at: 30)]
        let p = try? #require(Self.report(phone, phone: phone).metrics.phone)
        #expect(p?.readsFailed == 2 && p?.readsCancelled == 0)
    }

    /// The 12-19 watch: 4 cancelled snapshot reads at foregrounds, 0 errors.
    @Test func theTwelveNineteenPhoneDayHasNoFailedRead() {
        let phone = [10.0, 400, 417, 900].map { Self.read(outcome: "cancelled", code: "URLError -999", at: $0) }
        let r = Self.report(phone, phone: phone)
        #expect(r.metrics.phone?.readsFailed == 0 && r.metrics.phone?.readsCancelled == 4)
        #expect(r.status == "ok")
    }
}
