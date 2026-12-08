import Foundation
import Testing
@testable import BrainCore

// Shared fixtures for the sign-in machine suites.

// 2026-12-08T09:00:00-08:00
let t0 = Date(timeIntervalSince1970: 1_796_749_200)
let timedOut = CpSignInResult.failed(reason: "timed out")
let fakeSession = "fake-session-SECRET"
let fakeCookie = "fake-cookie-SECRET"
let signedIn = CpSignInResult.signedIn(session: fakeSession, userId: 42,
                                       cookies: ["coulomb_sess": fakeCookie, "auth-session": fakeCookie])

func isSignInNow(_ action: SignInAction) -> Bool { action.attempt != nil }

/// Starts the sign-in an action asked for; fails the test when the action is not `.signInNow`.
func started(_ action: SignInAction, sourceLocation: SourceLocation = #_sourceLocation) -> SignInAttemptID {
    guard let attempt = action.attempt else {
        Issue.record("expected .signInNow, got \(action)", sourceLocation: sourceLocation)
        return SignInAttemptID(rawValue: -1)
    }
    return attempt
}

/// A machine whose session started at `at`, with its events drained.
func signedInMachine(at: Date) -> SignInMachine {
    var machine = SignInMachine(hasCredentials: true)
    let attempt = started(machine.signInNow(at: at))
    _ = machine.result(signedIn, attempt: attempt, at: at)
    _ = machine.drainPending()
    return machine
}

func persisted(_ machine: SignInMachine) throws -> SignInMachine {
    try JSONDecoder().decode(SignInMachine.self, from: JSONEncoder().encode(machine))
}
