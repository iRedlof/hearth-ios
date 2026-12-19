import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// QA-32, rulings F-83 and F-83a: one Auto actor per ChargePoint account, and the brain wins. The
/// brain publishes on `AccountStatus` whether it owns Auto now (`autoOwner`), until when that holds
/// with no further read (`autoLeaseUntil`: its next planned read + 60 s, renewed on each usable
/// read), and a pseudonym for the ChargePoint account (`cpAccountKey`).
///
/// The DANGEROUS direction is a published owner while the brain would not act: Android then
/// stands down and nobody answers the offer. Every case where Auto takes no step must publish no
/// owner (one predicate for both), and an owner is never published with a null or expired lease.
///
/// These use only `AccountStatus`'s fields, so they run (and fail) on 0.3.35's first round too.
/// Every one runs on a clock that MOVES during each ChargePoint call (+250 ms a request, N2), as
/// the real clock does: nothing may compare two clock readings for equality.
@Suite struct BrainAutoLeaseTests {
    /// SHA-256("hearth-cp-account:v1:4242"), its first 16 hex: the stub account's key.
    static let stubKey = "da29717f4a3e7152"
    static let grace: TimeInterval = 60

    static func status(_ h: RuntimeHarness) async -> AccountStatus { await h.runtime.summaryParts().status }

    /// A phone run with Auto on, in line at the saved site, watch-only off.
    static func autoRun(cadence: RunCadence = .production, status body: String = StubActionBodies.waiting,
                        admission: any SignInAdmission = OpenAdmission(), clock: ManualClock? = nil)
        async throws -> RuntimeHarness {
        let h = try await BrainRunPushTests.phoneRun(auto: true, runCadence: cadence, clock: clock, admission: admission)
        Self.ticking(h)
        h.stub.setDefault(.userStatus, .http(200, body: body))
        await h.runFor(31)
        return h
    }

    /// Each ChargePoint request moves the clock 250 ms, as a real call takes time (N2).
    static func ticking(_ h: RuntimeHarness) {
        let clock = h.clock
        h.stub.onRequest { _ in clock.advance(0.25) }
    }

    /// Owned: the published owner, and its lease set and in the future (I2).
    static func owned(_ s: AccountStatus, at now: Date) -> Bool {
        s.autoOwner && (s.autoLeaseUntil.map { $0 > now } ?? false)
    }

    /// The invariant at any instant: never an owner with a null or expired lease.
    static func consistent(_ s: AccountStatus, at now: Date) -> Bool {
        !s.autoOwner || (s.autoLeaseUntil.map { $0 > now } ?? false)
    }

    /// Whether Auto logged that it takes no step for `why` (its own skip line).
    static func autoSkipped(_ h: RuntimeHarness, _ why: String) -> Bool {
        h.logs.lines.contains { $0.contains("Auto takes no step: \(why)") }
    }

    // MARK: - The lease follows the brain's own plan (I3)

    @Test func theLeaseIsTheNextPlannedReadPlus60() async throws {
        let h = try await Self.autoRun()
        defer { h.cleanup() }
        for _ in 0..<4 {
            let before = h.stub.count(.userStatus)
            for _ in 0..<12 where h.stub.count(.userStatus) == before { await h.runFor(5) }
            let s = await Self.status(h)
            let next = try #require(await h.runtime.schedule?.nextMap)
            let lease = try #require(s.autoLeaseUntil)
            #expect(s.autoOwner)
            #expect(abs(lease.timeIntervalSince(next + Self.grace)) < 1, "next planned read + 60 s")
        }
    }

