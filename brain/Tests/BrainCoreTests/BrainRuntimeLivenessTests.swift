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
        let h = try await RuntimeHarness.make(stub: stub)
        defer { h.cleanup() }

        await h.runFor(10 * 60)

        #expect(h.stub.requests.map(\.kind).prefix(4) == [.login, .userStatus, .inlineStatus, .profile])
        #expect(h.stub.count(.inlineStatus) == h.stub.count(.userStatus))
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

    /// The place-in-line read is an account-host call like any other: its 401 is an account
    /// lapse, and the next account call due signs in first.
    @Test func placeInLineRefusalIsAnAccountLapse() async throws {
        let stub = StubChargePoint()
        stub.setDefault(.userStatus, .http(200, body: StubBodies.acceptPending))
        stub.script(.inlineStatus, [.http(401, body: "{}")])
        let h = try await RuntimeHarness.make(stub: stub)
        defer { h.cleanup() }

        await h.runtime.tick()

        #expect(try h.count("SELECT COUNT(*) FROM events WHERE kind = 'logout' AND host = 'account'") == 1)
        #expect(h.stub.requests.map(\.kind) == [.login, .userStatus, .inlineStatus, .login, .profile])
        let profile = try #require(h.stub.requests(.profile).last)
        #expect(profile.cookie?.contains("coulomb_sess=\(StubChargePoint.coulomb(2))") == true)
    }
}
