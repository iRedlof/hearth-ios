import Foundation
import Testing
@testable import BrainCore

// 2026-12-08T09:00:00-08:00
private let t0 = Date(timeIntervalSince1970: 1_796_749_200)
private let failingAlert = "ChargePoint sign-in is failing — use the ChargePoint app"
private let rejectedAlert = "Sign-in rejected — update the password"
private let timedOut = CpSignInResult.failed(reason: "timed out")
private let fakeSession = "fake-session-SECRET"
private let fakeCookie = "fake-cookie-SECRET"
private let signedIn = CpSignInResult.signedIn(session: fakeSession, userId: 42,
                                               cookies: ["coulomb_sess": fakeCookie, "auth-session": fakeCookie])

private func isSignInNow(_ action: SignInAction) -> Bool { action.attempt != nil }

/// Starts the sign-in an action asked for; fails the test when the action is not `.signInNow`.
private func started(_ action: SignInAction, sourceLocation: SourceLocation = #_sourceLocation) -> SignInAttemptID {
    guard let attempt = action.attempt else {
        Issue.record("expected .signInNow, got \(action)", sourceLocation: sourceLocation)
        return SignInAttemptID(rawValue: -1)
    }
    return attempt
}

/// A machine whose session started at `at`, with its events drained.
private func signedInMachine(at: Date) -> SignInMachine {
    var machine = SignInMachine(hasCredentials: true)
    let attempt = started(machine.signInNow(at: at))
    _ = machine.result(signedIn, attempt: attempt, at: at)
    _ = machine.drainPending()
    return machine
}

private func persisted(_ machine: SignInMachine) throws -> SignInMachine {
    try JSONDecoder().decode(SignInMachine.self, from: JSONEncoder().encode(machine))
}

@Suite struct SignInMachineTests {
    @Test func startDateIsTheBriefsT0() {
        #expect(t0 == ISO8601DateFormatter().date(from: "2026-12-08T09:00:00-08:00"))
    }

    // MARK: Lapses

    @Test func mapLapseSignsInAtOnce() {
        var machine = signedInMachine(at: t0 - 600)

        #expect(isSignInNow(machine.lapse(host: .map, at: t0)))
        #expect(machine.drainPending() == [.logout(host: .map, sessionAge: 600)])
        #expect(machine.health == .signingIn)
        #expect(machine.sessionStartedAt == nil)
    }

    @Test func portalLapseSignsInAtOnce() {
        var machine = signedInMachine(at: t0 - 60)

        #expect(isSignInNow(machine.lapse(host: .portal, at: t0)))
        #expect(machine.drainPending() == [.logout(host: .portal, sessionAge: 60)])
    }

    @Test func lapseWithUnknownSessionStartHasZeroAge() {
        var machine = SignInMachine(hasCredentials: true)

        #expect(isSignInNow(machine.lapse(host: .map, at: t0)))
        #expect(machine.drainPending() == [.logout(host: .map, sessionAge: 0)])
    }

    @Test func accountLapseWaitsUntilNeeded() {
        var machine = signedInMachine(at: t0 - 7200)

        #expect(machine.lapse(host: .account, at: t0) == .signInWhenAccountNeeded)
        #expect(machine.drainPending() == [.logout(host: .account, sessionAge: 7200)])
        #expect(machine.health == .signedIn)

        // A second account 401 before the sign-in is the same lapse: no second logout.
        #expect(machine.lapse(host: .account, at: t0 + 30) == .signInWhenAccountNeeded)
        #expect(machine.drainPending().isEmpty)

        // The account call falls due: the runtime asks for the sign-in through its own entry.
        let attempt = started(machine.accountCallDue(at: t0 + 300))
        #expect(machine.result(signedIn, attempt: attempt, at: t0 + 300) == .none)
        // Signed in again: the account host no longer needs a sign-in.
        #expect(machine.accountCallDue(at: t0 + 400) == .none)
    }

    @Test func accountCallDueWithoutALapseDoesNothing() {
        var machine = signedInMachine(at: t0)
        #expect(machine.accountCallDue(at: t0 + 60) == .none)
    }

