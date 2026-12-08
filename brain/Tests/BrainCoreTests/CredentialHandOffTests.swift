import Foundation
import SQLite
import Testing
@testable import BrainCore

/// The hand-off from `saveCredentials` (which returns at once) to the loop that signs in with
/// them, and the store's all-or-nothing request acceptance.
@Suite struct CredentialHandOffTests {
    private static let newPassword = "fake-password-handoff-3e1b"

    @Test func credentialsSavedDuringAReadAreUsedWithoutWaiting() async throws {
        let stub = StubChargePoint()
        let release = DispatchSemaphore(value: 0)
        let held = Flag()
        stub.onRequest { kind in
            // Holds the first map read (the boot tick's) until the test lets it go.
            guard kind == .userStatus, !held.isSet else { return }
            held.set()
            _ = release.wait(timeout: .now() + 5)
        }
        let h = try await RuntimeHarness.make(stub: stub)
        defer { h.cleanup() }
        let loop = Task { await h.runtime.run() }
        defer { loop.cancel() }
        #expect(await eventually { held.isSet }, "the boot tick is inside its map read")
        #expect(h.stub.count(.login) == 1)

        // Saved while the tick runs: there is no nap to cut short yet.
        try await h.runtime.saveCredentials(CpCredentials(email: StubAccount.email, password: Self.newPassword))
        release.signal()

        // The login with the new password follows without the clock moving.
        #expect(await eventually { h.stub.count(.login) == 2 })
        #expect(try loginPassword(h.stub.requests(.login).last) == Self.newPassword)
        #expect(h.clock.now() == t0)
    }

    /// A save that lands while the loop reads the previous one back is not lost (final review
    /// MINOR 3): the next step signs in with it.
    @Test func credentialsSavedDuringTheReadBackAreNotLost() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        await h.runtime.tick() // boot: signed in with the first credentials
        let second = CpCredentials(email: StubAccount.email, password: Self.newPassword)
        let third = CpCredentials(email: StubAccount.email, password: "fake-password-third-9d4c")
        let runtime = h.runtime
        let once = Flag()
        await h.runtime.setCredentialsReadHook {
            guard !once.isSet else { return }
            once.set()
            #expect((try? await runtime.saveCredentials(third)) != nil)
        }

        try await h.runtime.saveCredentials(second)
        await h.runtime.tick() // reads `second` back; `third` is saved during that read
        #expect(h.stub.count(.login) == 2)
        #expect(try loginPassword(h.stub.requests(.login).last) == Self.newPassword)

        await h.runtime.tick()
        #expect(h.stub.count(.login) == 3, "the newer save is applied by the next step")
        #expect(try loginPassword(h.stub.requests(.login).last) == "fake-password-third-9d4c")
    }

    @Test func unreadableCredentialsAfterASaveKeepTheMachine() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        await h.runtime.tick() // boot: signed in with the first credentials
        #expect(h.stub.count(.login) == 1)

        let changed = CpCredentials(email: StubAccount.email, password: Self.newPassword)
        try await h.runtime.saveCredentials(changed)
        // The file is damaged before the loop reads it back.
        try Data("{not json".utf8).write(to: h.file("credentials.json"))
        await h.credentials.invalidateCache()

        await h.runtime.tick()
        var snapshot = await h.runtime.snapshot()
        #expect(snapshot.health == .signedIn, "the machine is not told the credentials were forgotten")
        #expect(snapshot.alert == BrainRuntime.unreadableCredentialsAlert)
        #expect(h.stub.count(.login) == 1)
        #expect(try h.events(kind: "error").count == 1)

        await h.runtime.tick() // still unreadable: tried again, reported once
        #expect(try h.events(kind: "error").count == 1)

        // The owner saves them again (here: the file is repaired); the next step signs in with them.
        _ = try await CredentialStore(path: h.file("credentials.json"), secrets: SecretRegistry()).save(changed)
        await h.credentials.invalidateCache()
        await h.runtime.tick()
        snapshot = await h.runtime.snapshot()
        #expect(h.stub.count(.login) == 2)
        #expect(try loginPassword(h.stub.requests(.login).last) == Self.newPassword)
        #expect(snapshot.alert == nil)
        #expect(snapshot.health == .signedIn)
    }

    @Test func failedStepLeavesNoOrphanRequest() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        let other = try Connection(h.dbPath)
        try other.run("CREATE TRIGGER fail_step BEFORE INSERT ON request_steps BEGIN SELECT RAISE(ABORT, 'injected'); END")
        let id = UUID()

        await #expect(throws: (any Error).self) {
            _ = try await h.store.receive(id: id, source: "dashboard", command: "signIn",
                                          label: "Received from Dashboard", at: t0)
        }
        #expect(try await h.store.requests(filter: nil, limit: 5).isEmpty, "no orphan running row")
        #expect(try h.count("SELECT COUNT(*) FROM events") == 0)
        #expect(try await h.store.totals(day: t0).requests == 0)

        try other.run("DROP TRIGGER fail_step")
        #expect(try await h.store.receive(id: id, source: "dashboard", command: "signIn",
                                          label: "Received from Dashboard", at: t0), "a retry is new, not a duplicate")
        #expect(try await h.store.requests(filter: nil, limit: 5).first?.steps.count == 1)
    }
}
