import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// 0.3.15 (owner's day, production 0.3.14 / TestFlight 87, 2026-12-16): how fast the brain reads
/// what the owner is waiting on during a run. The hold is read every 30 s until the car charges;
/// the first charging reading reads the session's numbers and pushes them; the numbers are read
/// again every 2.5 min; an owner's refresh reads the run at once; a 401 mid-charge signs in again
/// at once (never in a hold or a back-off); and the log says the Auto the run ended up with.
@Suite struct BrainLiveReadsTests {
    static let sessionId: Int64 = 987_654

    /// A live session at the saved site, its waitlist entry still CHARGING (as production showed it).
    static let chargingInLine = #"{"user_status":{"charging":{"state":"in_use","sessionId":\#(sessionId)},"#
        + #""waitlist":{"state":{"state":"CHARGING","deviceId":16235001,"portNo":1},"#
        + #""stations":\#(StubAutoBodies.stations)}}}"#

    static func detail(kwh: Double, kw: Double = 6.6) -> String {
        #"{"charging_status":{"session_id":\#(sessionId),"power_kw":\#(kw),"energy_kwh":\#(kwh),"#
            + #""session_time":600000,"stop_charge_supported":true,"device_name":"MG - 29 P3"}}"#
    }

    /// The detail answers with more energy on every read, so each read is a change the phone sees.
    final class RisingDetail: @unchecked Sendable {
        private let lock = NSLock()
        private var reads = 0
        var count: Int { lock.withLock { reads } }
        func install(on stub: StubChargePoint) {
            stub.respond(.chargingDetail) { [self] _ in
                let n = lock.withLock { reads += 1; return reads }
                return .http(200, body: BrainLiveReadsTests.detail(kwh: Double(n)))
            }
        }
    }

    static func liveUpdates(_ h: RuntimeHarness) async -> [SentPush] {
        await h.pushesSent().filter { $0.token == PushFixtures.activity && $0.event == "update" }
    }

    static func checkPlugs(_ h: RuntimeHarness, source: BrainRequestSource = .iphone) async throws -> RequestRow {
        let command = BrainCommand(requestId: UUID(), source: source, kind: .checkPlugs,
                                   deviceId: source == .iphone ? PushFixtures.deviceA : nil)
        #expect(try await h.runtime.acceptCommand(command))
        await h.runtime.runPlugCheck(command)
        return try await h.row(command.requestId)
    }

    // MARK: - (e) The run's start line says the Auto it ended up with

    @Test func joinAutoLogsTheRunStartWithAutoOn() async throws {
        let h = try await RuntimeHarness.auto(run: false)
        defer { h.cleanup() }
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        let row = try await h.command(.joinAuto)
        #expect(row.outcome == "finished", "\(row.note)")
        let starts = h.logs.lines.filter { $0.contains("Run started from") }
        #expect(starts.count == 1, "\(starts)")
        #expect(starts.first?.contains("Run started from dashboard; Auto on") == true, "\(starts)")
    }

    @Test func aPlainJoinStillLogsAutoOff() async throws {
        let h = try await RuntimeHarness.auto(auto: false)
        defer { h.cleanup() }
        let starts = h.logs.lines.filter { $0.contains("Run started from") }
        #expect(starts.count == 1 && starts[0].contains("Run started from dashboard; Auto off"), "\(starts)")
    }

    // MARK: - (b) A hold is read every 30 s until the car charges

