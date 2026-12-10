import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import BrainCore

/// How the runtime drives `SignInMachine` (carry-forward items 4–9 and 11).
@Suite struct BrainRuntimeSignInTests {
    @Test func noCallBeforeClockSync() async throws {
        let h = try await RuntimeHarness.make(synced: false)
        defer { h.cleanup() }

        await h.runFor(2 * 3600 + 60)
        #expect(h.stub.requests.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: h.file("signin.json").path))
        let waiting = await h.runtime.snapshot()
        #expect(waiting.clockSynced == false)
        #expect(waiting.health == nil)
        // The waiting warning repeats hourly: t0, +1 h, +2 h.
        #expect(h.logs.lines.filter { $0.contains("Waiting for the system clock") }.count == 3)

        h.sync.isSynced = true
        await h.runFor(60)
        #expect(h.stub.requests.map(\.kind).prefix(2) == [.login, .userStatus])
        #expect(await h.runtime.snapshot().clockSynced == true)
        #expect(h.logs.lines.contains { $0.contains("Clock synchronized") && $0.contains(ClockSyncRule.kernel.rawValue) })
    }

    /// A /data filesystem without directory fsync: the runtime keeps working and says so once.
    @Test func directorySyncRefusalIsLoggedOnce() async throws {
        let h = try await RuntimeHarness.make(directorySync: { _ in EINVAL })
        defer { h.cleanup() }

        await h.runFor(30 * 60)

        #expect(h.stub.count(.login) == 1)
        #expect(try permissions(of: h.file("signin.json").path) == 0o600)
        #expect(h.logs.lines.filter { $0.contains("directory fsync") }.count == 1)
    }

    @Test func signInNowSaysWhyItDidNotStart() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        await h.runtime.tick()
        try await h.runtime.forgetCredentials()
        let id = UUID()

        await h.runtime.signInNow(requestId: id)

