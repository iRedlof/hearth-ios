import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// Everything the brain read or keeps for one ChargePoint account goes when the account does
/// (new credentials applied, or Forget): the waitlist shown, Auto's last reading, the phone view,
/// and the run, which would otherwise let Auto answer offers for the next account.
@Suite struct BrainAccountResetTests {
    static let other = CpCredentials(email: "other@example.invalid", password: "other-pass-SECRET")

    /// A brain with a fresh WAITING reading at the saved location, no run.
    static func inLine() async throws -> RuntimeHarness {
        let h = try await RuntimeHarness.auto(run: false)
        h.clock.advance(ReadPolicy.mapEvery)
        await h.runtime.tick()
        #expect(await h.runtime.snapshot().spot != nil)
        #expect(await h.runtime.auto.lastIdentity != nil)
        return h
    }

    @Test func forgetClearsTheWaitlistAndAutosReading() async throws {
        let h = try await Self.inLine()
        defer { h.cleanup() }
        try await h.runtime.forgetCredentials()
        let snapshot = await h.runtime.snapshot()
        #expect(snapshot.spot == nil)
        #expect(snapshot.phone == nil)
        #expect(await h.runtime.auto.lastIdentity == nil)
        #expect(await h.runtime.auto.pending == nil)
    }

    @Test func autoOnRightAfterASwitchHasNothingRead() async throws {
        let h = try await Self.inLine()
        defer { h.cleanup() }
        try await h.runtime.saveCredentials(Self.other)
        await h.runtime.tick() // applied and signed in; the next map read is not due yet
        #expect(h.stub.count(.login) == 2)
        #expect(await h.runtime.snapshot().spot == nil, "B does not inherit A's place in line")
        let on = try await h.command(.autoOn)
        #expect(on.outcome == "failed")
        #expect(on.note == AutoNotes.notRead)
        #expect(await h.runtime.runRecord == nil)
    }

    @Test func newCredentialsEndTheRun() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        #expect(await h.runtime.runRecord?.run.armed == true)
        try await h.runtime.saveCredentials(Self.other)
        await h.runtime.tick()
        #expect(await h.runtime.runRecord == nil)
        #expect(!FileManager.default.fileExists(atPath: h.file("run.json").path))
        #expect(h.logs.lines.contains { $0.contains("Run ended: \(AccountRuntime.accountChangedNote)") })
    }

    @Test func forgetEndsTheRun() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        try await h.runtime.forgetCredentials()
        #expect(await h.runtime.runRecord == nil)
        #expect(!FileManager.default.fileExists(atPath: h.file("run.json").path))
    }

    /// New credentials saved by a process that stopped before applying them: the next boot ends
    /// the old account's run too.
    @Test func credentialsAppliedAtBootEndTheRun() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        let credentials = CredentialStore(path: h.file("credentials.json"), secrets: SecretRegistry())
        _ = try await credentials.save(Self.other)
        let restarted = try await h.restarted()
        await restarted.runtime.tick()
        #expect(await restarted.runtime.runRecord == nil)
        #expect(!FileManager.default.fileExists(atPath: h.file("run.json").path))
    }
}
