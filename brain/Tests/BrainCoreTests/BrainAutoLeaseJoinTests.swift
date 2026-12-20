import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore
import Testing
@testable import BrainCore

/// QA-72, ruling F-90: the lease at a join, and Home Assistant told of each owner change.
/// - F-83a: a lease needs the latest reading in line or charging, so a join whose re-read shows
///   NOT_QUEUED never publishes an owner, not even until the "didn't take" correction ends its run.
/// - QA-68's settles path: the joinAuto's settling read comes before its run is armed, so the lease
///   is applied again once `joinThenAuto` has armed the run, from the run's own read plan.
/// - Each change of the published owner is announced once (`AutoLeaseEvents`), set and clear.
@Suite struct BrainAutoLeaseJoinTests {
    static func status(_ h: RuntimeHarness) async -> AccountStatus { await BrainAutoLeaseTests.status(h) }

    static func owned(_ h: RuntimeHarness) async -> Bool {
        BrainAutoLeaseTests.owned(await status(h), at: h.clock.now())
    }

    /// No run yet, Auto off, production's run cadence; each call moves the clock 250 ms (N2).
    static func idle() async throws -> RuntimeHarness {
        let h = try await RuntimeHarness.auto(run: false, runCadence: .production)
        BrainAutoLeaseTests.ticking(h)
        return h
    }

    /// The sandbox, signed in, with no run: it makes no read without one, so at a joinAuto the
    /// brain has NO reading of its own (the gap the 0.3.38 live run fell into; every other harness
    /// ticks a read before the join). Watch-only off, the saved site set.
    static func idleSandbox() async throws -> RuntimeHarness {
        let h = try await RuntimeHarness.make(role: .sandbox, runCadence: .production)
        h.stub.confirmActions()
        await h.runtime.tick()
        await h.runtime.signInNow(requestId: UUID())
        try await h.runtime.setWatchOnly(false)
        var settings = await h.runtime.settings
        settings.location = BrainActionsTests.location
        try await h.runtime.saveSettings(settings)
        BrainAutoLeaseTests.ticking(h)
        return h
    }

    // MARK: - F-90b: the provisional owner is decided on the join's own preflight reading

