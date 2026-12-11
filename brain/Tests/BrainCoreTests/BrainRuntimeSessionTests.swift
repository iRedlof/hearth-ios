import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import BrainCore

/// Cookies, the files under /data, secrets and logging (carry-forward items 2, 3, 10 and 13).
@Suite struct BrainRuntimeSessionTests {
    @Test func cookiesRollAndPersistOwnerOnly() async throws {
        let stub = StubChargePoint()
        stub.script(.userStatus, [.http(200, body: StubBodies.idle, headers: [
            "Set-Cookie": "coulomb_sess=rolled-coulomb-SECRET; Max-Age=7200; Path=/",
        ])])
        let h = try await RuntimeHarness.make(stub: stub)
        defer { h.cleanup() }

        await h.runFor(5 * 60 + 1)

        let next = try #require(h.stub.requests(.userStatus).last)
        #expect(next.cookie == "coulomb_sess=rolled-coulomb-SECRET; auth-session=\(StubChargePoint.authSession); "
            + "datadome=\(StubChargePoint.dataDome)")
        let session = try #require(FileManager.default.contents(atPath: h.file("session.json").path))
        let text = String(decoding: session, as: UTF8.self)
        #expect(text.contains("rolled-coulomb-SECRET"))
        #expect(!text.contains(StubAccount.password) && !text.contains(StubAccount.email))
        for name in ["session.json", "signin.json", "credentials.json", "brain.sqlite"] {
            #expect(try permissions(of: h.file(name).path) == 0o600, "\(name)")
        }
        #expect(await h.secrets.all().contains("rolled-coulomb-SECRET"))
    }

    /// A blocked sign-in's `datadome` clearance is kept for the next try (carry item 3), which
    /// comes after the hour's DataDome hold (`BlockHold`).
    @Test func blockedSignInKeepsItsDataDomeCookie() async throws {
        let stub = StubChargePoint()
        stub.script(.login, [.http(403, body: StubBodies.dataDomeBlock, headers: [
            "Set-Cookie": "datadome=fresh-dd-SECRET; Max-Age=31536000; Domain=.chargepoint.com",
        ])])
        let h = try await RuntimeHarness.make(stub: stub)
        defer { h.cleanup() }

        await h.runFor(3601)

        let logins = h.stub.requests(.login)
        #expect(logins.count == 2)
        #expect(logins.last?.cookie == "datadome=fresh-dd-SECRET")
        #expect(try h.count("SELECT COUNT(*) FROM events WHERE kind = 'callBlocked' AND host = 'login'") == 1)
    }

    /// A session file edited (or damaged) outside the brain: a value that would inject a
    /// cookie (`;` or `,`) or a header (CR/LF) is never sent. Each case runs on its own, since
    /// Darwin drops a whole header value that holds CR/LF, which would hide the others.
    @Test(arguments: [
        ("auth-session", "evil; admin=1", "admin=1"),
        ("auth-session", "evil, admin=1", "admin=1"),
        ("datadome", #"dd\r\nX-Injected: 1"#, "X-Injected"), // JSON-escaped CR LF
    ])
    func unsafeCookieFromDiskIsNeverSent(name: String, stored: String, marker: String) async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        await h.runtime.tick()
        let tampered = #"{"userId":4242,"jar":{"cookies":{"coulomb_sess":"good-coulomb-SECRET","#
            + #""\#(name)":"\#(stored)"}}}"#
        try Data(tampered.utf8).write(to: h.file("session.json"))

        let after = try await h.restarted()
        h.clock.advance(300)
        await after.runtime.tick()

        let read = try #require(h.stub.requests(.userStatus).last)
        #expect(read.cookie == "coulomb_sess=good-coulomb-SECRET")
        for sent in h.stub.requests {
            let headers = sent.request.allHTTPHeaderFields ?? [:]
            #expect(!headers.values.contains { $0.contains(marker) })
        }
    }

    @Test func unsafeSessionTokenMeansSignInAgain() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        await h.runtime.tick()
        let tampered = #"{"userId":4242,"jar":{"cookies":{"coulomb_sess":"bad\r\nX-Injected: 1"}}}"#
        try Data(tampered.utf8).write(to: h.file("session.json"))

        let after = try await h.restarted()
        h.clock.advance(300)
        await after.runtime.tick()

        #expect(h.stub.count(.login) == 2)
        #expect(!h.stub.requests.contains { ($0.request.allHTTPHeaderFields ?? [:]).values.contains { $0.contains("X-Injected") } })
    }

    @Test func nothingSecretIsStoredOrLogged() async throws {
        let stub = StubChargePoint()
        stub.script(.userStatus, [.http(401, body: "{}"), .offline(.timedOut)])
        stub.script(.profile, [.http(500, body: #"{"error":"person@example.invalid"}"#)])
        let h = try await RuntimeHarness.make(stub: stub)
        defer { h.cleanup() }

        await h.runFor(3600)
        await h.runtime.signInNow(requestId: UUID())
        _ = await h.runtime.snapshot()

        // Boot, the map lapse and "Sign in now".
        #expect(h.stub.count(.login) == 3)
        let secrets = [StubAccount.email, StubAccount.password, StubChargePoint.authSession, StubChargePoint.dataDome]
            + (1...3).flatMap { [StubChargePoint.session($0), StubChargePoint.ssoSession($0), StubChargePoint.coulomb($0)] }
        let registered = await h.secrets.all()
        for secret in secrets {
            #expect(registered.contains(secret), "\(secret) registered")
        }
        let stored = try dumpEveryColumn(path: h.dbPath)
        #expect(!h.logs.lines.isEmpty)
        for secret in secrets {
            #expect(!stored.contains { $0.contains(secret) }, "stored: \(secret)")
            #expect(!h.logs.lines.contains { $0.contains(secret) }, "logged: \(secret)")
        }
    }

    @Test func credentialStoreIsOwnerOnlyAndForgetRemovesThePassword() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("brain-creds-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("credentials.json")
        let secrets = SecretRegistry()
        let store = CredentialStore(path: path, secrets: secrets)

        #expect(try await store.load() == nil)
        #expect(try await store.save(StubAccount.credentials) == true)
        #expect(try await store.save(StubAccount.credentials) == false)
        #expect(try permissions(of: path.path) == 0o600)
        #expect(await secrets.all().contains(StubAccount.password))

        let reopened = CredentialStore(path: path, secrets: SecretRegistry())
        let loaded = try #require(try await reopened.load())
        #expect(loaded.email == StubAccount.email && loaded.password == StubAccount.password)
        let revision = try await reopened.revision

        try await reopened.forget()
        #expect(try await reopened.load() == nil)
        let text = String(decoding: try Data(contentsOf: path), as: UTF8.self)
        #expect(!text.contains(StubAccount.password) && !text.contains(StubAccount.email))
        #expect(try await reopened.revision != revision)

        await #expect(throws: CredentialStoreError.self) {
            try await reopened.save(CpCredentials(email: " ", password: "x"))
        }
    }

    @Test func forgetStopsSigningInAndDropsTheSession() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        await h.runtime.tick()

        try await h.runtime.forgetCredentials()
        await h.runFor(3600)

        #expect(h.stub.count(.login) == 1)
        #expect(h.stub.count(.userStatus) == 1)
        #expect(!FileManager.default.fileExists(atPath: h.file("session.json").path))
        #expect(await h.runtime.snapshot().health == .noCredentials)
    }

    /// The live session's values stay registered however many cookies roll by (the registry's
    /// recent window holds 64): its `sessionId`, `ssoSessionId` and current jar values are pinned.
    @Test func liveSessionSecretsSurviveManyRolls() async throws {
        let stub = StubChargePoint()
        stub.script(.userStatus, (1...200).map { n in
            .http(200, body: StubBodies.idle, headers: ["Set-Cookie": "coulomb_sess=rolled-\(n)-SECRET; Max-Age=7200"])
        })
        let h = try await RuntimeHarness.make(stub: stub)
        defer { h.cleanup() }
        await h.runFor(200 * 300)
        #expect(h.stub.count(.login) == 1)

        let live = [StubChargePoint.session(1), StubChargePoint.ssoSession(1), "rolled-200-SECRET",
                    StubChargePoint.authSession, StubChargePoint.dataDome, StubAccount.password, StubAccount.email]
        try await h.store.append(.error("leak check: " + live.joined(separator: " ")), at: h.clock.now())

        let stored = try dumpEveryColumn(path: h.dbPath)
        for secret in live {
            #expect(!stored.contains { $0.contains(secret) }, "stored: \(secret)")
        }
    }

    /// Fewer secrets at rest: session.json keeps the cookie jar and the user id, never the
    /// sign-in's `sessionId` or `ssoSessionId`.
    @Test func sessionFileHoldsNoSignInIds() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        await h.runtime.tick()
        await h.runtime.signInNow(requestId: UUID())

        let text = String(decoding: try Data(contentsOf: h.file("session.json")), as: UTF8.self)
        #expect(text.contains(StubChargePoint.coulomb(2)))
        for id in [StubChargePoint.session(1), StubChargePoint.ssoSession(1),
                   StubChargePoint.session(2), StubChargePoint.ssoSession(2)] {
            #expect(!text.contains(id), "\(id)")
        }
        // After a restart the jar values are pinned again.
        let after = try await h.restarted()
        h.clock.advance(300)
        await after.runtime.tick()
        #expect(await after.secrets.all().contains(StubChargePoint.coulomb(2)))
    }

    @Test func productionRuntimeIsBuiltWithoutATransport() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("brain-prod-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let secrets = SecretRegistry()
        let config = BrainRuntimeConfig(timeZone: losAngeles, clockSync: ManualClockSync(false),
                                        logSink: LogCapture().sink)
        let record = AccountRecord(id: harnessAccount, nickname: "Main", test: false, state: .active, bindings: [],
                                   createdAt: t0, lastSeenAt: nil)

        let synced = try await withCpHTTP { http in
            let master = try MasterKey.loadOrCreate(at: dir.appendingPathComponent(MasterKey.fileName))
            let factory = AccountHost.productionFactory(role: .production, gate: StubGate(), http: http,
                                                        secrets: secrets, keyDirectory: dir, master: master,
                                                        config: config)
            let unit = try await factory(record, dir.appendingPathComponent("accounts/\(harnessAccount.rawValue)"),
                                         PauseSwitch())
            return await unit.runtime.snapshot().clockSynced
        }

        #expect(synced == false)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(
            "accounts/\(harnessAccount.rawValue)/device.json").path), "each account has its own udid")
    }

    @Test func snapshotCarriesTheDashboardShape() async throws {
        let stub = StubChargePoint()
        stub.setDefault(.userStatus, .http(200, body: StubBodies.acceptPending))
        let h = try await RuntimeHarness.make(stub: stub)
        defer { h.cleanup() }
        await h.runtime.tick()
        await h.runtime.signInNow(requestId: UUID())

        let snapshot = await h.runtime.snapshot()

        #expect(snapshot.now == t0)
        #expect(snapshot.sessionStart == t0)
        #expect(snapshot.watchOnlySince == t0)
        #expect(snapshot.runDevice == nil)
        #expect(snapshot.totals.today.requests == 1 && snapshot.totals.today.finished == 1)
        #expect(snapshot.totals.week.requests == 1)
        #expect(snapshot.signIn.loginsToday == 2)
        #expect(snapshot.calls.calls >= 4)
        #expect(snapshot.requests.count == 1)
        #expect(snapshot.storeProblem == nil)
        let spot = try #require(snapshot.spot)
        #expect(spot.building == "MG" && spot.chargers == 2 && spot.position == 3)
    }
}
