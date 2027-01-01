import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// QA-181 (production 0.3.45, 2026-12-30): a charge on a session 8.9 days old. Every charging detail
/// came with an error (text, code 100) and neither energy nor minutes, until the fourth, 7.5 min in,
/// made the one sign-in; the numbers came 10 min after the charge was seen.
///
/// Now the same reply again 30 s after the first makes that sign-in, and the numbers are read at once
/// (`EarlySignInPolicy`). Whatever stops it leaves the usual rule at its own times.
@Suite struct BrainEarlySignInTests {
    typealias S = BrainStaleChargingSessionTests
    typealias R = BrainLiveReadsTests
    typealias W = ChargeSessionWords

    static let oldSession = #"{"charging_status":{"session_id":\#(R.sessionId),"error":"x","error_code":100}}"#
    static let otherSession: Int64 = 987_655
    static func error(_ session: Int64) -> String {
        #"{"charging_status":{"session_id":\#(session),"error":"100"}}"#
    }

    /// The charging detail's answers: each of `first` once, then `rest`, or the numbers for a request on
    /// a session made after `oldLogins` sign-ins.
    final class Answers: @unchecked Sendable {
        private let lock = NSLock()
        private var queue: [StubChargePoint.Reply]
        private let rest: String
        private let oldLogins: Int?
        init(_ first: [StubChargePoint.Reply] = [], rest: String = BrainEarlySignInTests.oldSession,
             numbersAfter oldLogins: Int? = nil) {
            queue = first
            self.rest = rest
            self.oldLogins = oldLogins
        }
        func install(on stub: StubChargePoint) {
            stub.respond(.chargingDetail) { [self] request in
                lock.withLock {
                    if !queue.isEmpty { return queue.removeFirst() }
                    if let oldLogins, let cookie = request.value(forHTTPHeaderField: "Cookie"),
                       cookie.contains(StubChargePoint.coulomb(oldLogins + 1)) {
                        return .http(200, body: R.detail(kwh: 1.5))
                    }
                    return .http(200, body: rest)
                }
            }
        }
    }

    /// A phone's run in line until its ChargePoint session is `age` old, then charging.
    static func charging(age: TimeInterval = 5 * 3600, clock: ManualClock? = nil,
                         admission: any SignInAdmission = OpenAdmission(),
                         answers: (_ logins: Int) -> Answers = { _ in Answers() }) async throws
        -> (h: RuntimeHarness, times: CallTimes, logins: Int) {
        let h = try await BrainRunPushTests.phoneRun(runCadence: .production, clock: clock, admission: admission)
        await h.runFor(age)
        let logins = h.stub.count(.login)
        answers(logins).install(on: h.stub)
        let times = CallTimes(h)
        h.stub.setDefault(.userStatus, .http(200, body: R.chargingInLine))
        return (h, times, logins)
    }

    /// The detail reads, in seconds after the first.
    static func reads(_ times: CallTimes) -> [Int] {
        let all = times.times(.chargingDetail)
        return all.map { Int($0.timeIntervalSince(all[0]).rounded()) }
    }

    static func early(_ h: RuntimeHarness) async -> [JournalEntry] {
        await BrainChargeSessionTests.lines(h).filter { $0.outcome == W.earlySignIn }
    }

    // MARK: - The reply

