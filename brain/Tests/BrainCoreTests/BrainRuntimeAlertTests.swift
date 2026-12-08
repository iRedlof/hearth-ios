import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import BrainCore

/// Sign-in alerts never outlive their cause (final review IMPORTANT 2): a successful sign-in,
/// new credentials and Forget each clear them.
@Suite struct BrainRuntimeAlertTests {
    private static let refused = StubChargePoint.Reply.http(401, body: #"{"error":"invalid credentials"}"#)
    private static let newCredentials = CpCredentials(email: "other@example.invalid", password: "fake-password-22b1")

    @Test func aSuccessfulSignInClearsTheFailingAlert() async throws {
        let stub = StubChargePoint()
        stub.script(.login, [.offline(.notConnectedToInternet), .offline(.notConnectedToInternet),
                             .offline(.notConnectedToInternet)])
        let h = try await RuntimeHarness.make(stub: stub)
        defer { h.cleanup() }

        await h.runFor(5 * 60)
        #expect(await h.runtime.snapshot().alert == SignInPolicy.failingAlert)

        await h.runFor(15 * 60) // the 10-minute retry signs in
        let snapshot = await h.runtime.snapshot()
        #expect(snapshot.health == .signedIn)
        #expect(snapshot.alert == nil)
    }

    @Test func aSignInNowThatSucceedsClearsTheRejectedAlert() async throws {
        let stub = StubChargePoint()
        stub.script(.login, [Self.refused])
        let h = try await RuntimeHarness.make(stub: stub)
        defer { h.cleanup() }
        await h.runtime.tick()
        #expect(await h.runtime.snapshot().alert == SignInPolicy.rejectedAlert)

        await h.runtime.signInNow(requestId: UUID())

        let snapshot = await h.runtime.snapshot()
        #expect(snapshot.health == .signedIn)
        #expect(snapshot.alert == nil)
    }

    @Test func savingNewCredentialsClearsTheRejectedAlertAtOnce() async throws {
        let stub = StubChargePoint()
        stub.script(.login, [Self.refused])
        let h = try await RuntimeHarness.make(stub: stub)
        defer { h.cleanup() }
        await h.runtime.tick()
        #expect(await h.runtime.snapshot().alert == SignInPolicy.rejectedAlert)

        try await h.runtime.saveCredentials(Self.newCredentials)

        #expect(await h.runtime.snapshot().alert == nil, "cleared before the next step signs in")
        await h.runtime.tick()
        #expect(await h.runtime.snapshot().alert == nil)
    }

    @Test func forgetClearsTheRejectedAlert() async throws {
        let stub = StubChargePoint()
        stub.script(.login, [Self.refused])
        let h = try await RuntimeHarness.make(stub: stub)
        defer { h.cleanup() }
        await h.runtime.tick()
        #expect(await h.runtime.snapshot().alert == SignInPolicy.rejectedAlert)

        try await h.runtime.forgetCredentials()

        let snapshot = await h.runtime.snapshot()
        #expect(snapshot.health == .noCredentials)
        #expect(snapshot.alert == nil)
    }

    /// The alert a sign-in raised is still shown while its cause stands.
    @Test func theRejectedAlertStaysWhileThePasswordIsRefused() async throws {
        let stub = StubChargePoint()
        stub.script(.login, [Self.refused])
        let h = try await RuntimeHarness.make(stub: stub)
        defer { h.cleanup() }

        await h.runFor(2 * 3600)

        let snapshot = await h.runtime.snapshot()
        #expect(snapshot.health == .rejected)
        #expect(snapshot.alert == SignInPolicy.rejectedAlert)
        #expect(stub.count(.login) == 1)
    }
}
