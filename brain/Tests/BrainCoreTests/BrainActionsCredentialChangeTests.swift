import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// An action never runs on a session that belongs to credentials other than the saved ones
/// (Codex P2 on PR #84): new credentials block actions until they are applied, applying them
/// ends the old session before the new sign-in, and a restart never revives it.
@Suite struct BrainActionsCredentialChangeTests {
    static let other = CpCredentials(email: "someone-else@example.invalid", password: "another-fake-pw-21")
    static let newDetails = "Signing in with the new ChargePoint details — try again in a moment"

    @Test func changedCredentialsBlockAQueuedActionUntilApplied() async throws {
        let h = try await actingHarness()
        defer { h.cleanup() }
        try await h.runtime.saveCredentials(Self.other)
        #expect(await h.runtime.session.isLive, "the old session is still in memory until the step")

        let row = try await run(h, .leave)

        #expect(row.outcome == "failed")
        #expect(row.note == Self.newDetails)
        #expect(h.stub.actionRequests.isEmpty, "nothing sent on the old account's session")
    }

    @Test func theSameCredentialsSavedAgainAreNoChange() async throws {
        let h = try await actingHarness()
        defer { h.cleanup() }
        try await h.runtime.saveCredentials(StubAccount.credentials)

        let row = try await run(h, .leave)

        #expect(row.outcome == "finished")
        #expect(h.stub.count(.leave) == 1)
    }

    /// Saved while the action's preflight runs: the last check before the send refuses it.
    @Test func credentialsChangedDuringThePreflightSendNothing() async throws {
        let h = try await actingHarness()
        defer { h.cleanup() }
        let runtime = h.runtime
        await runtime.setActionSendHook { try? await runtime.saveCredentials(Self.other) }

        let row = try await run(h, .leave)

        #expect(row.outcome == "failed")
        #expect(row.note == Self.newDetails)
        #expect(h.stub.actionRequests.isEmpty)
    }

    /// Applying them ends the old session first: when the new sign-in fails, nothing is left to
    /// act on, in memory or in session.json.
    @Test func applyingThemEndsTheOldSessionEvenWhenTheSignInFails() async throws {
        let h = try await actingHarness()
        defer { h.cleanup() }
        h.stub.script(.login, [.http(401, body: #"{"error":"invalid credentials"}"#)])
        try await h.runtime.saveCredentials(Self.other)
        await h.runtime.tick()

        #expect(await h.runtime.session.isLive == false)
        let kept = try String(contentsOf: h.file("session.json"), encoding: .utf8)
        #expect(!kept.contains(StubChargePoint.coulomb(1)), "the old session token is gone from disk")
        let row = try await run(h, .leave)
        #expect(row.outcome == "failed")
        #expect(h.stub.actionRequests.isEmpty)
    }

    @Test func appliedAndSignedInTheActionRuns() async throws {
        let h = try await actingHarness()
        defer { h.cleanup() }
        let logins = h.stub.count(.login)
        try await h.runtime.saveCredentials(Self.other)
        await h.runtime.tick()
        #expect(h.stub.count(.login) == logins + 1, "one sign-in, with the new details")
        #expect(await h.runtime.session.isLive)

        let row = try await run(h, .leave)
        #expect(row.outcome == "finished")
        #expect(h.stub.count(.leave) == 1)
    }

    /// Saved by an earlier process that stopped before it applied them: the boot never acts on
    /// the session.json of the old details.
    @Test func aRestartDoesNotReviveTheOldSession() async throws {
        let h = try await actingHarness()
        defer { h.cleanup() }
        _ = try await h.credentials.save(Self.other) // on disk, never applied by this process
        h.stub.script(.login, [.http(401, body: #"{"error":"invalid credentials"}"#)])

        let after = try await h.restarted()
        await after.runtime.tick()

        #expect(await after.runtime.session.isLive == false)
        let command = BrainCommand(requestId: UUID(), source: .dashboard, kind: .leave)
        #expect(try await after.runtime.acceptCommand(command))
        await after.runtime.runCommand(command)
        #expect(after.stub.actionRequests.isEmpty)
    }

    // MARK: - Helpers

    private func actingHarness() async throws -> RuntimeHarness {
        let h = try await RuntimeHarness.make()
        h.stub.confirmActions()
        h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.waiting))
        await h.runtime.tick()
        try await h.runtime.setWatchOnly(false)
        var settings = await h.runtime.settings
        settings.location = BrainActionsTests.location
        try await h.runtime.saveSettings(settings)
        #expect(await h.runtime.actsAllowed)
        return h
    }

    private func run(_ h: RuntimeHarness, _ kind: BrainCommandKind,
                     sourceLocation: SourceLocation = #_sourceLocation) async throws -> RequestRow {
        let command = BrainCommand(requestId: UUID(), source: .dashboard, kind: kind)
        #expect(try await h.runtime.acceptCommand(command), sourceLocation: sourceLocation)
        await h.runtime.runCommand(command)
        let rows = try await h.store.requests(filter: "all", limit: 50)
        return try #require(rows.first { $0.id == command.requestId }, sourceLocation: sourceLocation)
    }
}
