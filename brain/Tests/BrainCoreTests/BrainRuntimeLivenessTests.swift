import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import BrainCore

/// The loop never stalls on a lost session, never burns sign-ins on a host that refuses every
/// new session, and reads the place in line only while in line (review round 1, ruling R13).
@Suite struct BrainRuntimeLivenessTests {
    static let cleared = ["Set-Cookie": "coulomb_sess=; Max-Age=0; Path=/"]

    @Test func accountRefusalThatClearsTheSessionSignsInAgain() async throws {
        let stub = StubChargePoint()
        stub.script(.profile, [.http(401, body: "{}", headers: Self.cleared)])
        let h = try await RuntimeHarness.make(stub: stub)
        defer { h.cleanup() }

        await h.runFor(3600)

        #expect(h.stub.count(.login) == 2)
        #expect(h.stub.count(.userStatus) == 12)
        #expect(await h.runtime.snapshot().health == .signedIn)
        // One event, one logout (ruling R14): the account host's, not a second map logout.
        #expect(try scalarStrings("SELECT host FROM events WHERE kind = 'logout'", path: h.dbPath) == ["account"])
    }

    @Test func mapReplyThatClearsTheSessionSignsInAgain() async throws {
        let stub = StubChargePoint()
        stub.script(.userStatus, [.http(200, body: StubBodies.idle, headers: Self.cleared)])
        let h = try await RuntimeHarness.make(stub: stub)
        defer { h.cleanup() }

        await h.runFor(3600)

        #expect(h.stub.count(.login) == 2)
        #expect(h.stub.count(.userStatus) == 12)
        let last = try #require(h.stub.requests(.userStatus).last)
        #expect(last.cookie?.contains("coulomb_sess=\(StubChargePoint.coulomb(2))") == true)
        #expect(try scalarStrings("SELECT host FROM events WHERE kind = 'logout'", path: h.dbPath) == ["map"])
    }

    /// A map host that refuses even a brand-new session: the retry's 401 is recorded but starts
    /// no second sign-in in the same step, and the next map reads back off.
    @Test func persistentMapRefusalBacksOff() async throws {
        let stub = StubChargePoint()
        stub.setDefault(.userStatus, .http(401, body: "{}"))
        let h = try await RuntimeHarness.make(stub: stub)
        defer { h.cleanup() }

        await h.runFor(15 * 60)
        // Boot, the first lapse, and one more lapse 10 min later.
        #expect(h.stub.count(.login) == 3)
        #expect(try h.events(kind: "error").contains { $0.contains("refused a new session") })

        await h.runFor(45 * 60)
        #expect(h.stub.count(.login) == 4)
    }

    @Test func inLineReadsThePlaceInLine() async throws {
        let stub = StubChargePoint()
        stub.setDefault(.userStatus, .http(200, body: StubBodies.acceptPending))
        let h = try await RuntimeHarness.make(stub: stub, runCadence: .production)
        defer { h.cleanup() }

        await h.runFor(10 * 60)

        // The offer's snoozes left are read for the phone view (ruling R22).
        #expect(h.stub.requests.map(\.kind).prefix(5) == [.login, .userStatus, .inlineStatus, .snoozeDetail, .profile])
        // 0.3.23: in line, the map every 60 s and the place with the first reading, then every 5 min.
        #expect(h.stub.count(.userStatus) == 10)
        #expect(h.stub.count(.inlineStatus) == 2)
        #expect(try h.count("SELECT COUNT(*) FROM events WHERE kind = 'call' AND host = 'account'") == 3)
        #expect(await h.runtime.snapshot().spot?.position == 3)
    }

    @Test func notInLineReadsNoPlace() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }

        await h.runFor(30 * 60)

        #expect(h.stub.count(.inlineStatus) == 0)
        #expect(await h.runtime.snapshot().spot == nil)
    }

    /// The place-in-line read is an account-host call like any other: its 401 on a session that
    /// is not new is an account lapse, and the next account call due signs in first.
    @Test func placeInLineRefusalIsAnAccountLapse() async throws {
        let stub = StubChargePoint()
        stub.script(.userStatus, [.http(200, body: StubBodies.idle)]) // the boot read: not in line yet
        stub.setDefault(.userStatus, .http(200, body: StubBodies.acceptPending))
        stub.script(.inlineStatus, [.http(401, body: "{}")])
        let h = try await RuntimeHarness.make(stub: stub, runCadence: .production)
        defer { h.cleanup() }

        await h.runFor(5 * 60 + 1) // the boot read, then +5 min in line: the session is 5 min old
        #expect(h.stub.requests.map(\.kind) == [.login, .userStatus, .profile, .userStatus, .inlineStatus,
                                                 .snoozeDetail])
        #expect(try h.count("SELECT COUNT(*) FROM events WHERE kind = 'logout' AND host = 'account'") == 1)

        await h.runFor(5 * 60)
        // The offer's snoozes left were read once, with the first reading of it (ruling R22). The
        // next place read (5 min on) signs in first.
        let kinds = h.stub.requests.map(\.kind)
        let next = try #require(kinds.indices.filter { kinds[$0] == .inlineStatus }.dropFirst().first)
        #expect(Array(kinds[(next - 2)...next]) == [.userStatus, .login, .inlineStatus])
        #expect(h.stub.count(.snoozeDetail) == 1)
        let inline = h.stub.requests(.inlineStatus)[1]
        #expect(inline.cookie?.contains("coulomb_sess=\(StubChargePoint.coulomb(2))") == true)
    }

    /// Ruling R15 for the account host (final review MINOR 4): while in line, an account host
    /// that refuses even a brand-new session makes the account reads back off (10, 20, 40, then
    /// 60 min) instead of signing in again on every map read.
    @Test func persistentAccountRefusalWhileInLineBacksOff() async throws {
        let stub = StubChargePoint()
        stub.setDefault(.userStatus, .http(200, body: StubBodies.acceptPending))
        stub.setDefault(.inlineStatus, .http(401, body: "{}"))
        stub.setDefault(.profile, .http(401, body: "{}"))
        let h = try await RuntimeHarness.make(stub: stub, runCadence: .production)
        defer { h.cleanup() }

        await h.runFor(3600)

        // Boot, then the account reads at +10 and +30 min only (the map, in line: every 60 s, 0.3.23).
        #expect(h.stub.count(.login) == 3)
        #expect(h.stub.count(.userStatus) == 60)
        let snapshot = await h.runtime.snapshot()
        #expect(snapshot.health == .signedIn, "never pushed into the hourly cap")
        #expect(try h.events(kind: "error").contains { $0.contains("account host") && $0.contains("refused a new session") })

        await h.runFor(3600)
        #expect(h.stub.count(.login) <= 5)
    }

    /// The back-off ends with the first account read that succeeds.
    @Test func accountBackoffEndsWhenAnAccountReadSucceeds() async throws {
        let stub = StubChargePoint()
        stub.setDefault(.userStatus, .http(200, body: StubBodies.acceptPending))
        stub.script(.inlineStatus, [.http(401, body: "{}"), .http(401, body: "{}")])
        let h = try await RuntimeHarness.make(stub: stub, runCadence: .production)
        defer { h.cleanup() }

        await h.runFor(3600)

        // t0 refused (back off 10 min), +10 refused on a new session (20 min), +30 succeeds;
        // from then on the place in line is read every 5 min again.
        #expect(h.stub.count(.login) == 3)
        #expect(h.stub.count(.inlineStatus) == 2 + 6)
        #expect(await h.runtime.snapshot().spot?.position == 3)
    }
}