    /// No gap while the brain still acts, at a 240 s cadence (over the old fixed 180 s) and at the
    /// slowest run cadence, 300 s: sampled every 5 s for 30 min, always the owner; the lease always
    /// covers the next planned read and never runs more than one planned read + 60 s ahead. (A run
    /// whose reading shows no waitlist ends after the out-of-line confirm read, so the 300 s
    /// no-waitlist cadence never carries an owner: covered by the slowest active cadence.)
    @Test(arguments: [240, 300]) func noGapWhileTheBrainActs(_ seconds: Int) async throws {
        let h = try await Self.autoRun(cadence: RunCadence(activeSeconds: seconds))
        defer { h.cleanup() }
        let period = TimeInterval(seconds)
        await h.runFor(period) // past the first planned read
        var gaps = 0
        var overreach = 0
        var uncovered = 0
        for _ in 0..<(30 * 60 / 5) {
            await h.runFor(5)
            let now = h.clock.now()
            let s = await Self.status(h)
            if !Self.owned(s, at: now) { gaps += 1 }
            if let lease = s.autoLeaseUntil {
                if lease.timeIntervalSince(now) > period + Self.grace + 1 { overreach += 1 }
                if let next = await h.runtime.schedule?.nextMap, lease < next { uncovered += 1 }
            }
        }
        #expect(gaps == 0, "never a gap while every read succeeds (\(seconds) s)")
        #expect(overreach == 0, "never more than one planned read + 60 s ahead")
        #expect(uncovered == 0, "the lease always covers the next planned read")
    }

    /// The reads start failing: the lease is not renewed and runs out within 60 s of the first
    /// planned read that failed, even with the map read backing off.
    @Test(arguments: ["500", "backoff"]) func theLeaseLapsesWithin60sOfAMissedRead(_ failure: String) async throws {
        let h = try await Self.autoRun()
        defer { h.cleanup() }
        let planned = try #require(await h.runtime.schedule?.nextMap)
        if failure == "500" {
            h.stub.setDefault(.userStatus, .http(500, body: "{}"))
        } else {
            // The map host refuses even a new session: no second sign-in, the read backs off.
            h.stub.setDefault(.userStatus, .http(401, body: "{}"))
        }
        let lapse = planned + Self.grace
        var ownedAfter = 0
        var inconsistent = 0
        while h.clock.now() < lapse + 120 {
            await h.runFor(5)
            let now = h.clock.now()
            let s = await Self.status(h)
            if !Self.consistent(s, at: now) { inconsistent += 1 }
            if now > lapse, s.autoOwner { ownedAfter += 1 }
        }
        #expect(ownedAfter == 0, "no owner after the missed read + 60 s (\(failure))")
        #expect(inconsistent == 0, "never an owner with a null or expired lease")
    }

    // MARK: - QA-72: the lease starts at the join