    /// Production's cadence (30 s, 5 s from 3 min before the deadline) over a whole 30-min hold:
    /// the plug-in is seen within one read, never at the next 5-min read.
    @Test func aHoldIsReadEveryThirtySecondsThenFiveNearItsDeadline() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        let times = CallTimes(h)
        let start = h.clock.now()
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: start, secondsLeft: 1800)))
        await h.runFor(1800)
        let reads = times.times(.userStatus).map { Int($0.timeIntervalSince(start)) }
        #expect(reads.filter { $0 < 1620 } == Array(stride(from: 30, to: 1620, by: 30)), "\(reads)")
        #expect(reads.filter { $0 >= 1620 } == Array(stride(from: 1620, to: 1800, by: 5)), "\(reads)")
        // The worst case the report states: 53 + 36 user_status reads in a 30-min hold.
        #expect(reads.count == 89)
        #expect(times.times(.stations).isEmpty, "a hold reads no plug counts")
    }

    @Test func theSandboxReadsAHoldEveryMinute() {
        let cadence = SandboxRules.runCadence
        #expect(cadence.nextMapRead(after: t0, tracking: true, deadline: t0 + 1800) == t0 + 60)
        #expect(cadence.nextMapRead(after: t0, tracking: true, deadline: t0 + 120) == t0 + 10)
        #expect(ReadSchedule.boot(at: t0, days: LocalDays(timeZone: losAngeles), idleReads: false)
            .mapDue(at: t0 + 3600, running: false) == false, "no idle reads outside a run")
    }

    // MARK: - (c) Charging: the numbers at once, then every 2.5 min

    @Test func theFirstChargingReadingReadsTheNumbersAndPushesThem() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        let start = h.clock.now()
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: start, secondsLeft: 1800)))
        h.stub.setDefault(.chargingDetail, .http(200, body: Self.detail(kwh: 0.4)))
        await h.runFor(300)
        let before = await Self.liveUpdates(h).count
        // Plugged in: the next reading shows the session.
        h.stub.setDefault(.userStatus, .http(200, body: Self.chargingInLine))
        let pluggedAt = h.clock.now()
        await h.runFor(31)
        #expect(h.stub.count(.chargingDetail) == 1, "the numbers read with the first charging reading")
        let pushes = await Self.liveUpdates(h)
        let charging = try #require(pushes.dropFirst(before).last)
        #expect(try charging.contentState().phase == .charging)
        #expect(try charging.contentState().kwh == 0.4, "the Live Activity carries the numbers at once")
        let readAt = try #require(await h.runtime.snapshot().phone?.observedAt)
        #expect(readAt.timeIntervalSince(pluggedAt) <= 30, "within one read of the plug-in")
    }

    @Test func duringARunTheNumbersAreReadEveryTwoAndAHalfMinutesAndEachChangeIsPushed() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        let detail = RisingDetail()
        detail.install(on: h.stub)
        let times = CallTimes(h)
        h.stub.setDefault(.userStatus, .http(200, body: Self.chargingInLine))
        let start = h.clock.now()
        var kwhs: [Double] = []
        for _ in 0..<40 {
            await h.runFor(30)
            // Drained as it goes, as production's sender is: a queued update not yet sent is replaced.
            kwhs += try await Self.liveUpdates(h).compactMap { try $0.contentState().kwh }
        }
        let reads = times.times(.chargingDetail).map { Int($0.timeIntervalSince(start)) }
        #expect(reads.count == 8, "\(reads)") // ~every 150 s over 20 min
        for (a, b) in zip(reads, reads.dropFirst()) { #expect((150...180).contains(b - a), "\(reads)") }
        #expect(Set(kwhs).count >= 8, "every new number reaches the Live Activity: \(kwhs)")
    }

    @Test func numbersOnlyUpdatesGoAtLowPriority() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        let detail = RisingDetail()
        detail.install(on: h.stub)
        h.stub.setDefault(.userStatus, .http(200, body: Self.chargingInLine))
        await h.runFor(31)
        let first = await Self.liveUpdates(h).count
        await h.runFor(160)
        let later = await Self.liveUpdates(h).dropFirst(first)
        let update = try #require(later.first)
        #expect(try update.contentState().phase == .charging)
        #expect(update.priority == "5", "a kWh change alone can wait for the device (the budget)")
    }

    @Test func withNoRunTheNumbersKeepTheirFiveMinutePace() async throws {
        let phase = try PhoneStub.phase("charging")
        let stub = PhoneStub.stub(phase)
        let h = try await PhoneStub.prepare(phase, stub: stub, run: false)
        defer { h.cleanup() }
        let before = stub.count(.chargingDetail)
        await h.runFor(299)
        #expect(stub.count(.chargingDetail) == before, "no run: the idle 5-min pace")
    }

    // MARK: - (a) The owner's refresh during a run reads the run now

    @Test func aRefreshDuringARunReadsTheRunNowAtMostEveryTwentySeconds() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        let start = h.clock.now()
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: start, secondsLeft: 1800)))
        await h.runFor(31)
        let pushes = await Self.liveUpdates(h).count
        h.clock.advance(25)
        let reads = h.stub.count(.userStatus)
        // (The plug counts are this harness's to fail: its map has no public stations.)
        _ = try await Self.checkPlugs(h)
        #expect(h.stub.count(.userStatus) == reads + 1, "read now, not at the run's next read")
        // A second refresh within 20 s answers from that read.
        h.clock.advance(5)
        _ = try await Self.checkPlugs(h)
        #expect(h.stub.count(.userStatus) == reads + 1, "rate-limited")
        // The phone's Live Activity hears the refresh at once (the loop's next step).
        await h.runtime.tick()
        #expect(await Self.liveUpdates(h).count == pushes + 1, "the refresh is pushed")
        // The run's own next read is 30 s after the refresh, not sooner.
        let times = CallTimes(h)
        let refreshAt = h.clock.now() - 5
        await h.runFor(60)
        let next = try #require(times.times(.userStatus).first)
        #expect(next.timeIntervalSince(refreshAt) >= 29, "the refresh took the run's read slot")
    }

    @Test func aRefreshWhileChargingReadsTheNumbersToo() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        let detail = RisingDetail()
        detail.install(on: h.stub)
        h.stub.setDefault(.userStatus, .http(200, body: Self.chargingInLine))
        await h.runFor(31)
        #expect(detail.count == 1)
        h.clock.advance(70) // past the refresh's 60-s gap; the numbers are not due for another ~80 s
        _ = try await Self.checkPlugs(h)
        #expect(detail.count == 2, "a refresh reads the session's numbers with the status")
        let view = try #require(await h.runtime.snapshot().phone)
        #expect(view.state.charging?.energyKwh == 2)
    }

    @Test func aRefreshWithNoRunReadsNoStatus() async throws {
        let phase = try PhoneStub.phase("not-queued")
        let stub = PhoneStub.stub(phase)
        let h = try await PhoneStub.prepare(phase, stub: stub, run: false)
        defer { h.cleanup() }
        h.clock.advance(60)
        let reads = stub.count(.userStatus)
        _ = try await Self.checkPlugs(h)
        #expect(stub.count(.userStatus) == reads, "outside a run a refresh is the plug check only")
    }

    // MARK: - (d) A 401 mid-charge signs in again at once, then reads the numbers

    /// Production 2026-12-11, 12-14 and 12-16: the account host refused the session mid-charge, and
    /// the sign-in waited for the next account read, 5 min later. Now it is in the same read.
    @Test func anAccountHost401MidChargeSignsInAtOnce() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        let detail = RisingDetail()
        detail.install(on: h.stub)
        h.stub.setDefault(.userStatus, .http(200, body: Self.chargingInLine))
        await h.runFor(10 * 60) // the session is no longer new
        let logins = h.stub.count(.login)
        let times = CallTimes(h)
        h.stub.script(.inlineStatus, [.http(401, body: "{}")])
        await h.runFor(6 * 60) // the place in line is read every 5 min
        #expect(h.stub.count(.login) == logins + 1, "one sign-in")
        let refused = try #require(times.times(.inlineStatus).first)
        let login = try #require(times.times(.login).first)
        #expect(login.timeIntervalSince(refused) < 1, "at once, not at the next account read")
        #expect(h.logs.lines.contains { $0.contains("refused mid-charge; signing in again now") })
    }

    @Test func aDriverHost401MidChargeSignsInAtOnceThenReadsTheNumbersOnTheNewSession() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: Self.chargingInLine))
        h.stub.setDefault(.chargingDetail, .http(200, body: Self.detail(kwh: 1)))
        await h.runFor(10 * 60)
        let logins = h.stub.count(.login)
        let details = h.stub.count(.chargingDetail)
        h.stub.script(.chargingDetail, [.http(401, body: "{}"), .http(200, body: Self.detail(kwh: 2))])
        await h.runFor(160)
        #expect(h.stub.count(.login) == logins + 1, "one sign-in")
        #expect(h.stub.count(.chargingDetail) == details + 2, "the refused read, then one on the new session")
        let view = try #require(await h.runtime.snapshot().phone)
        #expect(view.state.charging?.energyKwh == 2, "the numbers are back at once")
    }

    @Test func aNewSessionRefusedMidChargeIsNotSignedInAgain() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: Self.chargingInLine))
        h.stub.setDefault(.chargingDetail, .http(200, body: Self.detail(kwh: 1)))
        await h.runFor(10 * 60)
        let logins = h.stub.count(.login)
        // The driver host refuses every session, the new one too.
        h.stub.setDefault(.chargingDetail, .http(401, body: "{}"))
        await h.runFor(30 * 60)
        #expect(h.stub.count(.login) == logins + 1, "one sign-in for the numbers, never a loop")
    }

    /// The DataDome back-off (1, 2, then 4 h) holds: the sign-in for the numbers that DataDome
    /// blocked is the only one, however often the hosts refuse the session afterwards.
    @Test func aBlockedSignInForTheNumbersHoldsEveryLaterOne() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: Self.chargingInLine))
        h.stub.setDefault(.chargingDetail, .http(200, body: Self.detail(kwh: 1)))
        await h.runFor(10 * 60)
        let logins = h.stub.count(.login)
        h.stub.script(.login, [.http(403, body: StubBodies.dataDomeBlock)])
        h.stub.setDefault(.chargingDetail, .http(401, body: "{}"))
        h.stub.setDefault(.inlineStatus, .http(401, body: "{}"))
        await h.runFor(50 * 60)
        #expect(h.stub.count(.login) == logins + 1, "the blocked one only: the hold is never overridden")
    }

    // MARK: - Review of #196: never a sign-in loop, a bounded refresh

    /// The account and driver hosts refuse every session, the new one too, for an hour: one sign-in
    /// for the numbers, and the refusal of its new session is found within that same read.
    @Test func everyAccountAndDriverCallRefusedForAnHourSignsInOnce() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: Self.chargingInLine))
        h.stub.setDefault(.chargingDetail, .http(200, body: Self.detail(kwh: 1)))
        await h.runFor(10 * 60)
        let logins = h.stub.count(.login)
        let times = CallTimes(h)
        h.stub.setDefault(.inlineStatus, .http(401, body: "{}"))
        h.stub.setDefault(.chargingDetail, .http(401, body: "{}"))
        h.stub.setDefault(.profile, .http(401, body: "{}"))
        await h.runFor(60 * 60)
        #expect(h.stub.count(.login) - logins == 1, "one sign-in in the hour, never a loop")
        let login = try #require(times.times(.login).first)
        let refused = try #require(h.logs.lines.first { $0.contains("refused a new session") })
        #expect(refused.contains("place in line") || refused.contains("charging detail"), "\(refused)")
        let retried = times.times(.inlineStatus).filter { $0 >= login }
        #expect(retried.first.map { $0.timeIntervalSince(login) < 1 } == true, "the refused read again at once, on the new session")
    }

    /// The reviewer's probe: the account host alone refuses every session.
    @Test func theAccountHostRefusingEverySessionSignsInOnceAnHour() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: Self.chargingInLine))
        h.stub.setDefault(.chargingDetail, .http(200, body: Self.detail(kwh: 1)))
        await h.runFor(10 * 60)
        let logins = h.stub.count(.login)
        h.stub.setDefault(.inlineStatus, .http(401, body: "{}"))
        await h.runFor(60 * 60)
        #expect(h.stub.count(.login) - logins <= 1)
    }

    /// The hour's one account-lapse sign-in is kept on disk: a restart never spends it again.
    @Test func theHourlyAccountLapseSignInSurvivesARestart() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        await h.runtime.noteAccountLapseSignIn(at: h.clock.now())
        let restarted = try await h.restarted()
        await restarted.runtime.tick()
        #expect(await restarted.runtime.accountLapseSignInAllowed(at: h.clock.now() + 30 * 60) == false)
        #expect(await restarted.runtime.accountLapseSignInAllowed(at: h.clock.now() + 61 * 60))
    }

    /// A refresh only uses the session the brain has: a 401 it meets starts no sign-in, and the
    /// run's own next read is where the 401 is handled.
    @Test func aRefreshIsNeverTheFirstSignInAfterA401() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: Self.chargingInLine))
        h.stub.setDefault(.chargingDetail, .http(200, body: Self.detail(kwh: 1)))
        await h.runFor(10 * 60 + 5)
        let logins = h.stub.count(.login)
        h.stub.script(.userStatus, [.http(401, body: "{}")])
        h.stub.setDefault(.chargingDetail, .http(401, body: "{}"))
        h.clock.advance(21)
        _ = try await Self.checkPlugs(h, source: .dashboard)
        #expect(h.stub.count(.login) == logins, "the refresh's 401 signs nothing in")
        // An account host already lapsed: a refresh makes no account read and no sign-in either.
        h.clock.advance(25)
        _ = try await Self.checkPlugs(h, source: .dashboard)
        #expect(h.stub.count(.login) == logins)
    }

    /// A dashboard refresh every 20 s for an hour while charging: the run's own reads plus at most
    /// `LiveReadPolicy.refreshCallsPerHour` extra calls (the numbers ahead of their pace at most
    /// once a minute).
    @Test func refreshesEveryTwentySecondsForAnHourStayWithinTheirBudget() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: Self.chargingInLine))
        h.stub.setDefault(.chargingDetail, .http(200, body: Self.detail(kwh: 1)))
        await h.runFor(31)
        let s0 = h.stub.count(.userStatus), d0 = h.stub.count(.chargingDetail)
        for _ in 0..<180 {
            await h.runFor(20)
            _ = try await Self.checkPlugs(h, source: .dashboard)
        }
        let status = h.stub.count(.userStatus) - s0, details = h.stub.count(.chargingDetail) - d0
        // Without refreshes: 120 status (30 s) + 24 numbers (150 s) = 144 an hour.
        #expect(status + details <= 144 + LiveReadPolicy.refreshCallsPerHour, "status \(status) + numbers \(details)")
        #expect(details <= 24 + 60 && details >= 24, "numbers \(details)")
        print("BUDGET hour: status=\(status) numbers=\(details) total=\(status + details)")
    }
}
