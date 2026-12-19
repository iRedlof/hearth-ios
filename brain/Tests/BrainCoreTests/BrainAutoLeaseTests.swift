import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// QA-32, ruling F-83: one Auto actor per ChargePoint account, and the brain wins. The brain
/// publishes on `AccountStatus` whether it owns Auto now (`autoOwner`), until when that holds
/// without another read (`autoLeaseUntil`, now + 180 s, renewed on each active-run read, null at
/// once when it stops owning), and a pseudonymous key for the ChargePoint account (`cpAccountKey`)
/// so Android can match it. The brain's Auto behaviour does not change.
@Suite struct BrainAutoLeaseTests {
    /// SHA-256("hearth-cp-account:v1:4242"), its first 16 hex: the stub account's key.
    static let stubKey = "da29717f4a3e7152"

    static func status(_ h: RuntimeHarness) async -> AccountStatus { await h.runtime.summaryParts().status }

    /// A phone run with Auto on, at production's cadence, watch-only off.
    static func autoRun() async throws -> RuntimeHarness {
        let h = try await BrainRunPushTests.phoneRun(auto: true, runCadence: .production)
        h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.waiting))
        await h.runFor(31)
        return h
    }

    // MARK: - The lease

    @Test func theLeaseRenewsOnEachRunReadAndIsNowPlus180() async throws {
        let h = try await Self.autoRun()
        defer { h.cleanup() }
        var leases: [Date] = []
        var reads: [Int] = []
        for _ in 0..<4 {
            let before = h.stub.count(.userStatus)
            for _ in 0..<12 where h.stub.count(.userStatus) == before { await h.runFor(5) }
            let status = await Self.status(h)
            let read = try #require(await h.runtime.lastMapReadAt)
            let owner = status.autoOwner
            #expect(owner, "armed, acts allowed, signed in, not paused")
            let lease = try #require(status.autoLeaseUntil)
            #expect(lease == read + AutoLeasePolicy.lease, "the read's time + 180 s")
            leases.append(lease)
            reads.append(h.stub.count(.userStatus))
        }
        let steps = zip(leases, leases.dropFirst()).map { $1.timeIntervalSince($0) }
        #expect(steps.allSatisfy { $0 > 0 && $0 <= 30 }, "renewed at the run's read cadence: \(steps)")
        #expect(AutoLeasePolicy.lease == 180)
    }

    @Test func disarmingNullsTheLeaseAtOnce() async throws {
        let h = try await Self.autoRun()
        defer { h.cleanup() }
        let armed = await Self.status(h).autoLeaseUntil != nil
        #expect(armed)
        #expect(try await h.phoneCommand(.autoOff).outcome == "finished")
        let status = await Self.status(h) // no tick in between
        #expect(!status.autoOwner)
        #expect(status.autoLeaseUntil == nil)
        #expect(status.autoOn == false)
    }

    @Test func pausingNullsTheLeaseAtOnce() async throws {
        let h = try await Self.autoRun()
        defer { h.cleanup() }
        h.pause.isOn = true
        let status = await Self.status(h)
        #expect(!status.autoOwner)
        #expect(status.autoLeaseUntil == nil)
        #expect(status.autoOn, "Auto stays armed; the brain just cannot act while paused")
        h.pause.isOn = false
        let stale = await Self.status(h).autoLeaseUntil
        #expect(stale == nil, "a lease from before the pause never comes back")
        await h.runFor(31)
        let renewed = await Self.status(h).autoLeaseUntil
        #expect(renewed != nil, "the next run read renews it")
    }

    @Test func signingOutNullsTheLeaseAtOnce() async throws {
        let h = try await Self.autoRun()
        defer { h.cleanup() }
        try await h.runtime.forgetCredentials()
        let status = await Self.status(h)
        #expect(!status.autoOwner)
        #expect(status.autoLeaseUntil == nil)
    }

    @Test func watchOnlyNullsTheLeaseAtOnce() async throws {
        let h = try await Self.autoRun()
        defer { h.cleanup() }
        _ = try await h.runtime.setWatchOnly(true) // as the watchOnlyOn command applies it, before its 202
        let status = await Self.status(h)
        #expect(!status.autoOwner)
        #expect(status.autoLeaseUntil == nil)
    }

    @Test func noRunOrAutoOffOwnsNothing() async throws {
        let h = try await RuntimeHarness.auto(run: false, runCadence: .production)
        defer { h.cleanup() }
        await h.runFor(600)
        let status = await Self.status(h)
        #expect(!status.autoOwner)
        #expect(status.autoLeaseUntil == nil)
        let run = try await BrainRunPushTests.phoneRun(auto: false, runCadence: .production)
        defer { run.cleanup() }
        await run.runFor(61)
        let manual = await Self.status(run)
        #expect(!manual.autoOwner && manual.autoLeaseUntil == nil, "a run with Auto off: not the Auto owner")
    }

    // MARK: - The account key

    @Test func theKeyIsTheFirst16HexOfTheSaltedHash() {
        #expect(AutoLeasePolicy.accountKey(userId: 4242) == Self.stubKey)
        #expect(AutoLeasePolicy.accountKey(userId: 4243) != Self.stubKey, "another account, another key")
        #expect(AutoLeasePolicy.accountKey(userId: nil) == nil)
        let key = AutoLeasePolicy.accountKey(userId: 4242) ?? ""
        #expect(key.count == 16 && key.allSatisfy { "0123456789abcdef".contains($0) })
    }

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

    // MARK: - The wire

    @Test func theStatusEncodesTheThreeFieldsExplicitly() throws {
        let off = AccountStatus(health: .signedIn, inLine: false, charging: false, autoOn: false, watchOnly: false,
                                dormant: false)
        let json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(off)) as? [String: Any])
        #expect(json["autoOwner"] as? Bool == false)
        #expect(json["autoLeaseUntil"] is NSNull)
        #expect(json["cpAccountKey"] is NSNull)
    }
}