        let row = try #require(try await h.store.requests(filter: "failed", limit: 5).first { $0.id == id })
        #expect(row.note == "No ChargePoint password is saved")
        #expect(h.stub.count(.login) == 1)
    }

    /// While the login call is in flight, signin.json already counts it: a brain that crashed
    /// right then would resume with this sign-in counted as interrupted (and toward the cap).
    @Test func machineIsSavedBeforeTheSignInStarts() async throws {
        let stub = StubChargePoint()
        let h = try await RuntimeHarness.make(stub: stub)
        defer { h.cleanup() }
        let counted = Box<[Bool]>([])
        let path = h.file("signin.json")
        stub.onRequest { kind in
            guard kind == .login else { return }
            let data = FileManager.default.contents(atPath: path.path) ?? Data()
            guard let state = try? JSONDecoder().decode(SignInState.self, from: data) else {
                counted.value.append(false)
                return
            }
            var crashed = state.machine
            _ = crashed.resume(at: t0)
            counted.value.append(crashed.pending.contains(.login(ok: false, reason: SignInPolicy.interruptedReason)))
        }

        await h.runtime.tick()
        await h.runtime.signInNow(requestId: UUID())

        #expect(counted.value == [true, true])
        #expect(try permissions(of: path.path) == 0o600)
    }

    @Test func restartKeepsTheSessionAndDoesNotSignInAgain() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        await h.runtime.tick()

        let after = try await h.restarted()
        h.clock.advance(300)
        await after.runtime.tick()

        #expect(h.stub.count(.login) == 1)
        let read = try #require(h.stub.requests(.userStatus).last)
        #expect(read.cookie == "coulomb_sess=\(StubChargePoint.coulomb(1)); auth-session=\(StubChargePoint.authSession); "
            + "datadome=\(StubChargePoint.dataDome)")
        #expect(read.request.value(forHTTPHeaderField: "cp-session-token") == StubChargePoint.coulomb(1))
        #expect(await after.runtime.snapshot().health == .signedIn)
    }

    @Test func credentialsChangedOnlyWhenTheyDiffer() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        await h.runtime.tick()

        try await h.runtime.saveCredentials(StubAccount.credentials)
        await h.runtime.tick()
        #expect(h.stub.count(.login) == 1)

        // Saving returns at once; the loop's next step signs in with the new credentials.
        let changed = CpCredentials(email: StubAccount.email, password: "fake-password-new-81d2")
        try await h.runtime.saveCredentials(changed)
        #expect(h.stub.count(.login) == 1)
        await h.runtime.tick()
        #expect(h.stub.count(.login) == 2)
        #expect(try loginPassword(h.stub.requests(.login).last) == "fake-password-new-81d2")

        // A restart with the same credentials does not sign in again.
        let after = try await h.restarted()
        await after.runtime.tick()
        #expect(h.stub.count(.login) == 2)
    }

    /// The credentials file changed while the brain was down (or it stopped between saving them
    /// and telling the machine): the next boot notices by revision and signs in with them.
    @Test func credentialsSavedWhileDownAreUsedOnBoot() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        await h.runtime.tick()
        let changed = CpCredentials(email: StubAccount.email, password: "fake-password-while-down")
        _ = try await CredentialStore(path: h.file("credentials.json"), secrets: SecretRegistry()).save(changed)

        let after = try await h.restarted()
        await after.runtime.tick()

        #expect(h.stub.count(.login) == 2)
        #expect(try loginPassword(h.stub.requests(.login).last) == "fake-password-while-down")
    }

    @Test func corruptSignInStateHoldsSignInsForOneCapWindow() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        try Data("{not json".utf8).write(to: h.file("signin.json"))

        await h.runFor(10 * 60)
        #expect(h.stub.count(.login) == 0)
        #expect(try h.events(kind: "error").contains { $0.contains("damaged") })
        #expect(h.logs.lines.contains { $0.contains("damaged") })
        #expect(FileManager.default.fileExists(atPath: h.file("signin.json.corrupt").path))
        #expect(await h.runtime.snapshot().signInHeldUntil == t0 + SignInPolicy.capWindow)

        // A restart inside the hold keeps holding.
        let after = try await h.restarted()
        await after.runFor(SignInPolicy.capWindow - 10 * 60 - 1)
        #expect(h.stub.count(.login) == 0)
        let id = UUID()
        await after.runtime.signInNow(requestId: id)
        #expect(h.stub.count(.login) == 0)
        #expect(try await after.store.requests(filter: "failed", limit: 5).first?.id == id)

        await after.runFor(2)
        #expect(h.stub.count(.login) == 1)
        #expect(await after.runtime.snapshot().signInHeldUntil == nil)
    }

    @Test func failedSignInRetriesOnTheMachineTimer() async throws {
        let stub = StubChargePoint()
        stub.script(.login, [.http(500, body: "{}"), .http(500, body: "{}")])
        let h = try await RuntimeHarness.make(stub: stub)
        defer { h.cleanup() }

        #expect(await h.runtime.tick() == t0 + 20)
        h.clock.set(t0 + 20)
        #expect(await h.runtime.tick() == t0 + 110)
        #expect(h.stub.count(.userStatus) == 0)
        h.clock.set(t0 + 110)
        await h.runtime.tick()

        #expect(h.stub.requests.map(\.kind) == [.login, .login, .login, .userStatus, .profile])
        #expect(await h.runtime.snapshot().health == .signedIn)
    }

    @Test func accountLapseSignsInOnlyWhenAnAccountCallIsDue() async throws {
        let stub = StubChargePoint()
        stub.script(.profile, [.http(401, body: "{}")])
        let h = try await RuntimeHarness.make(stub: stub)
        defer { h.cleanup() }

        await h.runFor(30 * 60)
        #expect(h.stub.count(.login) == 1)
        #expect(h.stub.count(.userStatus) == 6)
        #expect(try h.count("SELECT COUNT(*) FROM events WHERE kind = 'logout' AND host = 'account'") == 1)

        await h.runtime.tick()
        #expect(h.stub.count(.login) == 2)
        let profile = try #require(h.stub.requests(.profile).last)
        #expect(profile.cookie?.contains("coulomb_sess=\(StubChargePoint.coulomb(2))") == true)
    }

    /// Live incident 2026-12-10 (0.2.13): the account host refused the long-lived session, the
    /// brain signed in again (200), and the account host refused at once, every time. The real
    /// login sets no `coulomb_sess`; its token is the reply's `sessionId`. An account lapse keeps
    /// the jar (the map host still takes it), so the re-sign-in must replace the old token with
    /// the new `sessionId`, not keep the stale one because the merged jar already had a value.
    @Test func reSignInAfterAnAccountLapseSendsTheNewSession() async throws {
        let stub = StubChargePoint()
        stub.script(.login, [StubChargePoint.realSignInReply(1), StubChargePoint.realSignInReply(2)])
        // The first session is taken at boot, then the account host ends it (as it did after
        // about 40 h) and takes only the second; the map host takes any.
        stub.script(.profile, [.http(200, body: StubBodies.profile)])
        let latest = StubChargePoint.session(2)
        stub.respond(.profile) { request in
            let cookie = request.value(forHTTPHeaderField: "Cookie") ?? ""
            let token = request.value(forHTTPHeaderField: "cp-session-token")
            return cookie.contains("coulomb_sess=\(latest)") && token == latest
                ? .http(200, body: StubBodies.profile) : .http(401, body: "{}")
        }
        let h = try await RuntimeHarness.make(stub: stub)
        defer { h.cleanup() }

        // Boot reads the profile (200); the next account read (+30 min) is refused; the one after
        // (+60 min) signs in again first, then reads with the new session.
        await h.runFor(60 * 60 + 1)

        #expect(h.stub.count(.login) == 2)
        let profiles = h.stub.requests(.profile)
        #expect(profiles.count == 3)
        let after = try #require(profiles.last)
        #expect(after.cookie == "coulomb_sess=\(latest); auth-session=\(StubChargePoint.authSession); "
            + "datadome=\(StubChargePoint.dataDome)")
        #expect(after.request.value(forHTTPHeaderField: "cp-session-token") == latest)
        #expect(!h.logs.lines.contains { $0.contains("refused a new session") })
        #expect(try h.count("SELECT COUNT(*) FROM events WHERE kind = 'logout' AND host = 'account'") == 1)
        let saved = try #require(FileManager.default.contents(atPath: h.file("session.json").path))
        #expect(!String(decoding: saved, as: UTF8.self).contains(StubChargePoint.session(1)))
        #expect(await h.runtime.snapshot().health == .signedIn)
    }

    @Test func dataDomeBlockOnAReadIsCallBlocked() async throws {
        let stub = StubChargePoint()
        stub.script(.userStatus, [.http(403, body: StubBodies.dataDomeBlock)])
        let h = try await RuntimeHarness.make(stub: stub)
        defer { h.cleanup() }

        await h.runtime.tick()

        #expect(h.stub.count(.login) == 1)
        #expect(try h.count("SELECT COUNT(*) FROM events WHERE kind = 'callBlocked' AND host = 'map'") == 1)
        #expect(try h.count("SELECT COUNT(*) FROM events WHERE kind = 'logout'") == 0)
        let calls = try await h.store.callStats(day: t0)
        #expect(calls.blocked == 1 && calls.errors == 0 && calls.refusedSignedOut == 0)
    }
}

final class Box<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { get { lock.withLock { stored } } set { lock.withLock { stored = newValue } } }
}

func loginPassword(_ sent: StubChargePoint.Sent?) throws -> String? {
    let body = try #require(sent?.request.httpBody)
    let object = try JSONSerialization.jsonObject(with: body) as? [String: Any]
    return object?["password"] as? String
}