    @Test func onlyThisErrorWithoutEnergyOrMinutesMatches() {
        let id = R.sessionId
        let yes = [Self.oldSession, Self.error(id),
                   #"{"charging_status":{"error_message":"x","error_code":"100"}}"#,
                   #"{"charging_status":{"error":{"code":100,"message":"x"},"energy_kwh":null}}"#]
        let no = ["{}", "[]", "not json", S.emptyDetail, R.detail(kwh: 1),
                  #"{"charging_status":{"error":"x","error_code":101}}"#,
                  #"{"charging_status":{"error":"x"}}"#,
                  #"{"charging_status":{"error":null,"error_code":100}}"#,
                  #"{"error":"x","error_code":100}"#,
                  #"{"charging_status":{"error":"x","error_code":100,"energy_kwh":3.2}}"#,
                  #"{"charging_status":{"error":"x","error_code":100,"session_time":60000}}"#]
        for body in yes { #expect(EarlySignInPolicy.matches(body), "\(body)") }
        for body in no { #expect(!EarlySignInPolicy.matches(body), "\(body)") }
    }

    // MARK: - It goes

    @Test func theSecondSuchReplySignsInAndTheNumbersAreReadAtOnce() async throws {
        let (h, times, logins) = try await Self.charging { Answers(numbersAfter: $0) }
        defer { h.cleanup() }
        await h.runFor(100)
        #expect(Self.reads(times) == [0, 30, 30], "\(Self.reads(times))")
        #expect(h.stub.count(.login) == logins + 1)
        #expect(try await S.lastLiveContent(h).kwh == 1.5, "the numbers reach the Live Activity")
        #expect(try await !S.unavailableShown(h))
        let told = try #require(await Self.early(h).first)
        #expect(told.note == "Error 100 seen · session 5 h old · early sign-in: yes" && told.why == W.signedInEarly)
        let numbers = try #require(await BrainChargeSessionTests.lines(h).last)
        #expect(numbers.outcome == W.numbers && numbers.why == W.newer)
        #expect(numbers.note?.contains("First charging numbers · 30 s after charging was seen") == true, "\(numbers.note ?? "")")
        await h.runFor(3600)
        #expect(h.stub.count(.login) == logins + 1)
        #expect(Self.reads(times).dropFirst(3).first == 180, "then the usual pace")
    }

    @Test func noNumbersRightAfterTheSignInMakesOneMoreQuickRead() async throws {
        let (h, times, logins) = try await Self.charging()
        defer { h.cleanup() }
        await h.runFor(430)
        #expect(Self.reads(times) == [0, 30, 30, 90, 240, 390], "\(Self.reads(times))")
        await h.runFor(11 * 3600)
        #expect(h.stub.count(.login) == logins + 1, "one in 12 h")
        #expect(try await S.unavailableShown(h))
        #expect(await Self.early(h).count == 1)
        let again = try await h.restarted()
        await again.runFor(1800)
        #expect(h.stub.count(.login) == logins + 1, "nor after a restart")
    }

    // MARK: - It does not go

    @Test func aSingleSuchReplySignsInForNothing() async throws {
        let once = StubChargePoint.Reply.http(200, body: Self.oldSession)
        let (h, times, logins) = try await Self.charging { _ in Answers([once], rest: R.detail(kwh: 0.4)) }
        defer { h.cleanup() }
        await h.runFor(1800)
        #expect(h.stub.count(.login) == logins)
        #expect(Self.reads(times).prefix(3) == [0, 30, 150], "\(Self.reads(times))")
        #expect(await Self.early(h).isEmpty)
    }

    /// A session under 4 h old, or another reply without numbers: the usual rule, read for read.
    @Test(arguments: ["young", "otherCode", "plain"]) func theUsualRuleIsUntouched(_ kind: String) async throws {
        let body = switch kind {
        case "young": Self.oldSession
        case "otherCode": Self.oldSession.replacingOccurrences(of: "100", with: "101")
        default: S.emptyDetail
        }
        let (h, times, logins) = try await Self.charging(age: kind == "young" ? 3 * 3600 : 5 * 3600) { _ in Answers(rest: body) }
        defer { h.cleanup() }
        await h.runFor(440)
        #expect(h.stub.count(.login) == logins)
        await h.runFor(60)
        #expect(Self.reads(times) == [0, 150, 300, 450], "\(Self.reads(times))")
        #expect(h.stub.count(.login) == logins + 1, "the fourth, as before")
        let told = await Self.early(h).map(\.note)
        #expect(told == (kind == "young"
            ? ["Error 100 seen · session 3 h old · early sign-in: no (the session is under 4 h old)"] : []))
    }

    @Test func anotherSecondReplyLeavesItToTheUsualRule() async throws {
        let first = [Self.oldSession, S.emptyDetail].map { StubChargePoint.Reply.http(200, body: $0) }
        let (h, times, logins) = try await Self.charging { _ in Answers(first) }
        defer { h.cleanup() }
        await h.runFor(440)
        #expect(h.stub.count(.login) == logins)
        await h.runFor(60)
        #expect(Self.reads(times) == [0, 30, 150, 300, 450], "\(Self.reads(times))")
        #expect(h.stub.count(.login) == logins + 1)
    }

    /// The brain-wide gate holds sign-ins (its cap, its DataDome hold): asked once here, then the usual rule
    /// at its own times, and no loop.
    @Test func aHoldLeavesTheUsualRuleItsTimes() async throws {
        let clock = ManualClock(t0)
        let gate = HeldFrom(clock: clock)
        let (h, times, logins) = try await Self.charging(clock: clock, admission: gate)
        defer { h.cleanup() }
        await gate.hold(from: clock.now())
        await h.runFor(1500)
        #expect(h.stub.count(.login) == logins, "held")
        #expect(try await S.unavailableShown(h))
        #expect(Self.reads(times) == [0, 30] + Array(stride(from: 150, to: 1500, by: 150)), "\(Self.reads(times))")
        #expect(await Self.early(h).map(\.why) == ["sign-ins held"], "asked and told once")
        #expect(!FileManager.default.fileExists(atPath: h.file("stale-sign-in.json").path), "nothing was spent")
        await gate.hold(from: nil)
        await h.runFor(160)
        #expect(h.stub.count(.login) == logins + 1, "free again: the usual rule's one sign-in")
    }

    /// The gate said go when only looked at, and refused when asked: nothing left, so nothing is spent.
    @Test func aRefusalWhenAskedLeavesTheSignInToTheUsualRule() async throws {
        let gate = RefuseOnce()
        let (h, times, logins) = try await Self.charging(admission: gate)
        defer { h.cleanup() }
        await gate.arm(until: h.clock.now() + 86_400)
        await h.runFor(440)
        #expect(h.stub.count(.login) == logins)
        #expect(await gate.refused == 1)
        #expect(await Self.early(h).map(\.why) == ["it was held before it left"])
        await h.runFor(60)
        #expect(Self.reads(times) == [0, 30, 150, 300, 450], "\(Self.reads(times))")
        #expect(h.stub.count(.login) == logins + 1)
    }

    /// DataDome answers the early sign-in itself: it was the one of these 12 h.
    @Test func dataDomeAtTheSignInIsNotTriedAgain() async throws {
        let (h, times, logins) = try await Self.charging()
        defer { h.cleanup() }
        h.stub.script(.login, [.http(403, body: StubBodies.dataDomeBlock)])
        await h.runFor(3 * 3600)
        #expect(h.stub.count(.login) == logins + 1)
        #expect(Self.reads(times).prefix(5) == [0, 30, 150, 300, 450], "\(Self.reads(times).prefix(8))")
        #expect(await Self.early(h).map(\.why) == ["DataDome blocked it"])
        #expect(try await S.unavailableShown(h))
        #expect(await h.runtime.session.isLive, "the old session goes on")
    }

    @Test func dataDomeAtTheExtraReadEndsIt() async throws {
        let first: [StubChargePoint.Reply] = [.http(200, body: Self.oldSession), .http(403, body: StubBodies.dataDomeBlock)]
        let (h, times, logins) = try await Self.charging { _ in Answers(first) }
        defer { h.cleanup() }
        await h.runFor(590)
        #expect(Self.reads(times) == [0, 30], "backing off")
        #expect(h.stub.count(.login) == logins)
        #expect(await Self.early(h).map(\.why) == ["DataDome"])
    }

    @Test func aSecondChargeWithin12HoursSignsInNoMore() async throws {
        let (h, _, logins) = try await Self.charging { Answers(numbersAfter: $0) }
        defer { h.cleanup() }
        await h.runFor(100)
        #expect(h.stub.count(.login) == logins + 1)
        await h.runFor(5 * 3600) // the new session is old too by now
        Answers(rest: Self.error(Self.otherSession)).install(on: h.stub)
        let times = CallTimes(h)
        h.stub.setDefault(.userStatus, .http(200, body: BrainStaleSignInLimitTests.chargingStatus(Self.otherSession)))
        await h.runFor(1200)
        #expect(h.stub.count(.login) == logins + 1)
        #expect(Self.reads(times).prefix(3) == [0, 150, 300], "no extra read either: \(Self.reads(times))")
        #expect(await Self.early(h).map(\.why) == [W.signedInEarly, EarlySignInPolicy.spent])
    }

    @Test func aChargeThatEndsWithinThe30SecondsSignsInForNothing() async throws {
        let (h, times, logins) = try await Self.charging()
        defer { h.cleanup() }
        for _ in 0..<10 where times.times(.chargingDetail).isEmpty { await h.runFor(10) }
        #expect(times.times(.chargingDetail).count == 1)
        h.stub.setDefault(.userStatus, .http(200, body: BrainRunPushTests.plugOut))
        await h.runFor(1800)
        #expect(h.stub.count(.login) == logins)
        #expect(times.times(.chargingDetail).count == 1)
        #expect(await Self.early(h).isEmpty)
    }

    /// The extra read finds nobody: it counts as nothing. The next read, at its usual time, is the
    /// second such reply.
    @Test func anUnreachableExtraReadCountsAsNothing() async throws {
        let first: [StubChargePoint.Reply] = [.http(200, body: Self.oldSession), .offline(.timedOut)]
        let (h, times, logins) = try await Self.charging { Answers(first, numbersAfter: $0) }
        defer { h.cleanup() }
        await h.runFor(140)
        #expect(h.stub.count(.login) == logins)
        await h.runFor(60)
        #expect(Self.reads(times) == [0, 30, 150, 150], "\(Self.reads(times))")
        #expect(h.stub.count(.login) == logins + 1)
        let notes = await S.watchLines(h).map { $0.note ?? "" }
        #expect(!notes.contains { $0.contains("count started again") }, "\(notes)")
    }

    /// The second such reply comes in a reading that is part of an owner's command: no sign-in from it, and
    /// nothing is given up. The loop's next read, at its usual time, makes it.
    @Test func neverInsideAnOwnersCommand() async throws {
        let (h, times, logins) = try await Self.charging { Answers(numbersAfter: $0) }
        defer { h.cleanup() }
        for _ in 0..<10 where times.times(.chargingDetail).isEmpty { await h.runFor(10) }
        #expect(times.times(.chargingDetail).count == 1)
        h.clock.advance(30)
        await GateAct.$current.withValue(GateAct(kind: .stop)) { _ = await h.runtime.tick() }
        #expect(times.times(.chargingDetail).count == 2, "the second reply was read inside the command")
        #expect(h.stub.count(.login) == logins, "no sign-in from it")
        #expect(await Self.early(h).isEmpty, "nor is it decided")
        await h.runFor(80)
        #expect(times.times(.chargingDetail).count == 2, "no read before the usual one")
        await h.runFor(60)
        let reads = Self.reads(times)
        #expect(reads.count == 4 && (150...180).contains(reads[2]) && reads[3] == reads[2], "\(reads)")
        #expect(h.stub.count(.login) == logins + 1)
        #expect(await Self.early(h).map(\.why) == [W.signedInEarly])
    }

    @Test func neverWhileAnotherAccountHasARun() async throws {
        let (h, _, logins) = try await Self.charging()
        defer { h.cleanup() }
        let other = try #require(AccountId(rawValue: "acc_TEST0002"))
        let runs = await h.runtime.context.runs
        runs.set(other, running: true)
        await h.runFor(1200)
        #expect(h.stub.count(.login) == logins)
        #expect(await Self.early(h).map(\.why) == ["another account has a run"])
    }

    @Test func theLinesHoldNoSecret() async throws {
        let body = #"{"charging_status":{"session_id":\#(R.sessionId),"error":"secret-words","error_code":100}}"#
        let (h, _, _) = try await Self.charging { _ in Answers(rest: body) }
        defer { h.cleanup() }
        await h.runFor(400)
        let notes = await BrainChargeSessionTests.lines(h).map { ($0.note ?? "") + ($0.why ?? "") }
        #expect(notes.count >= 3)
        for note in notes { #expect(!note.contains("secret") && !note.contains("\(R.sessionId)") && !note.contains("SECRET")) }
    }
}

/// Holds every sign-in, asked or only looked at, from the time it is told to until it is told otherwise.
actor HeldFrom: SignInAdmission {
    private let clock: ManualClock
    private var from: Date?
    init(clock: ManualClock) { self.clock = clock }
    func hold(from: Date?) { self.from = from }
    private var until: Date? { from.flatMap { clock.now() >= $0 ? clock.now() + 3600 : nil } }
    func admitSignIn(account: AccountId, background: Bool) -> Date? { until }
    func recordSignIn(account: AccountId, at: Date) {}
    func peekSignIn(account: AccountId, background: Bool) -> Date? { until }
}