    /// The joinAuto's own settling read (the join's confirm re-read) starts the lease: by the end
    /// of the joinAuto act the owner is published, not at the run's first loop read ~15 s later.
    @Test func aJoinAutoPublishesTheLeaseByTheEndOfItsAct() async throws {
        let h = try await RuntimeHarness.auto(run: false, runCadence: .production)
        defer { h.cleanup() }
        Self.ticking(h)
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.waiting))
        let reads = h.stub.count(.userStatus)
        let row = try await h.command(.joinAuto) // no tick after it
        #expect(row.outcome == "finished", "\(row.note)")
        #expect(h.stub.count(.userStatus) == reads + 2, "the preflight and the join's own re-read, nothing more")
        let s = await Self.status(h)
        let owned = Self.owned(s, at: h.clock.now())
        #expect(owned, "the owner is published at the join")
        let next = try #require(await h.runtime.schedule?.nextMap)
        let lease = try #require(s.autoLeaseUntil)
        #expect(abs(lease.timeIntervalSince(next + Self.grace)) < 1, "the next planned read + 60 s, as always")
    }

    /// A plain join (Auto off) publishes no owner; a joinAuto in watch-only publishes none either.
    @Test func aJoinWithoutAutoOrInWatchOnlyPublishesNoLease() async throws {
        let h = try await RuntimeHarness.auto(run: false, runCadence: .production)
        defer { h.cleanup() }
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.waiting))
        _ = try await h.command(.join)
        let s = await Self.status(h)
        #expect(!s.autoOwner && s.autoLeaseUntil == nil)
    }

    // MARK: - Never an owner while Auto would not act (C1, I1)

    /// In line at another site: Auto takes no step, and no owner is published.
    @Test func inLineAtAnotherSiteIsNotTheOwner() async throws {
        let elsewhere = #"{"user_status":{"waitlist":{"state":{"state":"WAITING"},"#
            + #""stations":[{"deviceId":99999001,"name":"Elsewhere P1"}]}}}"#
        let h = try await Self.autoRun(status: elsewhere)
        defer { h.cleanup() }
        await h.runFor(120)
        let s = await Self.status(h)
        #expect(Self.autoSkipped(h, "the queue is not at the saved location"), "Auto takes no step")
        #expect(!s.autoOwner, "so no owner is published")
        #expect(s.autoLeaseUntil == nil)
    }

    /// The owner moves the saved location while the run is in line: at once, not the owner.
    @Test func aLocationChangeEndsTheOwnershipAtOnce() async throws {
        let h = try await Self.autoRun()
        defer { h.cleanup() }
        let owned = Self.owned(await Self.status(h), at: h.clock.now())
        #expect(owned)
        var settings = await h.runtime.settings
        let here = try #require(settings.location)
        settings.location = CpLocation(name: "Other site", address: "", deviceIds: [99_999_001], bounds: here.bounds)
        try await h.runtime.saveSettings(settings)
        let s = await Self.status(h) // no tick
        #expect(!s.autoOwner)
        #expect(s.autoLeaseUntil == nil)
    }

    /// A DataDome hold on the brain-wide gate: not the owner, the lease cut the moment it starts.
    @Test func aGateHoldIsNotTheOwner() async throws {
        let clock = ManualClock(t0)
        let gate = GateFixture.gate(clock: clock)
        let h = try await Self.autoRun(admission: gate, clock: clock)
        defer { h.cleanup() }
        let owned = Self.owned(await Self.status(h), at: clock.now())
        #expect(owned)
        let other = GateStub()
        other.answer(.dataDome, for: GateFixture.b) // another account's 403 holds the IP
        _ = try? await gateCall(gate, other, GateFixture.b, lane: .background)
        let held = await gate.ipHold != nil
        #expect(held)
        let s = await Self.status(h) // no tick
        #expect(!s.autoOwner, "the hold: the brain would not act")
        #expect(s.autoLeaseUntil == nil, "cut at once")
    }

    /// A restored run not yet borne out by a reading takes no step, and owns nothing.
    @Test func anUnconfirmedRestoredRunIsNotTheOwner() async throws {
        let first = try await Self.autoRun()
        let owned = Self.owned(await Self.status(first), at: first.clock.now())
        #expect(owned)
        let h = try await first.restarted()
        defer { h.cleanup() }
        Self.ticking(h)
        // Booted with the run from disk, but no reading bears it out yet (the map read fails).
        h.stub.setDefault(.userStatus, .http(500, body: "{}"))
        await h.runtime.tick()
        let restored = await h.runtime.runRecord != nil
        #expect(restored, "the run came back from disk")
        let before = await Self.status(h)
        #expect(!before.autoOwner && before.autoLeaseUntil == nil, "not confirmed: not the owner")
        h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.waiting))
        // N3: the step whose reading bears the run out (Auto's step, after the read) publishes it.
        let due = try #require(await h.runtime.schedule?.nextMap)
        h.clock.set(due)
        let reads = h.stub.count(.userStatus)
        _ = await h.runtime.tick()
        #expect(h.stub.count(.userStatus) == reads + 1, "one step, one read")
        let confirmed = await h.runtime.auto.verifiedRun != nil
        #expect(confirmed, "this step bore the run out")
        let after = Self.owned(await Self.status(h), at: h.clock.now())
        #expect(after, "the owner on the same step it acts on the confirmed run")
    }

    // MARK: - Null at once on disarm, pause, sign-out, watch-only

    @Test func disarmingNullsTheLeaseAtOnce() async throws {
        let h = try await Self.autoRun()
        defer { h.cleanup() }
        #expect(try await h.phoneCommand(.autoOff).outcome == "finished")
        let s = await Self.status(h)
        #expect(!s.autoOwner && s.autoLeaseUntil == nil)
    }

    @Test func pausingNullsTheLeaseAtOnce() async throws {
        let h = try await Self.autoRun()
        defer { h.cleanup() }
        h.pause.isOn = true
        let s = await Self.status(h)
        #expect(!s.autoOwner && s.autoLeaseUntil == nil)
        #expect(s.autoOn, "Auto stays armed; the brain just cannot act while paused")
        h.pause.isOn = false
        let stale = await Self.status(h).autoLeaseUntil
        #expect(stale == nil, "a lease from before the pause never comes back")
        await h.runFor(31)
        let renewed = Self.owned(await Self.status(h), at: h.clock.now())
        #expect(renewed, "the next run read renews it")
    }

    @Test func signingOutNullsTheLeaseAtOnce() async throws {
        let h = try await Self.autoRun()
        defer { h.cleanup() }
        try await h.runtime.forgetCredentials()
        let s = await Self.status(h)
        #expect(!s.autoOwner && s.autoLeaseUntil == nil)
    }

    @Test func watchOnlyNullsTheLeaseAtOnce() async throws {
        let h = try await Self.autoRun()
        defer { h.cleanup() }
        _ = try await h.runtime.setWatchOnly(true) // as the watchOnlyOn command applies it, before its 202
        let s = await Self.status(h)
        #expect(!s.autoOwner && s.autoLeaseUntil == nil)
    }

    @Test func noRunOrAutoOffOwnsNothing() async throws {
        let h = try await RuntimeHarness.auto(run: false, runCadence: .production)
        defer { h.cleanup() }
        Self.ticking(h)
        await h.runFor(600)
        let s = await Self.status(h)
        #expect(!s.autoOwner && s.autoLeaseUntil == nil)
        let run = try await BrainRunPushTests.phoneRun(auto: false, runCadence: .production)
        defer { run.cleanup() }
        Self.ticking(run)
        await run.runFor(61)
        let manual = await Self.status(run)
        #expect(!manual.autoOwner && manual.autoLeaseUntil == nil, "a run with Auto off: not the Auto owner")
    }

    // MARK: - The account key

    @Test func theKeyIsStableForTheAccountAndNeverTheUserIdOrEmail() async throws {
        let h = try await Self.autoRun()
        defer { h.cleanup() }
        let first = await Self.status(h).cpAccountKey
        #expect(first == Self.stubKey)
        _ = await h.runtime.lapse(.map) // a new session for the same account
        await h.runFor(31)
        let again = await Self.status(h).cpAccountKey
        #expect(again == first, "stable across sessions")
        let json = String(decoding: try JSONEncoder().encode(await Self.status(h)), as: UTF8.self)
        #expect(json.contains(#""cpAccountKey":"\#(Self.stubKey)""#))
        #expect(!json.contains("4242"), "never the userId")
        #expect(!json.contains("example.invalid"), "never the email")
        #expect(!h.logs.lines.contains { $0.contains(Self.stubKey) }, "never logged")
    }

    @Test func noSessionNoKey() async throws {
        let h = try await Self.autoRun()
        defer { h.cleanup() }
        try await h.runtime.forgetCredentials()
        let key = await Self.status(h).cpAccountKey
        #expect(key == nil)
    }

    @Test func aDifferentAccountHasADifferentKey() {
        let a = AutoLeasePolicy.accountKey(userId: 4242)
        let b = AutoLeasePolicy.accountKey(userId: 4243)
        #expect(a == Self.stubKey && b != a && AutoLeasePolicy.accountKey(userId: nil) == nil)
    }

    // MARK: - The wire (M1)

    @Test func theLeaseIsUTCWithAZOnTheWire() throws {
        let lease = Date(timeIntervalSince1970: 1_796_749_380) // 2026-12-08T17:03:00Z
        let s = AccountStatus(health: .signedIn, inLine: true, charging: false, autoOn: true, watchOnly: false,
                              dormant: false, autoOwner: true, autoLeaseUntil: lease, cpAccountKey: Self.stubKey)
        let json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as? [String: Any])
        #expect(json["autoLeaseUntil"] as? String == "2026-12-08T17:03:00Z")
        let back = try JSONDecoder().decode(AccountStatus.self, from: JSONEncoder().encode(s))
        #expect(back.autoLeaseUntil == lease)
        let off = AccountStatus(health: .signedIn, inLine: false, charging: false, autoOn: false, watchOnly: false,
                                dormant: false)
        let empty = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(off)) as? [String: Any])
        #expect(empty["autoOwner"] as? Bool == false && empty["autoLeaseUntil"] is NSNull && empty["cpAccountKey"] is NSNull)
    }
}
