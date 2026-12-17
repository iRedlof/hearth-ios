import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// QA-06 (production 2026-12-16): with no run, an account-host 401 on the 30-min profile read
/// marked the account lapsed, and the sign-in waited for the next account read, 30 min later
/// (00:51:49 → 01:21:52, 04:51:48 → 05:21:50, 09:34:14 → 10:04:16). A Join tapped in that window
/// paid for the sign-in itself, or failed when the machine could not sign in then. Now the
/// loop's refused read signs in at once, through the sign-in machine (its hourly cap, DataDome's
/// 1/2/4 h hold, the damaged-file hold and the new-session back-off), never for a session that is
/// itself new, and once per session. A tap never signs in for it.
@Suite struct BrainIdleSignInTests {
    /// Signed in, not in line (no place-in-line reads), no run: the production case.
    static func idle() async throws -> RuntimeHarness {
        let h = try await RuntimeHarness.auto(run: false)
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        return h
    }

    /// Idle, the session no longer new; then the next profile read is refused.
    static func idleThenRefused() async throws -> (RuntimeHarness, logins: Int, times: CallTimes) {
        let h = try await Self.idle()
        await h.runFor(10 * 60)
        #expect(await h.runtime.runRecord == nil)
        let logins = h.stub.count(.login)
        let times = CallTimes(h)
        h.stub.script(.profile, [.http(401, body: "{}")])
        await h.runFor(ReadPolicy.accountEvery)
        return (h, logins, times)
    }

    @Test func anIdleAccountHost401SignsInAtOnce() async throws {
        let (h, logins, times) = try await Self.idleThenRefused()
        defer { h.cleanup() }
        #expect(h.stub.count(.login) == logins + 1, "one sign-in")
        let refused = try #require(times.times(.profile).first)
        let login = try #require(times.times(.login).first)
        #expect(login.timeIntervalSince(refused) < 1, "at once, not at the next account read 30 min later")
        #expect(h.logs.lines.contains { $0.contains("account host · profile: refused; signing in again now") })
        #expect(await h.runtime.snapshot().health == .signedIn)
    }

    @Test func aJoinTappedRightAfterDoesNotSignIn() async throws {
        let (h, logins, _) = try await Self.idleThenRefused()
        defer { h.cleanup() }
        await h.runFor(60)
        #expect(h.stub.count(.login) == logins + 1, "signed in again before any tap")
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        let join = try await h.command(.join)
        #expect(join.outcome == "finished", "\(join.note)")
        #expect(h.stub.count(.login) == logins + 1, "the tap signs in for nothing: it uses the loop's new session")
    }

    @Test func aDataDomeHoldIsNeverOverridden() async throws {
        let h = try await Self.idle()
        defer { h.cleanup() }
        await h.runFor(10 * 60)
        let logins = h.stub.count(.login)
        h.stub.script(.login, [.http(403, body: StubBodies.dataDomeBlock)])
        h.stub.setDefault(.profile, .http(401, body: "{}"))
        await h.runFor(ReadPolicy.accountEvery + 50 * 60)
        #expect(h.stub.count(.login) == logins + 1, "the blocked one only: the hold is never overridden")
    }

    @Test func aHostThatRefusesEverySessionGetsNoMoreSignInsThanBefore() async throws {
        let h = try await Self.idle()
        defer { h.cleanup() }
        await h.runFor(10 * 60)
        let logins = h.stub.count(.login)
        let profiles = h.stub.count(.profile)
        h.stub.setDefault(.profile, .http(401, body: "{}"))
        await h.runFor(2 * 3600)
        let refused = h.stub.count(.profile) - profiles
        let added = h.stub.count(.login) - logins
        // One sign-in per refused account read at most (before: one at each next read), never a loop.
        #expect(added >= 1 && added <= refused, "\(added) sign-ins for \(refused) refused reads")
        #expect(added <= 2 * SignInPolicy.hourlyCap)
    }

    @Test func aNewSessionRefusedStillBacksOffWithoutASignIn() async throws {
        let h = try await Self.idle()
        defer { h.cleanup() }
        // Refused within `ReadPolicy.freshSession` of the boot's sign-in: the host refuses even a
        // new session, so the account reads back off (ruling R15) and nothing signs in.
        h.stub.script(.profile, [.http(401, body: "{}")])
        let logins = h.stub.count(.login)
        await h.runtime.tick()
        await h.runFor(60)
        #expect(h.stub.count(.login) == logins)
    }

    /// The sandbox never signs in in the background with no run (`SandboxRules`), this path too.
    @Test func theSandboxNeverSignsInIdle() async throws {
        let stub = StubChargePoint()
        stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        stub.setDefault(.profile, .http(401, body: "{}"))
        let h = try await RuntimeHarness.make(stub: stub, role: .sandbox)
        defer { h.cleanup() }
        await h.runtime.tick()
        let logins = h.stub.count(.login)
        await h.runFor(2 * 3600)
        #expect(await h.runtime.runRecord == nil)
        #expect(h.stub.count(.login) == logins, "no idle sign-in in the sandbox")
    }
}
