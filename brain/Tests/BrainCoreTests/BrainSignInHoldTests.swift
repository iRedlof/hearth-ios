import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import BrainCore

/// The runtime side of the DataDome hold and the sign-in notes (incident 2026-12-10, brain
/// 0.2.13): a block holds password sign-ins for hours, across restarts, and every note says
/// when in local short time ("10:00 AM"), never ISO.
@Suite struct BrainSignInHoldTests {
    private static let blocked = StubChargePoint.Reply.http(403, body: StubBodies.dataDomeBlock)

    @Test func aDataDomeBlockHoldsSignInsAndTheSnapshotShowsIt() async throws {
        let stub = StubChargePoint()
        stub.setDefault(.login, Self.blocked)
        let h = try await RuntimeHarness.make(stub: stub)
        defer { h.cleanup() }

        await h.runFor(59 * 60)

        #expect(h.stub.count(.login) == 1, "no ladder retry at +20 s, +90 s or +10 min")
        let snapshot = await h.runtime.snapshot()
        #expect(snapshot.health == .blocked)
        #expect(snapshot.signInHeldUntil == t0 + 3600)
        #expect(try h.events(kind: "error").contains { $0.contains("Sign-in held for 1 h") })

        // The hour is over: one sign-in, blocked again, and the hold doubles.
        await h.runFor(2 * 60)
        #expect(h.stub.count(.login) == 2)
        #expect(await h.runtime.snapshot().signInHeldUntil == t0 + 3600 + 7200)
    }

    @Test func theHoldSurvivesARestart() async throws {
        let stub = StubChargePoint()
        stub.setDefault(.login, Self.blocked)
        let h = try await RuntimeHarness.make(stub: stub)
        defer { h.cleanup() }
        await h.runtime.tick()

        h.clock.advance(600)
        let after = try await h.restarted()
        await after.runFor(40 * 60)

        #expect(h.stub.count(.login) == 1)
        let snapshot = await after.runtime.snapshot()
        #expect(snapshot.health == .blocked)
        #expect(snapshot.signInHeldUntil == t0 + 3600)
    }

    @Test func signInNowAnswersWithTheTimeUntilTheHoldIsHalfOver() async throws {
        let stub = StubChargePoint()
        stub.setDefault(.login, Self.blocked)
        let h = try await RuntimeHarness.make(stub: stub)
        defer { h.cleanup() }
        await h.runtime.tick()
        h.clock.advance(600)

        let row = try await signInNow(h)

        #expect(row.outcome == "failed")
        #expect(row.note == "Sign-in held after a DataDome block; next try at 10:00 AM. Sign in now works from 9:30 AM")
        #expect(h.stub.count(.login) == 1)
    }

    @Test func signInNowOverridesOneAttemptOnceTheHoldIsHalfOver() async throws {
        let stub = StubChargePoint()
        stub.setDefault(.login, Self.blocked)
        let h = try await RuntimeHarness.make(stub: stub)
        defer { h.cleanup() }
        await h.runtime.tick()
        h.clock.advance(1800)
        stub.setDefault(.login, .offline(.timedOut))

        let first = try await signInNow(h)
        #expect(first.outcome == "failed")
        #expect(h.stub.count(.login) == 2)

        // One attempt only: the next press answers with the time.
        let second = try await signInNow(h)
        #expect(second.note == "Sign-in held after a DataDome block; next try at 10:00 AM")
        #expect(h.stub.count(.login) == 2)
    }

    @Test func aSuccessfulOverrideEndsTheHold() async throws {
        let stub = StubChargePoint()
        stub.script(.login, [Self.blocked])
        let h = try await RuntimeHarness.make(stub: stub)
        defer { h.cleanup() }
        await h.runtime.tick()
        h.clock.advance(1800)

        let row = try await signInNow(h)

        #expect(row.note == "Signed in")
        let snapshot = await h.runtime.snapshot()
        #expect(snapshot.health == .signedIn)
        #expect(snapshot.signInHeldUntil == nil)
    }

    @Test func theCappedNoteSaysTheLocalTime() async throws {
        let stub = StubChargePoint()
        stub.setDefault(.login, .offline(.timedOut))
        let h = try await RuntimeHarness.make(stub: stub)
        defer { h.cleanup() }
        // Sign-ins at t0, +20 s, +110 s, +710 s and +1310 s: the hourly cap is reached.
        await h.runFor(1320)
        #expect(h.stub.count(.login) == 5)

        let row = try await signInNow(h)

        #expect(row.note == "Sign-in paused — 5 sign-ins in the last hour; next try at 10:00 AM")
    }

    @Test func clockTimeIsShortLocalTime() {
        let zone = losAngeles
        #expect(ActionAlerts.clockTime(t0, in: zone) == "9:00 AM")
        #expect(ActionAlerts.clockTime(t0 + 16 * 3600 + 2 * 60 + 14, in: zone) == "1:02 AM")
        #expect(ActionAlerts.clockTime(t0 + 3 * 3600 + 5 * 60, in: zone) == "12:05 PM")
    }

    private func signInNow(_ h: RuntimeHarness, sourceLocation: SourceLocation = #_sourceLocation) async throws -> RequestRow {
        let id = UUID()
        await h.runtime.signInNow(requestId: id)
        let rows = try await h.store.requests(filter: "all", limit: 50)
        return try #require(rows.first { $0.id == id }, sourceLocation: sourceLocation)
    }
}
