import Foundation
import Testing
@testable import BrainCore

/// QA-35 and QA-36 (0.3.26): a Check plugs tap owes no push (it sends none by design), and the
/// self-check counts ChargePoint calls with no reply, slow calls and 403s (any 403 is a P1: the
/// account-risk signal before a DataDome block).
@Suite struct DailyHealthQA35QA36Tests {
    typealias T = DailyHealthTests

    static func report(_ lines: [JournalEntry]) -> DailyHealthReport {
        DailyHealth.report(day: T.day, lines: lines, after: [], partial: false, at: t0 + 86_400)
    }

    static func call(at seconds: TimeInterval, outcome: String = "ok", http: Int? = 200, ms: Int = 400,
                     gateWaitMs: Int? = nil) -> JournalEntry {
        T.line(.cpCall, at: seconds) {
            $0.call = "userStatus"
            $0.outcome = outcome
            $0.http = http
            $0.ms = ms
            $0.gateWaitMs = gateWaitMs
        }
    }

    // MARK: - QA-35

    @Test func aCheckPlugsTapOwesNoPush() {
        let lines = [
            T.request("c1", "checkPlugs", at: 0), T.done("c1", "checkPlugs", at: 1, ms: 1000),
            T.request("j1", "join", at: 100), T.done("j1", "join", at: 102, ms: 2000),
            T.push("widgets", at: 103),
        ]
        let report = Self.report(lines)
        #expect(report.metrics.commands == 1 && report.metrics.commandsWithoutPush == 0)
        #expect(report.status == "ok")
    }

    /// The 2026-12-16 replay: nine Check plugs taps and two commands that pushed: no P1.
    @Test func theTwelveSixteenReplayIsOk() {
        var lines: [JournalEntry] = []
        for (index, at) in [0.0, 3000, 5000, 8000, 9000, 12000, 15000, 22000, 39000].enumerated() {
            lines += [T.request("c\(index)", "checkPlugs", at: at), T.done("c\(index)", "checkPlugs", at: at + 2, ms: 2000)]
        }
        lines += [T.request("ja", "joinAuto", at: 10), T.done("ja", "joinAuto", at: 12, ms: 2000), T.push("widgets", at: 14)]
        lines += [T.request("sn", "snooze", at: 2700), T.done("sn", "snooze", at: 2701, ms: 900), T.push("liveUpdate", at: 2702)]
        let report = Self.report(lines.sorted { $0.t < $1.t })
        #expect(report.metrics.commands == 2 && report.metrics.commandsWithoutPush == 0)
        #expect(!report.findings.contains { $0.check == "commandsWithoutPush" })
        #expect(report.metrics.requestsNeverClosed == 0, "each plug check still closed")
    }

    @Test func aJoinWithNoPushIsStillAP1() {
        let report = Self.report([T.request("j1", "join", at: 0), T.done("j1", "join", at: 2, ms: 2000),
                                  T.push("widgets", at: 500)])
        #expect(report.findings.contains { $0.check == "commandsWithoutPush" && $0.severity == "p1" })
    }

    @Test func aCheckPlugsThatNeverClosesIsStillAP1() {
        let report = Self.report([T.request("c1", "checkPlugs", at: 0)])
        #expect(report.findings.contains { $0.check == "requestsNeverClosed" && $0.severity == "p1" })
    }

    // MARK: - QA-36

    @Test func timeoutsAnd403sAreCountedAndFlagged() {
        let lines = (0..<6).map { Self.call(at: Double($0) * 60, outcome: "unreachable", http: nil, ms: 10_000) }
            + [Self.call(at: 600, outcome: "http", http: 403, ms: 300)]
        let report = Self.report(lines)
        #expect(report.metrics.unreachable == 6 && report.metrics.http403 == 1)
        #expect(report.findings.contains { $0.check == "unreachable" && $0.severity == "p2" })
        #expect(report.findings.contains { $0.check == "http403" && $0.severity == "p1" }, "a 403 is at least a P1")
        #expect(report.status == "p1")
    }

    @Test func aDataDomeBlockIsNotAlsoCountedAsA403() {
        let report = Self.report([Self.call(at: 0, outcome: "dataDome", http: 403)])
        #expect(report.metrics.dataDomeBlocks == 1 && report.metrics.http403 == 0)
    }

    @Test func oneTimeoutStaysOk() {
        let report = Self.report([Self.call(at: 0, outcome: "unreachable", http: nil, ms: 10_000), Self.call(at: 30)])
        #expect(report.metrics.unreachable == 1)
        #expect(report.status == "ok")
    }

    @Test func aCallWithNoReplyIsNeverAlsoSlow() {
        let report = Self.report((0...DailyHealthBudget.slowCallsPerDay).map {
            Self.call(at: Double($0), outcome: "unreachable", http: nil, ms: 10_000)
        })
        #expect(report.metrics.slowCalls == 0 && report.metrics.unreachable == DailyHealthBudget.slowCallsPerDay + 1)
    }

    /// The brain's own slow calls (QA-85, 0.3.41: queued 1 s or more); ChargePoint's alone are external.
    @Test func slowCallsOverTheBudgetAreAP2() {
        let few = Self.report((0..<DailyHealthBudget.slowCallsPerDay).map {
            Self.call(at: Double($0), ms: 4271, gateWaitMs: 1200)
        })
        #expect(few.metrics.slowCalls == DailyHealthBudget.slowCallsPerDay && few.status == "ok")
        let many = Self.report((0...DailyHealthBudget.slowCallsPerDay).map {
            Self.call(at: Double($0), ms: 4271, gateWaitMs: 1200)
        })
        #expect(many.findings.contains { $0.check == "slowCalls" && $0.severity == "p2" })
    }
}
