import Foundation
import Testing
@testable import BrainCore

/// QA-45: the machine's one session refresh while the current session still answers (a stale
/// driver-host session that replies 200 with no charging numbers). Unlike a lapse it keeps the
/// session, and it is never retried: a failure, a block, a refusal before it was sent, or a restart
/// mid-attempt ends it. It goes only when a sign-in could start now (no DataDome hold, the hourly
/// cap allows, nothing running or waiting) and never waits for one.
@Suite struct SignInRefreshTests {
    @Test func aRefreshStartsOneSignInAndKeepsTheSessionSignedIn() {
        var machine = signedInMachine(at: t0 - 600)
        #expect(machine.refreshAllowed(at: t0))
        let attempt = started(machine.refreshSession(at: t0))
        #expect(machine.health == .signedIn, "the old session still answers while the refresh runs")
        #expect(machine.sessionStartedAt == t0 - 600)
        #expect(machine.drainPending().isEmpty, "no logout: nothing refused the session")
        #expect(machine.result(signedIn, attempt: attempt, at: t0 + 2) == .none)
        #expect(machine.sessionStartedAt == t0 + 2)
        #expect(machine.health == .signedIn)
        #expect(machine.drainPending() == [.login(ok: true, reason: nil)])
    }

    @Test func aFailedRefreshIsNeverRetried() {
        var machine = signedInMachine(at: t0 - 600)
        let attempt = started(machine.refreshSession(at: t0))
        #expect(machine.result(timedOut, attempt: attempt, at: t0 + 20) == .none)
        #expect(machine.nextSignInAt == nil, "no ladder: the old session is kept")
        #expect(machine.health == .signedIn)
        #expect(machine.sessionStartedAt == t0 - 600)
        #expect(machine.drainPending() == [.login(ok: false, reason: "timed out")])
        #expect(machine.scheduledSignInDue(at: t0 + 3600) == .none)
    }

    @Test func aBlockedRefreshHoldsSignInsButSchedulesNone() {
        var machine = signedInMachine(at: t0 - 600)
        let attempt = started(machine.refreshSession(at: t0))
        #expect(machine.result(.blocked, attempt: attempt, at: t0) == .none)
        #expect(machine.heldUntil(at: t0 + 60) == t0 + SignInPolicy.blockHolds[0], "DataDome's hold is kept")
        #expect(machine.nextSignInAt == nil, "and no sign-in waits for its end")
        #expect(machine.health == .signedIn)
        #expect(!machine.refreshAllowed(at: t0 + 60))
        #expect(machine.scheduledSignInDue(at: t0 + 7200) == .none)
    }

    @Test func aRejectedRefreshIsARejectedPassword() {
        var machine = signedInMachine(at: t0 - 600)
        let attempt = started(machine.refreshSession(at: t0))
        #expect(machine.result(.rejected(httpCode: 401), attempt: attempt, at: t0) == .alert(rejectedAlert))
        #expect(machine.health == .rejected)
        #expect(machine.nextSignInAt == nil)
    }

    @Test func aRefreshNotAdmittedIsNotCountedAndNotRetried() {
        var machine = signedInMachine(at: t0 - 600)
        let attempt = started(machine.refreshSession(at: t0))
        #expect(machine.notAdmitted(attempt: attempt, until: t0 + 3600, at: t0) == .none)
        #expect(machine.nextSignInAt == nil)
        #expect(machine.health == .signedIn)
        // Not counted: with the first sign-in, the hour holds one place more than these.
        for n in 0..<(SignInPolicy.hourlyCap - 2) {
            let next = started(machine.signInNow(at: t0 + TimeInterval(n + 1)))
            _ = machine.result(signedIn, attempt: next, at: t0 + TimeInterval(n + 1))
        }
        #expect(machine.refreshAllowed(at: t0 + 10), "one place left in the hour")
    }

    @Test func noRefreshAtTheHourlyCap() {
        var machine = SignInMachine(hasCredentials: true)
        for n in 0..<SignInPolicy.hourlyCap {
            let attempt = started(machine.signInNow(at: t0 + TimeInterval(n)))
            _ = machine.result(signedIn, attempt: attempt, at: t0 + TimeInterval(n))
        }
        _ = machine.drainPending()
        #expect(!machine.refreshAllowed(at: t0 + 600))
        #expect(machine.refreshSession(at: t0 + 600) == .none)
        #expect(machine.nextSignInAt == nil, "it never waits for the cap")
        #expect(machine.health == .signedIn)
        #expect(machine.drainPending().isEmpty)
        #expect(machine.refreshAllowed(at: t0 + SignInPolicy.capWindow + 1), "the hour is over")
    }

    @Test func noRefreshDuringADataDomeHold() {
        var machine = signedInMachine(at: t0 - 7200)
        _ = machine.lapse(host: .account, at: t0)
        let attempt = started(machine.accountCallDue(at: t0))
        _ = machine.result(.blocked, attempt: attempt, at: t0)
        _ = machine.drainPending()
        #expect(machine.heldUntil(at: t0 + 60) != nil)
        #expect(!machine.refreshAllowed(at: t0 + 60))
        #expect(machine.refreshSession(at: t0 + 60) == .none)
    }

    @Test func noRefreshUnlessSignedInWithNothingRunningOrWaiting() {
        var running = signedInMachine(at: t0 - 600)
        _ = started(running.refreshSession(at: t0))
        #expect(running.refreshSession(at: t0 + 1) == .none, "one at a time")

        var waiting = signedInMachine(at: t0 - 600)
        let attempt = started(waiting.lapse(host: .map, at: t0))
        _ = waiting.result(timedOut, attempt: attempt, at: t0)
        #expect(waiting.nextSignInAt != nil)
        #expect(!waiting.refreshAllowed(at: t0 + 1) && waiting.refreshSession(at: t0 + 1) == .none)

        var none = SignInMachine(hasCredentials: false)
        #expect(none.refreshSession(at: t0) == .none)
    }

    @Test func aRestartMidRefreshEndsItWithoutARetry() throws {
        var machine = signedInMachine(at: t0 - 600)
        _ = started(machine.refreshSession(at: t0))
        var after = try persisted(machine)
        #expect(after.resume(at: t0 + 30) == .none)
        #expect(after.nextSignInAt == nil)
        #expect(after.health == .signedIn)
        #expect(after.drainPending() == [.login(ok: false, reason: SignInPolicy.interruptedReason)])
    }

    @Test func aLostRefreshIsForgottenWithoutARetry() {
        var machine = signedInMachine(at: t0 - 600)
        let attempt = started(machine.refreshSession(at: t0))
        // Past the attempt timeout: the next entry forgets it; a late result is discarded.
        #expect(machine.scheduledSignInDue(at: t0 + SignInPolicy.attemptTimeout + 1) == .none)
        #expect(machine.result(signedIn, attempt: attempt, at: t0 + 120) == .discardResult)
        #expect(machine.health == .signedIn && machine.nextSignInAt == nil)
    }

    @Test func aStateFileFromBeforeTheRefreshStillReads() throws {
        let machine = signedInMachine(at: t0 - 600)
        var object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(machine))
            as? [String: Any])
        object["refreshAttempt"] = nil
        let data = try JSONSerialization.data(withJSONObject: object)
        var read = try JSONDecoder().decode(SignInMachine.self, from: data)
        #expect(read.refreshAllowed(at: t0))
        #expect(isSignInNow(read.refreshSession(at: t0)))
    }
}

private let rejectedAlert = "Sign-in rejected — update the password"
