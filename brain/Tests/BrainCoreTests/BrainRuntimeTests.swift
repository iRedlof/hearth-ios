import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import BrainCore

/// The watch-only reader loop (Task 5): read cadence, lapses, transport errors, the owner's
/// "Sign in now", daily pruning and shutdown.
@Suite struct BrainRuntimeTests {
    @Test func idleReadsMapEvery5MinAndAccountEvery30() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }

        await h.runFor(30 * 60)

        #expect(h.stub.count(.userStatus) == 6)
        #expect(h.stub.count(.profile) == 1)
        #expect(h.stub.count(.login) == 1)
        #expect(try h.count("SELECT COUNT(*) FROM events WHERE kind = 'call' AND host = 'map'") == 6)
        #expect(try h.count("SELECT COUNT(*) FROM events WHERE kind = 'call' AND host = 'account'") == 1)
        let times = try scalarStrings(
            "SELECT CAST(at AS TEXT) FROM events WHERE kind = 'call' AND host = 'map' ORDER BY id", path: h.dbPath)
        let minutes = times.compactMap { Int64($0) }.map { ($0 - t0.unixMs) / 60_000 }
        #expect(minutes == [0, 5, 10, 15, 20, 25])
        let calls = try await h.store.callStats(day: t0)
        #expect(calls.errors == 0 && calls.refusedSignedOut == 0 && calls.blocked == 0)
    }

    @Test func mapLapseTriggersImmediateSignInAndRetry() async throws {
        let stub = StubChargePoint()
        stub.script(.userStatus, [.http(401, body: "{}")])
        let h = try await RuntimeHarness.make(stub: stub)
        defer { h.cleanup() }

        await h.runtime.tick()

        // Boot sign-in, the 401, a sign-in at once, then the read again on the new session.
        #expect(h.stub.requests.map(\.kind) == [.login, .userStatus, .login, .userStatus, .profile])
        let retried = try #require(h.stub.requests(.userStatus).last)
        #expect(retried.cookie?.contains("coulomb_sess=\(StubChargePoint.coulomb(2))") == true)
        #expect(try h.count("SELECT COUNT(*) FROM events WHERE kind = 'logout' AND host = 'map'") == 1)
        let codes = try h.events(kind: "call").filter { $0.contains(#""host":"map""#) }
        #expect(codes.count == 2)
        #expect(codes.first?.contains(#""code":401"#) == true)
        #expect(codes.last?.contains(#""code":200"#) == true)
        let snapshot = await h.runtime.snapshot()
        #expect(snapshot.health == .signedIn)
        #expect(snapshot.calls.refusedSignedOut == 1)
    }

    @Test func networkErrorIsNotALogout() async throws {
        let stub = StubChargePoint()
        stub.setDefault(.userStatus, .offline(.notConnectedToInternet))
        let h = try await RuntimeHarness.make(stub: stub)
        defer { h.cleanup() }

        await h.runtime.tick()

        // Only the boot sign-in: the unreachable map host is not a logout.
        #expect(h.stub.count(.login) == 1)
        #expect(h.stub.count(.userStatus) == 1)
        #expect(try h.count("SELECT COUNT(*) FROM events WHERE kind = 'logout'") == 0)
        #expect(try h.count("SELECT COUNT(*) FROM events WHERE kind = 'error'") == 1)
        #expect(try await h.store.callStats(day: t0).errors == 1)
        let snapshot = await h.runtime.snapshot()
        #expect(snapshot.health == .signedIn)
        #expect(snapshot.calls.errors == 1)
    }

    @Test func watchOnlyNeverCallsActions() async throws {
        let stub = StubChargePoint()
        stub.setDefault(.userStatus, .http(200, body: StubBodies.acceptPending))
        let h = try await RuntimeHarness.make(stub: stub, runCadence: .production)
        defer { h.cleanup() }

        await h.runFor(24 * 3600)

        let actions = h.stub.requests.filter { StubChargePoint.actions.contains($0.kind) }
        #expect(actions.isEmpty)
        // Reads only: the snoozes-left read is the phone view's (ruling R22).
        #expect(Set(h.stub.requests.map(\.kind)).isSubset(of: [.login, .userStatus, .inlineStatus, .profile,
                                                                .snoozeDetail]))
        // 0.3.23: in line with no run, the map every 60 s and the place every 5 min.
        #expect(h.stub.count(.userStatus) == 1440)
        #expect(h.stub.count(.inlineStatus) == 288)
        #expect(h.stub.count(.profile) == 48)
        // The offer is seen and shown, never acted on.
        let spot = try #require(await h.runtime.snapshot().spot)
        #expect(spot.state == "ACCEPT_PENDING")
        #expect(spot.owned == false)
        #expect(spot.seenSince == t0)
    }

    @Test func signInNowIsARequest() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        await h.runtime.tick()
        let id = UUID()

        await h.runtime.signInNow(requestId: id)

        let row = try #require(try await h.store.requests(filter: nil, limit: 10).first { $0.id == id })
        #expect(row.command == "signIn")
        #expect(row.source == "dashboard")
        #expect(row.outcome == "finished")
        #expect(row.steps.map(\.label) == ["Received from Dashboard", "ChargePoint call", "Finished"])
        #expect(row.steps[1].detail?.contains("sign in · 200") == true)
        #expect(row.steps[2].tone == "ok")
        #expect(h.stub.count(.login) == 2)
    }

    @Test func pruneRunsDaily() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        let old = t0 - 100 * 86_400
        try await h.store.append(.error("old note"), at: old)
        try await h.store.append(.error("older note"), at: old - 86_400)
        let oldRows = "SELECT COUNT(*) FROM events WHERE at < \(t0.unixMs - 90 * 86_400_000)"

        // t0 is 09:00 in Los Angeles: nothing is pruned before 03:00 the next day.
        await h.runFor(17 * 3600 + 59 * 60)
        #expect(try h.count(oldRows) == 2)

        await h.runFor(2 * 60)
        #expect(try h.count(oldRows) == 0)

        // Next day: rows that turned 90 days old since are pruned at the next 03:00 only.
        let turning = t0 - 89 * 86_400 - 3600
        try await h.store.append(.error("turning 90"), at: turning)
        await h.runFor(23 * 3600)
        #expect(try h.count("SELECT COUNT(*) FROM events WHERE at = \(turning.unixMs)") == 1)
        await h.runFor(2 * 3600)
        #expect(try h.count("SELECT COUNT(*) FROM events WHERE at = \(turning.unixMs)") == 0)
    }

    @Test(.timeLimit(.minutes(1))) func runStopsPromptlyOnCancel() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        let runtime = h.runtime
        let loop = Task { await runtime.run() }

        // Wait until the loop has done its first step and is asleep on the clock.
        for _ in 0..<2_000 where h.clock.sleeperCount == 0 { try await Task.sleep(nanoseconds: 5_000_000) }
        #expect(h.clock.sleeperCount == 1)
        #expect(h.stub.count(.userStatus) == 1)

        loop.cancel()
        await loop.value
        #expect(h.clock.sleeperCount == 0)
        #expect(h.logs.lines.contains { $0.contains("stopped") })
    }
}