    /// No reading of the brain's own before the join (the sandbox): the join's preflight reading
    /// decides the provisional owner, published at the row's end, before the re-read, and
    /// announced. That reading is NOT stored as the brain's latest.
    @Test func withNoReadingOfItsOwnTheJoinsPreflightDecidesTheProvisionalOwner() async throws {
        let h = try await Self.idleSandbox()
        defer { h.cleanup() }
        h.stub.setDefault(.join, .http(200, body: ""))
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.waiting))
        #expect(await h.runtime.auto.lastIdentity == nil, "the gap: no reading before the join")
        let before = h.stub.count(.userStatus)
        let rowEnd = await Self.watchRowEnd(h)
        let latestAtRowEnd = LatestReading()
        let runtime = h.runtime, clock = h.clock, stub = h.stub, events = h.leaseEvents
        await h.runtime.setAfterFinishHook { _ in
            let s = await runtime.summaryParts().status
            rowEnd.keep(s, clock.now(), stub.count(.userStatus), events.owners)
            latestAtRowEnd.keep(await runtime.auto.lastIdentity == nil)
        }
        let row = try await h.command(.joinAuto)
        #expect(row.outcome == "finished", "\(row.note)")
        let seen = try #require(rowEnd.seen)
        #expect(seen.reads == before + 1, "only the preflight: the re-read not yet made")
        #expect(BrainAutoLeaseTests.owned(seen.status, at: seen.at), "the owner at the row's end")
        let provisional = try #require(seen.status.autoLeaseUntil)
        #expect(abs(provisional.timeIntervalSince(seen.at) - AutoLeasePolicy.provisional) < 2, "provisional")
        #expect(seen.owners == [true], "announced at once")
        #expect(latestAtRowEnd.wasNil == true, "the preflight is not stored as the brain's latest reading")
        // After the act: the confirm re-read renews it.
        let next = try #require(await h.runtime.schedule?.nextMap)
        let lease = try #require(await Self.status(h).autoLeaseUntil)
        #expect(abs(lease.timeIntervalSince(next + BrainAutoLeaseTests.grace)) < 1)
        #expect(h.leaseEvents.owners == [true])
    }

    /// Production, with a reading of its own before the join: unchanged (the provisional owner at
    /// the row's end, as 0.3.38).
    @Test func withAReadingOfItsOwnTheProvisionalOwnerIsUnchanged() async throws {
        let h = try await Self.idle()
        defer { h.cleanup() }
        h.stub.setDefault(.join, .http(200, body: ""))
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.waiting))
        #expect(await h.runtime.auto.lastIdentity != nil)
        let rowEnd = await Self.watchRowEnd(h)
        _ = try await h.command(.joinAuto)
        let seen = try #require(rowEnd.seen)
        #expect(BrainAutoLeaseTests.owned(seen.status, at: seen.at))
        #expect(seen.owners == [true])
    }

    /// The preflight reading fails the rules (a DataDome hold on the gate): no provisional owner.
    /// The sandbox (no reading of its own, a sandbox gate) holds on production's relayed hold
    /// (M3, `applyRelayedHold`); production on its own hold (another account's 403).
    @Test(arguments: [BrainRole.sandbox, .production]) func aHeldJoinGetsNoProvisionalOwner(_ role: BrainRole) async throws {
        let clock = ManualClock(t0)
        let gate = GateFixture.gate(role, clock: clock)
        let h: RuntimeHarness
        if role == .sandbox {
            h = try await RuntimeHarness.make(role: .sandbox, admission: gate, clock: clock, runCadence: .production)
            h.stub.confirmActions()
            await h.runtime.tick()
            await h.runtime.signInNow(requestId: UUID())
            try await h.runtime.setWatchOnly(false)
            var settings = await h.runtime.settings
            settings.location = BrainActionsTests.location
            try await h.runtime.saveSettings(settings)
        } else {
            h = try await RuntimeHarness.auto(run: false, runCadence: .production, clock: clock, admission: gate)
        }
        defer { h.cleanup() }
        h.stub.setDefault(.join, .http(200, body: ""))
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.waiting))
        if role == .sandbox {
            await gate.applyRelayedHold(IpHold(until: clock.now() + 600, cause: IpHold.dataDome, source: .production))
        } else {
            let other = GateStub()
            other.answer(.dataDome, for: GateFixture.b) // another account's 403 holds the IP
            _ = try? await gateCall(gate, other, GateFixture.b, lane: .background)
        }
        #expect(await gate.ipHold != nil, "\(role): held")
        let rowEnd = await Self.watchRowEnd(h)
        let row = try await h.command(.joinAuto)
        #expect(row.outcome == "finished", "\(role): the join itself went through: \(row.note)")
        #expect(h.stub.count(.join) == 1, "\(role): one join")
        let seen = try #require(rowEnd.seen, "\(role): the row's end was seen")
        #expect(!seen.status.autoOwner && seen.owners.isEmpty, "\(role): no provisional owner in a hold")
        #expect(!(await Self.status(h).autoOwner))
        #expect(h.leaseEvents.owners.isEmpty, "\(role): \(h.leaseEvents.owners)")
    }

    /// No preflight reading at all: nothing provisional.
    @Test func noPreflightReadingNoProvisionalOwner() async throws {
        let h = try await BrainAutoLeaseTests.autoRun()
        defer { h.cleanup() }
        _ = try await h.command(.autoOff)
        let owners = h.leaseEvents.owners
        await h.runtime.startProvisionalAutoLease(at: h.clock.now(), preflight: nil)
        #expect(!(await Self.status(h).autoOwner))
        #expect(h.leaseEvents.owners == owners, "nothing announced")
    }

    // MARK: - F-90a: a provisional owner the moment the join is confirmed

    /// What the row's end saw (`setAfterFinishHook`: the row is done, the confirm re-read not yet
    /// made): the status, the user_status reads made and the announcements so far.
    final class AtRowEnd: @unchecked Sendable {
        private let lock = NSLock()
        private var kept: (AccountStatus, Date, Int, [Bool])?
        var seen: (status: AccountStatus, at: Date, reads: Int, owners: [Bool])? { lock.withLock { kept } }
        func keep(_ s: AccountStatus, _ at: Date, _ reads: Int, _ owners: [Bool]) { lock.withLock { kept = (s, at, reads, owners) } }
    }

    static func watchRowEnd(_ h: RuntimeHarness) async -> AtRowEnd {
        let seen = AtRowEnd()
        let runtime = h.runtime, clock = h.clock, stub = h.stub, events = h.leaseEvents
        await h.runtime.setAfterFinishHook { _ in
            seen.keep(await runtime.summaryParts().status, clock.now(), stub.count(.userStatus), events.owners)
        }
        return seen
    }

    /// A joinAuto whose join is confirmed (an empty 200, as ChargePoint answers) publishes the owner
    /// at once, with a provisional lease of 30 s, and announces it, before the act's first re-read.
    /// The confirm re-read in line then renews it normally (the next planned read + 60 s).
    @Test func aConfirmedJoinAutoPublishesAProvisionalOwnerBeforeItsReRead() async throws {
        let h = try await Self.idle()
        defer { h.cleanup() }
        h.stub.setDefault(.join, .http(200, body: ""))
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.waiting))
        let before = h.stub.count(.userStatus)
        let rowEnd = await Self.watchRowEnd(h)
        let row = try await h.command(.joinAuto)
        #expect(row.outcome == "finished", "\(row.note)")
        let seen = try #require(rowEnd.seen)
        #expect(seen.reads == before + 1, "only the preflight read: the re-read has not been made")
        #expect(BrainAutoLeaseTests.owned(seen.status, at: seen.at), "the owner, before the re-read")
        let provisional = try #require(seen.status.autoLeaseUntil)
        #expect(abs(provisional.timeIntervalSince(seen.at) - AutoLeasePolicy.provisional) < 2,
                "a provisional lease of 30 s: \(provisional.timeIntervalSince(seen.at))")
        #expect(seen.owners == [true], "and announced at once")
        // After the act: renewed from the re-read, as always.
        let next = try #require(await h.runtime.schedule?.nextMap)
        let lease = try #require(await Self.status(h).autoLeaseUntil)
        #expect(abs(lease.timeIntervalSince(next + BrainAutoLeaseTests.grace)) < 1, "the next planned read + 60 s")
        #expect(h.leaseEvents.owners == [true], "a renewal is no change")
    }

    /// The confirm re-read shows NOT_QUEUED: the provisional owner is cleared within the same act,
    /// and the clear announced; no lease stands.
    @Test func aNotQueuedReReadClearsTheProvisionalOwnerWithinTheAct() async throws {
        let h = try await Self.idle()
        defer { h.cleanup() }
        h.stub.setDefault(.join, .http(200, body: ""))
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        let rowEnd = await Self.watchRowEnd(h)
        _ = try await h.command(.joinAuto)
        let seen = try #require(rowEnd.seen)
        #expect(BrainAutoLeaseTests.owned(seen.status, at: seen.at), "provisional at the row's end")
        let s = await Self.status(h)
        #expect(!s.autoOwner && s.autoLeaseUntil == nil, "cleared by the act's end")
        #expect(await h.runtime.autoLeaseUntil == nil)
        #expect(h.leaseEvents.owners == [true, false], "set, then the clear, both in the act: \(h.leaseEvents.owners)")
        #expect(await h.runtime.runRecord == nil, "the join didn't take: no run")
    }

    /// The confirm re-read ends without a reading: a map 401 (a lapse), no live session, or the
    /// task cancelled. Every way out of the re-read ends the provisional lease: cleared and
    /// announced within the act, never left standing 30 s with no reading.
    @Test(arguments: ["401", "noSession", "cancelled"])
    func aReReadWithNoReadingEndsTheProvisionalOwnerWithinTheAct(_ way: String) async throws {
        let h = try await Self.idle()
        defer { h.cleanup() }
        h.stub.setDefault(.join, .http(200, body: ""))
        if way == "401" {
            h.stub.script(.userStatus, [.http(200, body: StubBodies.idle), .http(401, body: "")])
        } else {
            h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        }
        h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.waiting))
        let seen = AtRowEnd()
        let runtime = h.runtime, clock = h.clock, stub = h.stub, events = h.leaseEvents
        await h.runtime.setAfterFinishHook { _ in
            seen.keep(await runtime.summaryParts().status, clock.now(), stub.count(.userStatus), events.owners)
            if way == "noSession" { // the session lapses, and signing in again fails: no session
                stub.setDefault(.login, .http(401, body: ""))
                _ = await runtime.lapse(.map)
            }
            if way == "cancelled" { withUnsafeCurrentTask { $0?.cancel() } }
        }
        let command = BrainCommand(requestId: UUID(), source: .dashboard, kind: .joinAuto)
        #expect(try await h.runtime.acceptCommand(command))
        await Task { await runtime.runCommand(command) }.value
        let atRowEnd = try #require(seen.seen)
        #expect(atRowEnd.owners == [true], "provisional at the row's end")
        let s = await Self.status(h)
        #expect(!s.autoOwner && s.autoLeaseUntil == nil, "\(way): cleared by the act's end")
        #expect(await h.runtime.autoLeaseProvisional == false)
        #expect(h.leaseEvents.owners == [true, false], "\(way): the clear announced: \(h.leaseEvents.owners)")
    }

    /// A provisional lease that simply runs out (here: 31 s pass before its re-read) is announced
    /// cleared when it expires, not left to HA's poll.
    @Test func anExpiredProvisionalOwnerIsAnnouncedCleared() async throws {
        let h = try await Self.idle()
        defer { h.cleanup() }
        h.stub.setDefault(.join, .http(200, body: ""))
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        let expired = AtRowEnd()
        let runtime = h.runtime, clock = h.clock, stub = h.stub, events = h.leaseEvents
        await h.runtime.setAfterFinishHook { _ in
            #expect(events.owners == [true])
            clock.advance(AutoLeasePolicy.provisional + 1)
            _ = await eventually { events.owners == [true, false] }
            expired.keep(await runtime.summaryParts().status, clock.now(), stub.count(.userStatus), events.owners)
        }
        _ = try await h.command(.joinAuto)
        let seen = try #require(expired.seen)
        #expect(seen.owners == [true, false], "announced at the expiry, before any re-read: \(seen.owners)")
        #expect(!seen.status.autoOwner)
        #expect(h.leaseEvents.owners == [true, false], "and once")
    }

    /// A delivery-unknown join (QA-68: `success:false`, an error, HTML, a challenge body on a 2xx)
    /// is not confirmed: no provisional owner. Settled NOT_QUEUED, nothing is ever published.
    @Test(arguments: [#"{"success":false}"#, StubBodies.dataDomeBlock])
    func aDeliveryUnknownJoinPublishesNoProvisionalOwner(_ body: String) async throws {
        let h = try await Self.idle()
        defer { h.cleanup() }
        h.stub.setDefault(.join, .http(200, body: body))
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        let rowEnd = await Self.watchRowEnd(h)
        let row = try await h.command(.joinAuto)
        #expect(row.outcome == "failed", "\(row.note)")
        let seen = try #require(rowEnd.seen)
        #expect(!seen.status.autoOwner && seen.status.autoLeaseUntil == nil)
        #expect(!(await Self.owned(h)))
        #expect(h.leaseEvents.owners.isEmpty, "\(h.leaseEvents.owners)")
    }

    /// Settled in line, a delivery-unknown join gets the lease from its settling read (the run's
    /// plan + 60 s), never the provisional 30 s.
    @Test func aSettledJoinsLeaseIsTheReadsNotTheProvisionalOne() async throws {
        let h = try await Self.idle()
        defer { h.cleanup() }
        h.stub.setDefault(.join, .http(200, body: #"{"success":false}"#))
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.waiting))
        let rowEnd = await Self.watchRowEnd(h)
        _ = try await h.command(.joinAuto)
        let seen = try #require(rowEnd.seen)
        let lease = try #require(seen.status.autoLeaseUntil)
        let next = try #require(await h.runtime.schedule?.nextMap)
        #expect(abs(lease.timeIntervalSince(next + BrainAutoLeaseTests.grace)) < 1, "the read's lease")
    }

    // MARK: - F-90a: the clear leads at the run's end

    /// A Leave: the owner is cleared, and announced, the moment the run ends (at the row), before
    /// the leave's re-read.
    @Test func aLeaveAnnouncesTheClearAtTheRunsEndBeforeItsReRead() async throws {
        let h = try await BrainAutoLeaseTests.autoRun()
        defer { h.cleanup() }
        #expect(h.leaseEvents.owners == [true])
        // The leave's preflight sees the place; its re-read, and every read after, none.
        h.stub.script(.userStatus, [.http(200, body: StubActionBodies.waiting)])
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        let before = h.stub.count(.userStatus)
        let rowEnd = await Self.watchRowEnd(h)
        let row = try await h.command(.leave)
        #expect(row.outcome == "finished", "\(row.note)")
        let seen = try #require(rowEnd.seen)
        #expect(seen.reads == before + 1, "only the preflight: the leave's re-read not yet made")
        #expect(!seen.status.autoOwner)
        #expect(seen.owners == [true, false], "the clear announced at the run's end: \(seen.owners)")
        #expect(h.leaseEvents.owners == [true, false], "and only once")
    }

    /// A join ChargePoint refused: no run, no owner, nothing announced.
    @Test func aFailedJoinPublishesNoOwner() async throws {
        let h = try await Self.idle()
        defer { h.cleanup() }
        h.stub.setDefault(.join, .http(400, body: #"{"error":"bad request"}"#))
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        let row = try await h.command(.joinAuto)
        #expect(row.outcome == "failed", "\(row.note)")
        #expect(!(await Self.owned(h)))
        #expect(h.leaseEvents.owners.isEmpty)
        #expect(await h.runtime.joinConfirmed == false, "a refusal is never a confirmed join")
    }

    // MARK: - QA-68: the settles path

    /// A join's `success:false` 2xx is settled by its re-read, read BEFORE `joinThenAuto` arms the
    /// run. The lease is applied after the run is armed, from the run's cadence (in line: at most
    /// `RunCadence.inLineFloor`), not the idle 5 min plan.
    @Test func aSettledJoinAutoPublishesTheLeaseOnTheRunsCadence() async throws {
        let h = try await Self.idle()
        defer { h.cleanup() }
        h.stub.setDefault(.join, .http(200, body: #"{"success":false}"#))
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.waiting))
        let reads = h.stub.count(.userStatus)
        let row = try await h.command(.joinAuto)
        #expect(row.outcome == "finished", "\(row.note)")
        #expect(h.logs.lines.contains { $0.contains("join: settled by the re-read") })
        #expect(h.stub.count(.userStatus) == reads + 2, "the preflight and the settling read, nothing more")
        #expect(await Self.owned(h), "the owner is published by the end of the act")
        let now = h.clock.now()
        let next = try #require(await h.runtime.schedule?.nextMap)
        #expect(next.timeIntervalSince(now) <= RunCadence.inLineFloor + 1, "the run's plan, not the idle one")
        let lease = try #require(await Self.status(h).autoLeaseUntil)
        #expect(abs(lease.timeIntervalSince(next + BrainAutoLeaseTests.grace)) < 1, "the next planned read + 60 s")
        #expect(h.leaseEvents.owners == [true], "announced once")
    }

    /// The same settled join in a DataDome hold (a REAL gate: the join's challenge holds it): the
    /// join lands and the run is armed, but no owner is published, and none announced.
    @Test func aJoinAutoInADataDomeHoldPublishesNoOwner() async throws {
        let (h, gate, driver, _) = try await BrainJoinLeaveReplyTests.gated(settle: .http(200, body: StubActionBodies.waiting))
        defer { driver.cancel(); h.cleanup() }
        let row = try await h.command(.joinAuto)
        #expect(row.outcome == "finished", "\(row.note)")
        #expect(await h.runtime.runRecord?.run.armed == true, "Auto is on for the run")
        #expect(await gate.ipHold != nil, "the challenge holds the gate")
        let s = await Self.status(h)
        #expect(!s.autoOwner && s.autoLeaseUntil == nil, "the hold: no owner")
        #expect(h.leaseEvents.owners.isEmpty)
    }

    // MARK: - F-90: each owner change announced

    /// Set once when the owner is published, cleared once when Auto goes off; renewals are not
    /// changes. Each names the account.
    @Test func eachOwnerChangeIsAnnouncedOnce() async throws {
        let h = try await BrainAutoLeaseTests.autoRun()
        defer { h.cleanup() }
        #expect(await Self.owned(h))
        await h.runFor(300) // several renewals
        #expect(h.leaseEvents.owners == [true], "renewals announce nothing: \(h.leaseEvents.owners)")
        _ = try await h.command(.autoOff)
        #expect(h.leaseEvents.owners == [true, false], "\(h.leaseEvents.owners)")
        #expect(h.leaseEvents.accounts == [harnessAccount, harnessAccount])
    }

    /// The brain restarted with the run: its new process announces the owner again once a reading
    /// bears the run out (HA may have seen the old process's lease run out meanwhile).
    @Test func aRestartedBrainAnnouncesTheOwnerAgain() async throws {
        let first = try await BrainAutoLeaseTests.autoRun()
        defer { first.cleanup() }
        #expect(first.leaseEvents.owners == [true])
        let second = try await first.restarted()
        BrainAutoLeaseTests.ticking(second)
        #expect(second.leaseEvents.owners.isEmpty, "not before a reading")
        await second.runFor(120)
        #expect(await Self.owned(second))
        #expect(second.leaseEvents.owners == [true], "\(second.leaseEvents.owners)")
    }

    /// An announcement that never returns holds nothing up: the act and the loop go on.
    @Test func aHangingAnnouncementNeverBlocksTheAct() async throws {
        let logs = LogCapture()
        let hang = HangingTransport()
        let events = SupervisorLeaseEvents(endpoint: URL(string: "http://127.0.0.1:9/x")!, token: "t", instance: .sandbox,
                                           log: BrainLog(secrets: SecretRegistry(), clock: WallClock(), sink: logs.sink),
                                           transport: hang.transport)
        events.leaseChanged(account: harnessAccount, owner: true) // returns at once...
        // ...while its send is still in flight: the caller (the act) went on without it.
        #expect(await eventually { hang.waiting > 0 }, "the send started")
        #expect(logs.lines.isEmpty, "and has not ended")
        hang.release()
        #expect(await eventually { logs.lines.count == 1 }, "its failure is logged once it ends")
        #expect(logs.lines.first?.contains("did not reach Home Assistant") == true, "\(logs.lines)")
    }
}

/// Whether the brain's latest reading was still none when sampled.
final class LatestReading: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: Bool?
    var wasNil: Bool? { lock.withLock { kept } }
    func keep(_ isNil: Bool) { lock.withLock { kept = isNil } }
}

/// A transport that does not answer until released.
final class HangingTransport: @unchecked Sendable {
    private let lock = NSLock()
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var released = false
    var waiting: Int { lock.withLock { waiters.count } }

    var transport: SupervisorLeaseEvents.Transport {
        { [self] request in
            await withCheckedContinuation { continuation in
                let now = lock.withLock { () -> Bool in
                    if released { return true }
                    waiters.append(continuation)
                    return false
                }
                if now { continuation.resume() }
            }
            throw URLError(.timedOut)
        }
    }

    func release() {
        let all = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            released = true
            defer { waiters = [] }
            return waiters
        }
        all.forEach { $0.resume() }
    }
}

/// The Supervisor event itself, over a real socket.
@Suite struct SupervisorLeaseEventsTests {
    private static let token = "fake-supervisor-token-7d10"

    private func events(port: UInt16, logs: LogCapture, http: CpHTTPClient, instance: BrainRole = .sandbox)
        async -> SupervisorLeaseEvents {
        let secrets = SecretRegistry()
        await secrets.add(credentials: [Self.token])
        return SupervisorLeaseEvents(endpoint: URL(string: "http://127.0.0.1:\(port)/core/api/events/hearth_brain_lease_changed")!,
                                     token: Self.token, instance: instance,
                                     log: BrainLog(secrets: secrets, clock: WallClock(), sink: logs.sink),
                                     transport: brainHTTPTransport(http, deadline: 5))
    }

    /// POST with the Supervisor token, and only the instance and the account in the body.
    @Test(arguments: [BrainRole.production, .sandbox]) func firesTheEventWithOnlyTheInstanceAndAccount(_ role: BrainRole)
        async throws {
        let server = try LoopbackHTTPServer { _, _ in .init(status: 200, body: #"{"message":"Event hearth_brain_lease_changed fired."}"#) }
        defer { server.stop() }
        let logs = LogCapture()
        let sent = try await withCpHTTP { http in
            await events(port: server.port, logs: logs, http: http, instance: role).send(account: harnessAccount)
        }
        #expect(sent)
        #expect(server.paths == ["/core/api/events/hearth_brain_lease_changed"])
        let head = try #require(server.heads.first)
        #expect(head.hasPrefix("POST /core/api/events/hearth_brain_lease_changed HTTP/1.1"))
        #expect(head.lowercased().contains("authorization: bearer \(Self.token)"))
        #expect(head.lowercased().contains("content-type: application/json"))
        let body = try #require(server.bodies.first)
        let json = try #require(try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any])
        #expect(Set(json.keys) == ["instance", "account_id"], "no key, no lease time, no owner: \(json)")
        #expect(json["instance"] as? String == role.rawValue)
        #expect(json["account_id"] as? String == harnessAccount.rawValue)
        #expect(logs.lines.isEmpty)
    }

    /// A refusal (no `homeassistant_api`, say) or no answer: one warning, never the token.
    @Test func aFailedEventIsLoggedNeverThrown() async throws {
        let server = try LoopbackHTTPServer { _, _ in .init(status: 401, body: "401: Unauthorized") }
        defer { server.stop() }
        let logs = LogCapture()
        let sent = try await withCpHTTP { http in
            await events(port: server.port, logs: logs, http: http).send(account: harnessAccount)
        }
        #expect(!sent)
        #expect(logs.lines.count == 1 && logs.lines[0].contains("HTTP 401"), "\(logs.lines)")
        let closed = try await withCpHTTP { http in
            await events(port: 9, logs: logs, http: http).send(account: harnessAccount) // nothing listens
        }
        #expect(!closed)
        #expect(logs.lines.count == 2 && logs.lines[1].contains("did not reach Home Assistant"), "\(logs.lines)")
        #expect(!logs.lines.joined().contains(Self.token))
    }

    @Test func noSupervisorTokenNoEvents() async throws {
        try await withCpHTTP { http in
            let log = BrainLog(secrets: SecretRegistry(), clock: WallClock(), sink: LogCapture().sink)
            #expect(SupervisorLeaseEvents.fromEnvironment([:], instance: .production, http: http, log: log) == nil)
            #expect(SupervisorLeaseEvents.fromEnvironment(["SUPERVISOR_TOKEN": ""], instance: .production, http: http,
                                                          log: log) == nil)
            #expect(SupervisorLeaseEvents.fromEnvironment(["SUPERVISOR_TOKEN": "x"], instance: .production, http: http,
                                                          log: log)?.instance == .production)
        }
    }
}
