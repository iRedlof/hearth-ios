import Foundation
import SQLite
import Testing
@testable import BrainCore

/// Saving and forgetting the ChargePoint credentials are owner requests too (Phase 1 gap: "log
/// every request"), and their rows never carry the email or password.
@Suite struct CredentialRequestLogTests {
    private static let fakeEmail = "row-owner@example.invalid"
    private static let fakePassword = "fake-password-row-5e1c"
    private static let fresh = CpCredentials(email: fakeEmail, password: fakePassword)

    @Test func credentialSaveIsARequestRow() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        await h.runtime.tick()

        try await h.runtime.saveCredentials(Self.fresh)

        let row = try await onlyRow(h, command: StoreVocabulary.saveCredentials)
        #expect(row.source == "dashboard")
        #expect(row.title == "Saved ChargePoint sign-in")
        #expect(row.outcome == "finished")
        #expect(row.note == "Saved; signing in")
        #expect(row.steps.map(\.label) == ["Received from Dashboard", "Saved"])
        #expect(row.steps.last?.tone == "ok")
        try expectNoCredentials(in: row)
    }

    @Test func anUnchangedSaveIsStillARequestRow() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        await h.runtime.tick()

        try await h.runtime.saveCredentials(StubAccount.credentials)

        let row = try await onlyRow(h, command: StoreVocabulary.saveCredentials)
        #expect(row.outcome == "finished")
        #expect(row.note == "Saved; nothing changed")
        #expect(row.steps.map(\.label) == ["Received from Dashboard", "Saved"])
        try expectNoCredentials(in: row, email: StubAccount.email, password: StubAccount.password)
    }

    /// A save the store refuses (empty password) is a failed row with the reason, and still
    /// never carries what was sent.
    @Test func aRefusedSaveIsAFailedRow() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        await h.runtime.tick()

        await #expect(throws: CredentialStoreError.self) {
            try await h.runtime.saveCredentials(CpCredentials(email: Self.fakeEmail, password: ""))
        }

        let row = try await onlyRow(h, command: StoreVocabulary.saveCredentials)
        #expect(row.outcome == "failed")
        #expect(row.note == "Enter the ChargePoint email and password")
        #expect(row.steps.map(\.label) == ["Received from Dashboard", "Failed"])
        #expect(row.steps.last?.tone == "fail")
        try expectNoCredentials(in: row)
    }

    @Test func forgetIsARequestRow() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        await h.runtime.tick()

        try await h.runtime.forgetCredentials()

        let row = try await onlyRow(h, command: StoreVocabulary.forgetCredentials)
        #expect(row.source == "dashboard")
        #expect(row.title == "Forgot ChargePoint sign-in")
        #expect(row.outcome == "finished")
        #expect(row.note == "Forgotten; signing in stops")
        #expect(row.steps.map(\.label) == ["Received from Dashboard", "Forgotten"])
        #expect(row.steps.last?.tone == "ok")
        try expectNoCredentials(in: row, email: StubAccount.email, password: StubAccount.password)
    }

    /// The credentials file cannot be replaced (a directory stands where it goes; a directory
    /// survives even root, which runs the Linux CI): Forget fails, and so does its row.
    @Test func aForgetThatCannotWriteIsAFailedRow() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        await h.runtime.tick()
        let path = h.file("credentials.json")
        try FileManager.default.removeItem(at: path)
        try FileManager.default.createDirectory(at: path.appendingPathComponent("blocker"),
                                                withIntermediateDirectories: true)

        await #expect(throws: (any Error).self) { try await h.runtime.forgetCredentials() }

        let row = try await onlyRow(h, command: StoreVocabulary.forgetCredentials)
        #expect(row.outcome == "failed")
        #expect(row.note == "The credentials could not be removed")
        #expect(row.steps.map(\.label) == ["Received from Dashboard", "Failed"])
        #expect(row.steps.last?.tone == "fail")
        try expectNoCredentials(in: row, email: StubAccount.email, password: StubAccount.password)
    }

    /// The store refuses the row: the owner's save still lands (and is used), and the refusal is
    /// logged; no half row is left behind.
    @Test func aSaveStillRunsWhenTheStoreRefusesItsRow() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        await h.runtime.tick()
        try Connection(h.dbPath).run(
            "CREATE TRIGGER refuse_requests BEFORE INSERT ON requests BEGIN SELECT RAISE(ABORT, 'refused'); END")

        try await h.runtime.saveCredentials(Self.fresh)

        let saved = try #require(try await h.credentials.load())
        #expect(saved.email == Self.fakeEmail && saved.password == Self.fakePassword)
        #expect(h.logs.lines.contains { $0.contains("Could not record the saveCredentials request") })
        #expect(try h.count("SELECT COUNT(*) FROM requests") == 0)
        #expect(try h.count("SELECT COUNT(*) FROM request_steps") == 0)
        await h.runtime.tick()
        #expect(try loginPassword(h.stub.requests(.login).last) == Self.fakePassword, "signed in with them")
    }

    @Test func bothWordsAreInTheVocabulary() {
        #expect(StoreVocabulary.titles[StoreVocabulary.saveCredentials] == "Saved ChargePoint sign-in")
        #expect(StoreVocabulary.titles[StoreVocabulary.forgetCredentials] == "Forgot ChargePoint sign-in")
        #expect(StoreVocabulary.postable.isDisjoint(with: StoreVocabulary.loggedOnly))
        #expect(StoreVocabulary.postable.union(StoreVocabulary.loggedOnly) == Set(StoreVocabulary.titles.keys))
        #expect(StoreVocabulary.postable.contains(StoreVocabulary.signIn))
    }

    // MARK: - Helpers

    private func onlyRow(_ h: RuntimeHarness, command: String,
                         sourceLocation: SourceLocation = #_sourceLocation) async throws -> RequestRow {
        let rows = try await h.store.requests(filter: "all", limit: 50).filter { $0.command == command }
        #expect(rows.count == 1, sourceLocation: sourceLocation)
        return try #require(rows.first, sourceLocation: sourceLocation)
    }

    /// Dumps the row as the API writes it and asserts neither value (nor a redaction mask, which
    /// would mean a value reached the row and was only caught on the way in) is there.
    private func expectNoCredentials(in row: RequestRow, email: String = fakeEmail, password: String = fakePassword,
                                     sourceLocation: SourceLocation = #_sourceLocation) throws {
        let dump = try #require(String(data: try BrainJSON.encoder(timeZone: losAngeles).encode(row),
                                       encoding: .utf8))
        #expect(!dump.contains(email), sourceLocation: sourceLocation)
        #expect(!dump.contains(password), sourceLocation: sourceLocation)
        #expect(!dump.contains(Redactor.mask), sourceLocation: sourceLocation)
    }
}
