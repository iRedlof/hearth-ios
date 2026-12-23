import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// QA-181: the evidence each charge leaves (its session's age, the error replies' shape, the first
/// numbers), and the stale sign-in's guard for the other accounts of the brain.
@Suite struct BrainChargeSessionTests {
    typealias S = BrainStaleChargingSessionTests
    typealias R = BrainLiveReadsTests
    typealias W = ChargeSessionWords

    static func lines(_ h: RuntimeHarness) async -> [JournalEntry] {
        await h.runtime.journal.flush()
        return await h.runtime.journal.entries(since: t0 - 86_400, limit: 20_000).entries.filter { $0.kind == .chargeSession }
    }

    static func today(_ h: RuntimeHarness) async throws -> DailyHealthReport {
        await h.runtime.journal.flush()
        return try #require(await h.runtime.dailyHealth(of: h.clock.now()))
    }

    // MARK: - The reply's shape, never its text

    @Test func anErrorsShapeSaysWhichKeyAndItsCodeAndNoText() {
        let secret = "secret-words 1234567890"
        let cases: [(String, String)] = [
            (#"{"error":401}"#, "error in the reply (number, code 401)"),
            (#"{"error":"401"}"#, "error in the reply (text, code 401)"),
            (#"{"error":true}"#, "error in the reply (true or false)"),
            (#"{"error":""}"#, "error in the reply (empty text)"),
            (#"{"error":["\#(secret)"]}"#, "error in the reply (list)"),
            (#"{"error":{"message":"\#(secret)","status":"403"}}"#, "error in the reply (object, code 403)"),
            (#"{"error":{"message":"\#(secret)"}}"#, "error in the reply (object)"),
            (#"{"error":{"code":1234567890}}"#, "error in the reply (object)"),
            (#"{"error":{"code":4.5}}"#, "error in the reply (object)"),
            (#"{"error":\#(Int.min)}"#, "error in the reply (number)"),
            (#"{"error":"\#(Int.min)"}"#, "error in the reply (text)"),
            (#"{"error":\#(Int.max)}"#, "error in the reply (number)"),
            (#"{"error":{"code":-9223372036854775809,"status":1e300}}"#, "error in the reply (object)"),
            (#"{"error":-99999.5}"#, "error in the reply (number)"),
            (#"{"error":-99999}"#, "error in the reply (number, code -99999)"),
            (#"{"error":100000}"#, "error in the reply (number)"),
            (#"{"error":"\#(String(repeating: "9", count: 5000))"}"#, "error in the reply (text)"),
            (#"{"error":null,"charging_status":{"error_message":"\#(secret)","error_code":7}}"#,
             "error_message in charging_status (text, code 7)"),
        ]
        for (body, shape) in cases {
            #expect(StaleNumbersPolicy.emptyShape(body) == "an error in the reply: " + shape, "\(body)")
        }
    }

    @Test func theLogSaysWhetherAnErrorKeyCameAndWhatCameWithIt() throws {
        let secret = "secret-words 1234567890", id = 987_654
        let cases: [(String, String, Bool)] = [
            (#"{"charging_status":{"session_id":\#(id),"energy_kwh":3.2,"session_time":60000}}"#, "error missing · energy yes · minutes yes", true),
            (#"{"charging_status":{"session_id":\#(id),"error":null,"energy_kwh":3.2}}"#, "error null · energy yes · minutes no", true),
            (#"{"error":null,"charging_status":{"error_message":null}}"#, "error null · energy no · minutes no", false),
            (#"{"charging_status":{"error":"\#(secret)","error_message":null,"energy_kwh":3.2,"charging_time":"60000"}}"#,
             "error present · energy yes · minutes yes", false),
            (#"{"error":{"message":"\#(secret)"}}"#, "error present · energy no · minutes no", false),
            ("not json", "error missing · energy no · minutes no", false),
        ]
        for (body, words, numbers) in cases {
            #expect(StaleNumbersPolicy.errorAndNumbers(body) == words, "\(body)")
            #expect((StaleNumbersPolicy.classify(body) == .numbers) == numbers, "a real error beside numbers is as before: \(body)")
            let line = AccountRuntime.chargingNumbers(body)
            #expect(!line.contains("secret") && !line.contains("1234567890") && !line.contains("\(id)"))
        }
    }

    // MARK: - The watch

    @Test func aSessionIsOlderOnlyWhenItWasThereBeforeTheCharge() {
        var watch = ChargeSessionWatch()
        let idle = watch.reading(charging: nil, at: t0)
        let first = watch.reading(charging: 1, at: t0 + 60)
        #expect(!idle && first)
        let again = watch.reading(charging: 1, at: t0 + 120)
        #expect(!again)
        #expect(watch.age(of: t0) == W.predates)
        #expect(watch.age(of: t0 + 30) == W.unknown, "between the two readings")
        #expect(watch.age(of: t0 + 60) == W.newer)
        #expect(watch.age(of: nil) == W.unknown)
        // An odd reading without it is no end; another session is another charge.
        _ = watch.reading(charging: nil, at: t0 + 180)
        let same = watch.reading(charging: 1, at: t0 + 240)
        let other = watch.reading(charging: 2, at: t0 + 300)
        #expect(!same && other)
        var restarted = ChargeSessionWatch()
        let seen = restarted.reading(charging: 1, at: t0)
        #expect(seen)
        #expect(restarted.before == nil && restarted.age(of: t0 - 60) == W.unknown)
        #expect(restarted.age(of: t0 + 60) == W.newer)
    }

    @Test func aReplyWhoseCodeChangesEachTimeIsNotLoggedForEver() {
        var watch = ChargeSessionWatch()
        _ = watch.reading(charging: 1, at: t0)
        let new = (0..<50).filter { watch.newShape("code \($0)") }.count
        #expect(new == ChargeSessionWatch.mostShapes)
    }

    // MARK: - Journal and daily report

    @Test func aHealthyChargeOnAnOldSessionLeavesTwoLines() async throws {
        let detail = S.Detail()
        detail.set(.numbers(1))
        let h = try await S.charging(detail)
        defer { h.cleanup() }
        await h.runFor(1800)
        let lines = await Self.lines(h)
        #expect(lines.map(\.outcome) == [W.started, W.numbers], "\(lines.map(\.note))")
        #expect(lines.first?.why == nil && lines.last?.why == W.predates)
        #expect((lines.last?.ms ?? 0) >= (lines.first?.ms ?? .max))
        let charge = try #require(try await Self.today(h).metrics.charges.first)
        #expect(charge.startSeen && charge.emptyReplies.isEmpty && charge.numbersSessionPredates == true)
        #expect((charge.numbersAfterSec ?? .max) < 60)
    }

    /// 2026-12-21 in its real order (`BrainHonestNumbersTests`): error replies, the stale sign-in refused
    /// at the fourth, the detail's 401, the account host's, the sign-in, the numbers.
    @Test func theChargeOf21DecemberIsToldInTheReport() async throws {
        let detail = S.Detail()
        detail.set(BrainHonestNumbersTests.error)
        let h = try await S.charging(detail)
        defer { h.cleanup() }
        let start = h.clock.now(), logins = h.stub.count(.login)
        h.stub.script(.login, [.http(403, body: StubBodies.dataDomeBlock)])
        while h.clock.now() < start + 5760 { await h.runFor(30) }
        let reads = h.stub.count(.chargingDetail)
        detail.set(.reply(401, "{}"))
        await S.untilDetailReads(h, reads + 1)
        detail.set(.numbers(10.4))
        h.stub.script(.inlineStatus, [.http(401, body: "{}")])
        for _ in 0..<400 where h.stub.count(.chargingDetail) == reads + 1 { await h.runFor(10) }
        await h.runFor(300)
        #expect(h.stub.count(.login) == logins + 2, "the evidence signs in for nothing")
        let shape = "an error in the reply: error_message in charging_status (text) · error present · energy no · minutes no"
        let lines = await Self.lines(h)
        #expect(lines.map(\.outcome) == [W.started, W.reply, W.numbers], "\(lines.map(\.note))")
        #expect(lines.dropFirst().first?.why == shape, "once, not for each of ~40 replies")
        #expect(lines.last?.why == W.newer)
        #expect(h.logs.lines.contains { $0.contains("Charging detail: no numbers in the reply (\(shape))") })
        let charges = try await Self.today(h).metrics.charges
        #expect(charges.count == 1)
        let charge = try #require(charges.first)
        #expect(charge.emptyReplies == [shape] && charge.numbersSessionPredates == false)
        #expect((charge.numbersAfterSec ?? 0) > 5700 && (charge.numbersSessionAgeMin ?? .max) < 10)
    }

    @Test func aRestartInACharge() async throws {
        let detail = S.Detail()
        detail.set(BrainHonestNumbersTests.error)
        let first = try await S.charging(detail)
        defer { first.cleanup() }
        await S.untilDetailReads(first, 1)
        await first.runFor(10)
        await first.runtime.journal.flush()
        await first.runtime.retire()
        detail.set(.numbers(2))
        let h = try await first.restarted()
        await h.runFor(400)
        let lines = await Self.lines(h)
        #expect(lines.map(\.outcome) == [W.started, W.reply, W.started, W.numbers], "\(lines.map(\.note))")
        #expect(lines[2].why == W.startNotSeen && lines[3].why == W.unknown, "nothing is claimed of a start not seen")
        let charges = try await Self.today(h).metrics.charges
        #expect(charges.count == 1 && charges.first?.startSeen == true, "one charge")
        #expect(charges.first?.numbersAfterSec != nil && charges.first?.numbersSessionPredates == nil)
    }

    @Test func theReportFollowsAChargePastMidnightAndCountsItOnce() {
        typealias D = DailyHealthTests
        func line(_ outcome: String, _ at: TimeInterval, why: String? = nil, min: Int = 0) -> JournalEntry {
            D.line(.chargeSession, at: at) {
                $0.outcome = outcome
                $0.why = why
                $0.ms = min * 60_000
            }
        }
        let day = [line(W.started, 0, min: 90), line(W.numbers, 20, why: W.predates, min: 90),
                   D.state("CHARGING", "NOT_QUEUED", at: 4000), line(W.started, 5000, min: 200), line(W.reply, 5020, why: "x")]
        let next = [line(W.numbers, 9000, why: W.newer, min: 1), line(W.started, 20_000), line(W.numbers, 20_010)]
        let report = D.report(day, after: next)
        let charges = report.metrics.charges
        #expect(charges.map(\.sessionAgeMin) == [90, 200])
        #expect(charges.map(\.numbersAfterSec) == [20, 4000])
        #expect(charges.map(\.numbersSessionPredates) == [true, false])
        #expect(charges.last?.emptyReplies == ["x"])
        #expect(report.status == "ok" && report.findings.isEmpty, "told, never a grade")
    }

    @Test func aReportFromBeforeItIsReadWithNone() throws {
        let kept = try JSONDecoder().decode(DailyHealthMetrics.self, from: Data(#"{"runs":2}"#.utf8))
        #expect(kept.charges.isEmpty && kept.runs == 2)
    }

    // MARK: - The guard

    @Test func noStaleSignInWhileAnotherAccountHasARun() async throws {
        let h = try await S.charging(S.Detail())
        defer { h.cleanup() }
        let other = try #require(AccountId(rawValue: "acc_TEST0002")), logins = h.stub.count(.login)
        let runs = await h.runtime.context.runs
        runs.set(other, running: true)
        await S.untilDetailReads(h, 8)
        #expect(h.stub.count(.login) == logins)
        let held = await S.watchLines(h).filter { $0.outcome == "held" }
        #expect(held.map(\.note) == ["Session stale; not signing in now (another account has a run); once when allowed"])
        #expect(try await S.unavailableShown(h), "the surfaces are as honest meanwhile")
        let reads = h.stub.count(.chargingDetail)
        runs.set(other, running: false)
        await S.untilDetailReads(h, reads + 1)
        #expect(h.stub.count(.login) == logins + 1, "its one sign-in was not spent by the wait")
        await h.runFor(3600)
        #expect(h.stub.count(.login) == logins + 1)
    }

    /// The stale count was nearly there when the charge ended: no sign-in after it.
    @Test func noStaleSignInOnceTheChargeIsEnding() async throws {
        let h = try await S.charging(S.Detail())
        defer { h.cleanup() }
        await S.untilDetailReads(h, 3)
        let logins = h.stub.count(.login)
        h.stub.setDefault(.userStatus, .http(200, body: BrainRunPushTests.plugOut))
        await h.runFor(1800)
        #expect(h.stub.count(.login) == logins)
    }

    /// A run is known to every account of the brain from its start to its end, also after a restart, and
    /// a removed account's is forgotten.
    @Test func theAccountsShareWhichHasARun() async throws {
        let a = AccountHostTests.accountA, b = AccountHostTests.accountB
        let h = try await HostHarness.make(ids: [a, b])
        defer { try? FileManager.default.removeItem(at: h.root) }
        _ = try await h.host.create(nickname: "A")
        _ = try await h.host.create(nickname: "B")
        let first = try #require(h.accounts[a]), second = try #require(h.accounts[b])
        let runs = await second.runtime.context.runs
        let firsts = await first.runtime.context.runs
        #expect(runs === firsts && !runs.another(than: b))
        await first.runtime.tick()
        try await first.runtime.saveRun(RunRecord(run: CpRun(armed: false), startedAt: h.clock.now(), source: "dashboard",
                                                    device: "dashboard"))
        #expect(runs.another(than: b) && !runs.another(than: a))
        let again = try await h.restarted()
        for unit in again.accounts.all {
            unit.stub.setDefault(.userStatus, .offline(.timedOut)) // a reading would end the run
            await unit.runtime.tick()
        }
        let restarted = try #require(again.accounts[b])
        let next = await restarted.runtime.context.runs
        #expect(next.another(than: b), "a restart knows it too")
        try await again.host.remove(a)
        #expect(!next.another(than: b))
    }
}