    @Test func accountCallDueNeverRetriesARejectedPassword() {
        var machine = signedInMachine(at: t0 - 7200)
        _ = machine.lapse(host: .account, at: t0)
        let attempt = started(machine.accountCallDue(at: t0 + 10))
        #expect(machine.result(.rejected(httpCode: 401), attempt: attempt, at: t0 + 10) == .alert(rejectedAlert))

        for minute in 1...60 {
            #expect(machine.accountCallDue(at: t0 + 10 + Double(minute * 60)) == .none)
        }
        #expect(machine.health == .rejected)
    }

    @Test func accountCallDueLeavesAWaitingRetryAndItsLadderAlone() {
        var machine = signedInMachine(at: t0 - 7200)
        _ = machine.lapse(host: .account, at: t0)
        let first = started(machine.accountCallDue(at: t0))
        #expect(machine.result(timedOut, attempt: first, at: t0) == .signInAt(t0 + 20))

        #expect(machine.accountCallDue(at: t0 + 5) == .none)
        #expect(machine.nextSignInAt == t0 + 20)

        // The ladder carries on: 2nd failure +90 s, 3rd failure alerts.
        let second = started(machine.scheduledSignInDue(at: t0 + 20))
        #expect(machine.accountCallDue(at: t0 + 21) == .none)
        #expect(machine.result(timedOut, attempt: second, at: t0 + 20) == .signInAt(t0 + 110))
        let third = started(machine.scheduledSignInDue(at: t0 + 110))
        #expect(machine.result(timedOut, attempt: third, at: t0 + 110)
            == .alertAndSignInAt(failingAlert, t0 + 710))
    }

    // MARK: Retry ladder

    @Test func failuresRetryAt20And90Seconds() {
        var machine = SignInMachine(hasCredentials: true)
        let a1 = started(machine.signInNow(at: t0))

        #expect(machine.result(timedOut, attempt: a1, at: t0) == .signInAt(t0 + 20))
        #expect(machine.health == .retrying)
        let t1 = t0 + 20
        let a2 = started(machine.scheduledSignInDue(at: t1))
        #expect(machine.result(.failed(reason: "rate limited"), attempt: a2, at: t1) == .signInAt(t1 + 90))
        let t2 = t1 + 90
        let a3 = started(machine.scheduledSignInDue(at: t2))
        #expect(machine.result(timedOut, attempt: a3, at: t2) == .alertAndSignInAt(failingAlert, t2 + 600))
        #expect(machine.nextSignInAt == t2 + 600)
        #expect(machine.health == .retrying)

        // From then on: every 10 minutes, without a second alert.
        let t3 = t2 + 600
        let a4 = started(machine.scheduledSignInDue(at: t3))
        #expect(machine.result(timedOut, attempt: a4, at: t3) == .signInAt(t3 + 600))
        #expect(machine.drainPending() == [
            .login(ok: false, reason: "timed out"), .login(ok: false, reason: "rate limited"),
            .login(ok: false, reason: "timed out"), .login(ok: false, reason: "timed out"),
        ])
    }

    @Test func blockedIsItsOwnReason() {
        var machine = SignInMachine(hasCredentials: true)
        let a1 = started(machine.signInNow(at: t0))

        #expect(machine.result(.blocked, attempt: a1, at: t0) == .signInAt(t0 + 20))
        #expect(machine.health == .blocked)
        let t1 = t0 + 20
        let a2 = started(machine.scheduledSignInDue(at: t1))
        #expect(machine.health == .blocked)
        #expect(machine.result(.blocked, attempt: a2, at: t1) == .signInAt(t1 + 90))
        let t2 = t1 + 90
        let a3 = started(machine.scheduledSignInDue(at: t2))
        #expect(machine.result(.blocked, attempt: a3, at: t2) == .alertAndSignInAt(failingAlert, t2 + 600))
        #expect(machine.health == .blocked)
        let blockedLogin = BrainEvent.login(ok: false, reason: "blocked by DataDome")
        #expect(machine.drainPending() == [blockedLogin, blockedLogin, blockedLogin])
    }

    @Test func successRecordsLoginAndSessionStart() {
        var machine = SignInMachine(hasCredentials: true)
        let attempt = started(machine.signInNow(at: t0))

        #expect(machine.result(signedIn, attempt: attempt, at: t0 + 2) == .none)
        #expect(machine.health == .signedIn)
        #expect(machine.sessionStartedAt == t0 + 2)
        #expect(machine.nextSignInAt == nil)
        #expect(machine.drainPending() == [.login(ok: true, reason: nil)])
    }

    @Test func successResetsTheLadder() {
        var machine = SignInMachine(hasCredentials: true)
        let a1 = started(machine.signInNow(at: t0))
        _ = machine.result(timedOut, attempt: a1, at: t0)
        let a2 = started(machine.scheduledSignInDue(at: t0 + 20))
        _ = machine.result(timedOut, attempt: a2, at: t0 + 20)
        let a3 = started(machine.scheduledSignInDue(at: t0 + 110))
        _ = machine.result(signedIn, attempt: a3, at: t0 + 110)

        let a4 = started(machine.lapse(host: .map, at: t0 + 1000))
        #expect(machine.result(timedOut, attempt: a4, at: t0 + 1000) == .signInAt(t0 + 1020))
    }

    // MARK: Rejected credentials

    @Test func rejectedCredentialsStopRetrying() {
        var machine = SignInMachine(hasCredentials: true)
        let attempt = started(machine.signInNow(at: t0))

        #expect(machine.result(.rejected(httpCode: 401), attempt: attempt, at: t0) == .alert(rejectedAlert))
        #expect(machine.health == .rejected)
        #expect(machine.nextSignInAt == nil)
        #expect(machine.drainPending() == [.login(ok: false, reason: "rejected (HTTP 401)")])

        #expect(machine.lapse(host: .map, at: t0 + 60) == .none)
        #expect(machine.lapse(host: .portal, at: t0 + 120) == .none)
        #expect(machine.lapse(host: .account, at: t0 + 180) == .none)
        #expect(machine.scheduledSignInDue(at: t0 + 200) == .none)
        #expect(machine.resume(at: t0 + 300) == .none)
        #expect(machine.drainPending().isEmpty)
        #expect(machine.health == .rejected)

        #expect(isSignInNow(machine.credentialsChanged(at: t0 + 600)))
        #expect(machine.health == .signingIn)
    }

    @Test func signInNowOverridesRejected() {
        var machine = SignInMachine(hasCredentials: true)
        let attempt = started(machine.signInNow(at: t0))
        _ = machine.result(.rejected(httpCode: 403), attempt: attempt, at: t0)

        #expect(isSignInNow(machine.signInNow(at: t0 + 60)))
        #expect(machine.health == .signingIn)
    }

    // MARK: Hourly cap

    @Test func capFivePerHour() {
        var machine = SignInMachine(hasCredentials: true)
        _ = machine.result(signedIn, attempt: started(machine.signInNow(at: t0)), at: t0)
        for minute in [10, 20, 30, 40] {
            let at = t0 + Double(minute * 60)
            _ = machine.result(signedIn, attempt: started(machine.lapse(host: .map, at: at)), at: at)
        }
        _ = machine.drainPending()

        // The 6th sign-in inside the hour waits until the first one is an hour old.
        #expect(machine.lapse(host: .map, at: t0 + 3000) == .signInAt(t0 + 3600))
        #expect(machine.health == .capped)
        #expect(machine.drainPending() == [
            .logout(host: .map, sessionAge: 600), .error("Sign-in paused — 5 sign-ins in the last hour"),
        ])

        // "Sign in now" is still held to the cap.
        #expect(machine.signInNow(at: t0 + 3100) == .signInAt(t0 + 3600))
        #expect(machine.health == .capped)
        // An early timer is re-armed, not obeyed.
        #expect(machine.scheduledSignInDue(at: t0 + 3500) == .signInAt(t0 + 3600))

        // The capped sign-in runs at first+3600 (the window is half-open) and counts toward the next hour.
        let attempt = started(machine.scheduledSignInDue(at: t0 + 3600))
        _ = machine.result(signedIn, attempt: attempt, at: t0 + 3600)
        #expect(machine.health == .signedIn)
        #expect(machine.lapse(host: .map, at: t0 + 3700) == .signInAt(t0 + 600 + 3600))
    }

    @Test func capOverridesRetryLadder() {
        var machine = SignInMachine(hasCredentials: true)
        _ = machine.result(signedIn, attempt: started(machine.signInNow(at: t0)), at: t0)
        for second in [60, 120, 180] {
            let at = t0 + Double(second)
            _ = machine.result(signedIn, attempt: started(machine.lapse(host: .map, at: at)), at: at)
        }
        let fifth = started(machine.lapse(host: .map, at: t0 + 240))

        // The ladder says +20 s, but that would be a 6th sign-in inside the hour.
        #expect(machine.result(timedOut, attempt: fifth, at: t0 + 240) == .signInAt(t0 + 3600))
        #expect(machine.health == .capped)
    }

    @Test func attemptsCountAtTheirRealStartTime() {
        var machine = SignInMachine(hasCredentials: true)
        let a1 = started(machine.signInNow(at: t0))
        #expect(machine.result(timedOut, attempt: a1, at: t0) == .signInAt(t0 + 20))
        // The runtime was busy: the retry really starts 10 minutes late.
        let a2 = started(machine.scheduledSignInDue(at: t0 + 620))
        _ = machine.result(signedIn, attempt: a2, at: t0 + 620)
        for minute in [11, 12, 13] {
            let at = t0 + Double(minute * 60)
            _ = machine.result(signedIn, attempt: started(machine.lapse(host: .map, at: at)), at: at)
        }
        // Five starts: t0, t0+620, +660, +720, +780. One hour after the first, one is free again.
        #expect(machine.lapse(host: .map, at: t0 + 3000) == .signInAt(t0 + 3600))
        let sixth = started(machine.scheduledSignInDue(at: t0 + 3600))
        _ = machine.result(signedIn, attempt: sixth, at: t0 + 3600)
        // The next one waits for the retry's real start (t0+620) to leave the hour, not its schedule (t0+20).
        #expect(machine.lapse(host: .map, at: t0 + 3700) == .signInAt(t0 + 620 + 3600))
    }

    @Test func capHoldsWhenTheClockStepsBack() {
        var machine = SignInMachine(hasCredentials: true)
        _ = machine.result(signedIn, attempt: started(machine.signInNow(at: t0)), at: t0)
        for minute in [10, 20, 30, 40] {
            let at = t0 + Double(minute * 60)
            _ = machine.result(signedIn, attempt: started(machine.lapse(host: .map, at: at)), at: at)
        }

        // The clock steps back 2 h (say, a boot before NTP sync): the five sign-ins are re-stamped
        // at the step and still count for a full hour of the new clock.
        let back = t0 + 2400 - 7200
        #expect(machine.lapse(host: .map, at: back) == .signInAt(back + 3600))
        #expect(machine.health == .capped)
        #expect(machine.signInNow(at: back + 60) == .signInAt(back + 3600))
        #expect(machine.resume(at: back + 120) == .signInAt(back + 3600))
    }

    /// Five failed sign-ins while the clock is a year ahead, then capped "until a year from now".
    private func cappedAYearAhead() -> (machine: SignInMachine, ahead: Date) {
        let ahead = t0 + 365 * 86400
        var machine = SignInMachine(hasCredentials: true)
        var action = machine.signInNow(at: ahead)
        var now = ahead
        while let attempt = action.attempt {
            let next = machine.result(.failed(reason: "ChargePoint unreachable (URLError -1202)"), attempt: attempt, at: now)
            guard machine.health != .capped, let due = next.scheduledFor else { break }
            now = due
            action = machine.scheduledSignInDue(at: due)
        }
        #expect(machine.health == .capped)
        #expect(machine.nextSignInAt == ahead + 3600)
        return (machine, ahead)
    }

    @Test func aForwardClockJumpCannotWedgeTheOwnersSignIn() {
        var (machine, ahead) = cappedAYearAhead()

        // NTP corrects the clock back to t0+1500: the cap frees up within an hour of real time.
        let corrected = t0 + 1500
        let action = machine.signInNow(at: corrected)
        #expect(action == .signInAt(corrected + 3600))
        #expect(action != .signInAt(ahead + 3600))
    }

    @Test func aForwardClockJumpCannotWedgeTheWaitingRetry() {
        var (machine, _) = cappedAYearAhead()
        let corrected = t0 + 1500

        #expect(machine.resume(at: corrected) == .signInAt(corrected + 3600))
        #expect(machine.nextSignInAt == corrected + 3600)
        #expect(isSignInNow(machine.scheduledSignInDue(at: corrected + 3600)))
    }

    @Test func sessionAgeAfterAForwardJumpCountsFromTheCorrection() {
        var machine = signedInMachine(at: t0 + 365 * 86400)

        #expect(machine.lapse(host: .account, at: t0) == .signInWhenAccountNeeded)
        _ = isSignInNow(machine.lapse(host: .map, at: t0 + 600))
        #expect(machine.drainPending() == [
            .logout(host: .account, sessionAge: 0), .logout(host: .map, sessionAge: 600),
        ])
    }

    // MARK: Scheduling contract

    @Test func noneKeepsTheWaitingSignInAndItsTimerStillWorks() {
        var machine = SignInMachine(hasCredentials: true)
        let a1 = started(machine.signInNow(at: t0))
        #expect(machine.result(timedOut, attempt: a1, at: t0) == .signInAt(t0 + 20))

        // `.none` means "keep the timer you have".
        #expect(machine.lapse(host: .map, at: t0 + 5) == .none)
        #expect(machine.nextSignInAt == t0 + 20)
        #expect(isSignInNow(machine.scheduledSignInDue(at: t0 + 20)))
    }

    @Test func anObsoleteTimerIsHarmless() {
        var machine = SignInMachine(hasCredentials: true)
        let a1 = started(machine.signInNow(at: t0))
        _ = machine.result(timedOut, attempt: a1, at: t0)
        // The owner presses "Sign in now" before the +20 s retry; the old timer still fires.
        let a2 = started(machine.signInNow(at: t0 + 10))
        #expect(machine.scheduledSignInDue(at: t0 + 20) == .none)
        _ = machine.result(signedIn, attempt: a2, at: t0 + 21)
        #expect(machine.scheduledSignInDue(at: t0 + 30) == .none)
    }

    @Test func signInNowWhileOneIsRunningIsIgnoredUntilItGoesStale() {
        var machine = SignInMachine(hasCredentials: true)
        let first = started(machine.signInNow(at: t0))
        #expect(machine.signInNow(at: t0 + 5) == .none)
        #expect(machine.lapse(host: .map, at: t0 + 6) == .none)
        // No result within the attempt timeout: the attempt is treated as lost.
        let second = started(machine.signInNow(at: t0 + 61))
        #expect(second != first)
        #expect(machine.result(signedIn, attempt: first, at: t0 + 62) == .discardResult)
    }

    @Test func aLapseAfterALostResultSignsInAgain() {
        var machine = SignInMachine(hasCredentials: true)
        _ = started(machine.signInNow(at: t0))
        #expect(machine.lapse(host: .map, at: t0 + 59) == .none)
        #expect(isSignInNow(machine.lapse(host: .map, at: t0 + 60)))
    }

    @Test func aClockStepBackLosesTheRunningAttempt() {
        var machine = SignInMachine(hasCredentials: true)
        let first = started(machine.signInNow(at: t0))

        // The clock steps back 1 h while the sign-in runs: it can no longer time out, so it is lost.
        let second = started(machine.signInNow(at: t0 - 3600))
        #expect(second != first)
        #expect(machine.result(signedIn, attempt: first, at: t0 - 3599) == .discardResult)
    }

    @Test func aTinyClockStepKeepsTheRunningAttempt() {
        var machine = SignInMachine(hasCredentials: true)
        let attempt = started(machine.signInNow(at: t0))

        // A few milliseconds (or seconds) back is jitter, not a lost sign-in: no duplicate.
        #expect(machine.lapse(host: .map, at: t0 - 0.004) == .none)
        #expect(machine.signInNow(at: t0 - 4) == .none)
        #expect(machine.result(signedIn, attempt: attempt, at: t0 - 3) == .none)
        #expect(machine.health == .signedIn)
    }

    @Test func aTinyClockStepStillLetsTheAttemptTimeOut() {
        var machine = SignInMachine(hasCredentials: true)
        _ = started(machine.signInNow(at: t0))
        #expect(machine.lapse(host: .map, at: t0 - 4) == .none)

        // The running start is pulled back to t0-4, so the 60 s timeout counts on the new clock.
        #expect(isSignInNow(machine.signInNow(at: t0 + 56.5)))
    }

    @Test func resumeDrivesASignInAfterALostRetry() {
        var machine = SignInMachine(hasCredentials: true)
        let a1 = started(machine.signInNow(at: t0))
        _ = machine.result(timedOut, attempt: a1, at: t0)
        _ = started(machine.scheduledSignInDue(at: t0 + 20))
        // The retry's result is lost; a stray timer finds it lost and nothing waits.
        #expect(machine.scheduledSignInDue(at: t0 + 100) == .none)
        #expect(machine.health == .retrying)

        #expect(isSignInNow(machine.resume(at: t0 + 200)))
    }

    @Test func resumeWhileSignedInDoesNothing() {
        var machine = signedInMachine(at: t0)
        #expect(machine.resume(at: t0 + 60) == .none)
    }

    @Test func signInNowOverridesAWaitingRetry() {
        var machine = SignInMachine(hasCredentials: true)
        let a1 = started(machine.signInNow(at: t0))
        _ = machine.result(timedOut, attempt: a1, at: t0)
        let a2 = started(machine.scheduledSignInDue(at: t0 + 20))
        _ = machine.result(timedOut, attempt: a2, at: t0 + 20)
        #expect(machine.nextSignInAt == t0 + 110)

        let a3 = started(machine.signInNow(at: t0 + 60))
        #expect(machine.health == .signingIn)
        #expect(machine.nextSignInAt == nil)
        // The owner's override restarts the ladder.
        #expect(machine.result(timedOut, attempt: a3, at: t0 + 60) == .signInAt(t0 + 80))
    }

    // MARK: Stale results

    @Test func aLateRejectionAfterASuccessIsDiscarded() {
        var machine = SignInMachine(hasCredentials: true)
        let old = started(machine.signInNow(at: t0))
        let new = started(machine.credentialsChanged(at: t0 + 5))
        _ = machine.result(signedIn, attempt: new, at: t0 + 6)
        _ = machine.drainPending()

        #expect(machine.result(.rejected(httpCode: 401), attempt: old, at: t0 + 8) == .discardResult)
        #expect(machine.health == .signedIn)
        #expect(machine.sessionStartedAt == t0 + 6)
        #expect(machine.drainPending().isEmpty)
    }

    @Test func aLateFailureNeitherSchedulesNorClearsTheSchedule() {
        var machine = SignInMachine(hasCredentials: true)
        let old = started(machine.signInNow(at: t0))
        let new = started(machine.credentialsChanged(at: t0 + 5))
        #expect(machine.result(timedOut, attempt: new, at: t0 + 6) == .signInAt(t0 + 26))

        #expect(machine.result(timedOut, attempt: old, at: t0 + 7) == .discardResult)
        #expect(machine.nextSignInAt == t0 + 26)
        // The ladder did not move: the next failure is still the 2nd (+90 s).
        let retry = started(machine.scheduledSignInDue(at: t0 + 26))
        #expect(machine.result(timedOut, attempt: retry, at: t0 + 26) == .signInAt(t0 + 116))
    }

    @Test func aSuccessAfterForgetIsDiscarded() {
        var machine = SignInMachine(hasCredentials: true)
        let attempt = started(machine.signInNow(at: t0))
        #expect(machine.credentialsForgotten(at: t0 + 1) == .none)

        #expect(machine.result(signedIn, attempt: attempt, at: t0 + 2) == .discardResult)
        #expect(machine.health == .noCredentials)
        #expect(machine.sessionStartedAt == nil)
        #expect(machine.drainPending().isEmpty)
    }

    // MARK: Credentials

    @Test func forgottenCredentialsStopEverything() {
        var machine = signedInMachine(at: t0)
        #expect(machine.credentialsForgotten(at: t0 + 10) == .none)
        #expect(machine.health == .noCredentials)
        #expect(machine.lapse(host: .map, at: t0 + 20) == .none)
        #expect(machine.signInNow(at: t0 + 30) == .none)
        #expect(machine.accountCallDue(at: t0 + 35) == .none)
        #expect(isSignInNow(machine.credentialsChanged(at: t0 + 40)))
        #expect(machine.health == .signingIn)
    }

    @Test func noCredentialsAtStart() {
        var machine = SignInMachine(hasCredentials: false)
        #expect(machine.health == .noCredentials)
        #expect(machine.signInNow(at: t0) == .none)
        #expect(machine.lapse(host: .map, at: t0) == .none)
        #expect(machine.resume(at: t0) == .none)
    }

    // MARK: Persistence and restarts

    @Test func firstBootResumeSignsIn() {
        var machine = SignInMachine(hasCredentials: true)
        #expect(isSignInNow(machine.resume(at: t0)))
    }

    @Test func resumeReArmsAWaitingRetry() throws {
        var machine = SignInMachine(hasCredentials: true)
        _ = machine.result(timedOut, attempt: started(machine.signInNow(at: t0)), at: t0)
        var restored = try persisted(machine)

        #expect(restored.resume(at: t0 + 5) == .signInAt(t0 + 20))
        #expect(isSignInNow(restored.resume(at: t0 + 25)))
    }

    @Test func crashLoopMidSignInIsCountedAndCapped() throws {
        var machine = SignInMachine(hasCredentials: true)
        var action = machine.signInNow(at: t0)
        var now = t0
        var starts: [Date] = []
        // Each sign-in crashes the brain before its result: persist, restart, resume.
        while action.attempt != nil, starts.count < 10 {
            starts.append(now)
            machine = try persisted(machine)
            action = machine.resume(at: now + 1)
            guard machine.health != .capped, let due = action.scheduledFor else { break }
            now = due
            action = machine.scheduledSignInDue(at: due)
        }

        #expect(starts == [t0, t0 + 21, t0 + 112, t0 + 713, t0 + 1314])
        #expect(action == .signInAt(t0 + 3600))
        #expect(machine.health == .capped)
        #expect(machine.drainPending().contains(.login(ok: false, reason: "interrupted by a restart")))
    }

    @Test func pendingEventsAreNotPersisted() throws {
        var machine = signedInMachine(at: t0)
        _ = machine.lapse(host: .map, at: t0 + 60)
        #expect(!machine.pending.isEmpty)

        #expect(try persisted(machine).pending.isEmpty)
    }

    @Test func codableRoundTripKeepsTheMachine() throws {
        var machine = SignInMachine(hasCredentials: true)
        _ = machine.result(timedOut, attempt: started(machine.signInNow(at: t0)), at: t0)
        _ = machine.drainPending()

        var restored = try persisted(machine)
        #expect(restored == machine)
        let retry = started(restored.scheduledSignInDue(at: t0 + 20))
        #expect(restored.result(timedOut, attempt: retry, at: t0 + 20) == .signInAt(t0 + 110))
    }

    // MARK: Secrets and events

    @Test func noSecretInStateOrEvents() throws {
        var machine = SignInMachine(hasCredentials: true)
        _ = machine.result(signedIn, attempt: started(machine.signInNow(at: t0)), at: t0)
        _ = machine.lapse(host: .map, at: t0 + 60)

        let state = String(decoding: try JSONEncoder().encode(machine), as: UTF8.self)
        let events = String(decoding: try JSONEncoder().encode(machine.pending), as: UTF8.self)
        for text in [state, events, "\(machine)", String(reflecting: machine)] {
            #expect(!text.contains("SECRET"))
        }
    }

    @Test func brainEventsRoundTrip() throws {
        let id = UUID()
        let events: [BrainEvent] = [
            .login(ok: false, reason: "timed out"), .logout(host: .account, sessionAge: 12),
            .call(host: .map, name: "user_status", code: 200, ms: 85),
            .requestReceived(id: id, source: "dashboard", command: "signIn"),
            .requestStep(id: id, label: "sign in", detail: nil, tone: "ok"),
            .requestFinished(id: id, outcome: "finished", note: ""), .error("boom"),
        ]
        let decoded = try JSONDecoder().decode([BrainEvent].self, from: JSONEncoder().encode(events))
        #expect(decoded == events)
    }
}
