import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// 0.3.15 (owner's day, production 0.3.14 / TestFlight 87, 2026-12-16): how fast the brain reads
/// what the owner is waiting on during a run. The hold is read every 30 s until the car charges;
/// the first charging reading reads the session's numbers and pushes them; the numbers are read
/// again every 2.5 min; an owner's refresh pulls the run's next read forward; a 401 mid-charge is
/// signed in for at the next account read, as before; and the log says the run's final Auto.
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

    /// 0.3.14's sign-ins in that hour (SignInCountProbe on main, 2026-12-16): refused 3, timed out 5.
    static let pinnedRefusedSignIns = 3
    static let pinnedTimeoutSignIns = 5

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

    /// Production's cadence at a charger (30 s; 10 s, never faster, only in the last 2 min before
    /// the deadline, 0.3.23) over a whole 30-min hold: the plug-in is seen within one read, never at
    /// the next 5-min read. The first hold read is the run's in-line one after the join's (30 s, 0.3.25).
    @Test func aHoldIsReadEveryThirtySecondsThenTenNearItsDeadline() async throws {
        let h = try await BrainRunPushTests.phoneRun(runCadence: .production)
        defer { h.cleanup() }
        let times = CallTimes(h)
        let start = h.clock.now()
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: start, secondsLeft: 1800)))
        await h.runFor(1800)
        let reads = times.times(.userStatus).map { Int($0.timeIntervalSince(start)) }
        #expect(reads.filter { $0 < 1680 } == Array(stride(from: 30, to: 1680, by: 30)), "\(reads)")
        #expect(reads.filter { $0 >= 1680 } == Array(stride(from: 1680, to: 1800, by: 10)), "\(reads)")
        // The worst case: 55 + 12 user_status reads in a 30-min hold.
        #expect(reads.count == 67)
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

    // MARK: - (a) The owner's refresh during a run pulls the run's next read forward

    /// Refreshes are only ever the loop's own reads brought forward: after a dashboard refresh every
    /// 20 s for an hour while charging, the run's reads plus at most the refresh budget.
    static func refreshHour(_ h: RuntimeHarness) async throws -> (status: Int, details: Int) {
        await h.runFor(31)
        let s0 = h.stub.count(.userStatus), d0 = h.stub.count(.chargingDetail)
        for _ in 0..<180 {
            await h.runFor(20)
            _ = try await Self.checkPlugs(h, source: .dashboard)
        }
        return (h.stub.count(.userStatus) - s0, h.stub.count(.chargingDetail) - d0)
    }

    @Test func aRefreshPullsTheRunsNextReadForwardAtMostEveryTwentySeconds() async throws {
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
        #expect(h.stub.count(.userStatus) == reads, "the refresh itself reads nothing")
        #expect(await h.runtime.schedule?.mapDue(at: h.clock.now()) == true, "the run's next read is now")
        await h.runtime.tick()
        #expect(h.stub.count(.userStatus) == reads + 1, "the loop made it")
        #expect(await Self.liveUpdates(h).count == pushes + 1, "and pushed it")
        // A second refresh within 20 s pulls nothing.
        h.clock.advance(5)
        _ = try await Self.checkPlugs(h)
        await h.runtime.tick()
        #expect(h.stub.count(.userStatus) == reads + 1, "rate-limited")
        // The run's own next read is 30 s after the pulled one.
        let times = CallTimes(h)
        let pulledAt = h.clock.now() - 5
        await h.runFor(60)
        let next = try #require(times.times(.userStatus).first)
        #expect(next.timeIntervalSince(pulledAt) >= 29, "the refresh took the run's read slot")
    }

    @Test func aRefreshWhileChargingPullsTheNumbersForwardAtMostEveryMinute() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        let detail = RisingDetail()
        detail.install(on: h.stub)
        h.stub.setDefault(.userStatus, .http(200, body: Self.chargingInLine))
        await h.runFor(31)
        #expect(detail.count == 1)
        h.clock.advance(40)
        _ = try await Self.checkPlugs(h)
        await h.runtime.tick()
        #expect(detail.count == 1, "within a minute of the last numbers: not pulled")
        h.clock.advance(30) // past the 60-s gap; the numbers are not due for another ~80 s
        _ = try await Self.checkPlugs(h)
        await h.runtime.tick()
        #expect(detail.count == 2, "pulled forward with the status")
        #expect(try #require(await h.runtime.snapshot().phone).state.charging?.energyKwh == 2)
    }

    @Test func aRefreshWithNoRunReadsNoStatus() async throws {
        let phase = try PhoneStub.phase("not-queued")
        let stub = PhoneStub.stub(phase)
        let h = try await PhoneStub.prepare(phase, stub: stub, run: false)
        defer { h.cleanup() }
        h.clock.advance(60)
        let reads = stub.count(.userStatus)
        _ = try await Self.checkPlugs(h)
        await h.runtime.tick()
        #expect(stub.count(.userStatus) == reads, "outside a run a refresh is the plug check only")
    }

    @Test func refreshesEveryTwentySecondsForAnHourStayWithinTheirBudget() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: Self.chargingInLine))
        h.stub.setDefault(.chargingDetail, .http(200, body: Self.detail(kwh: 1)))
        let (status, details) = try await Self.refreshHour(h)
        // Without refreshes: 120 status (30 s) + 24 numbers (150 s) = 144 an hour.
        #expect(status + details <= 144 + LiveReadPolicy.refreshCallsPerHour, "status \(status) + numbers \(details)")
        #expect(details >= 24, "numbers \(details)")
        print("BUDGET hour: status=\(status) numbers=\(details) total=\(status + details)")
    }

    /// The pulled read meets a 401: the loop's own rules handle it (the map host's: a sign-in and
    /// one retry, R15), exactly as for the read it was pulled from; the refresh made no call.
    @Test func aRefreshThatMeetsA401IsHandledByTheLoop() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: Self.chargingInLine))
        h.stub.setDefault(.chargingDetail, .http(200, body: Self.detail(kwh: 1)))
        await h.runFor(10 * 60 + 5)
        let logins = h.stub.count(.login), reads = h.stub.count(.userStatus)
        h.stub.script(.userStatus, [.http(401, body: "{}")])
        h.clock.advance(21)
        _ = try await Self.checkPlugs(h, source: .dashboard)
        #expect(h.stub.count(.login) == logins && h.stub.count(.userStatus) == reads, "the refresh calls nothing")
        await h.runtime.tick()
        #expect(h.stub.count(.userStatus) == reads + 2, "the loop's read, refused, then its retry")
        #expect(h.stub.count(.login) == logins + 1, "the map host's own 401 rule")
        #expect(try #require(await h.runtime.snapshot().phone).display.stale == false)
    }

    /// A refresh and a command at once: a refresh only ever brings the next read earlier, under
    /// the same one-at-a-time gate, so what the command planned is never lost or pushed later.
    @Test func aRefreshDuringACommandKeepsTheCommandsSchedule() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: Self.chargingInLine))
        h.stub.setDefault(.chargingDetail, .http(200, body: Self.detail(kwh: 1)))
        await h.runFor(10 * 60 + 5)
        h.clock.advance(25)
        let before = try #require(await h.runtime.schedule)
        async let command = h.phoneCommand(.autoOff)
        async let refresh = Self.checkPlugs(h, source: .dashboard)
        _ = try await (command, refresh)
        let after = try #require(await h.runtime.schedule)
        let now = h.clock.now()
        #expect(after.nextMap <= now + 30, "never later than the command's plan or the refresh's pull")
        #expect(after.nextAccount == before.nextAccount, "the account read keeps its time")
        await h.runFor(60)
        #expect(h.stub.count(.userStatus) >= 2, "and the run reads on")
    }

    // MARK: - (d) A 401 mid-charge: the sign-in at the next account read, as before 0.3.15

    /// The owner's decision (#196 review): no immediate mid-charge sign-in. Every account- and
    /// driver-host call refused for an hour mid-charge, with every sign-in succeeding and with every
    /// sign-in timing out: the same sign-ins as 0.3.14 (pinned from the same probe on main).
    @Test func anHourOfRefusalsMakesNoMoreSignInsThanBefore() async throws {
        for (timeouts, pinned) in [(false, Self.pinnedRefusedSignIns), (true, Self.pinnedTimeoutSignIns)] {
            let h = try await BrainRunPushTests.phoneRun()
            defer { h.cleanup() }
            h.stub.setDefault(.userStatus, .http(200, body: Self.chargingInLine))
            h.stub.setDefault(.chargingDetail, .http(200, body: Self.detail(kwh: 1)))
            await h.runFor(10 * 60)
            let logins = h.stub.count(.login)
            h.stub.setDefault(.inlineStatus, .http(401, body: "{}"))
            h.stub.setDefault(.chargingDetail, .http(401, body: "{}"))
            h.stub.setDefault(.profile, .http(401, body: "{}"))
            if timeouts { h.stub.setDefault(.login, .offline(.timedOut)) }
            await h.runFor(60 * 60)
            #expect(h.stub.count(.login) - logins == pinned, "timeouts \(timeouts)")
        }
    }
}
