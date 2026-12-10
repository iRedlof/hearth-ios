import Foundation
import Testing
@testable import BrainCore

/// The DataDome hold (incident 2026-12-10, brain 0.2.13): after a sign-in blocked by DataDome,
/// password sign-ins wait 1 h, then 2 h, then 4 h (the cap), instead of the 20 s / 90 s / 10 min
/// ladder that would keep knocking on a block.
@Suite struct SignInBlockHoldTests {
    private static let hour: TimeInterval = 3600

    /// A machine whose sign-in at `at` was blocked, with its events drained.
    private func blockedMachine(at: Date) -> SignInMachine {
        var machine = SignInMachine(hasCredentials: true)
        _ = machine.result(.blocked, attempt: started(machine.signInNow(at: at)), at: at)
        _ = machine.drainPending()
        return machine
    }

    @Test func aBlockHoldsSignInsForAnHourThenTwoThenFour() {
        var machine = SignInMachine(hasCredentials: true)
        let a1 = started(machine.signInNow(at: t0))

        #expect(machine.result(.blocked, attempt: a1, at: t0) == .signInAt(t0 + Self.hour))
        #expect(machine.health == .blocked)
        #expect(machine.heldUntil(at: t0 + 60) == t0 + Self.hour)
        #expect(machine.nextSignInAt == t0 + Self.hour)

        // Nothing starts a sign-in during the hold: not the timer, a lapse or an account call.
        #expect(machine.scheduledSignInDue(at: t0 + 20) == .signInAt(t0 + Self.hour))
        #expect(machine.lapse(host: .map, at: t0 + 90) == .none)
        #expect(machine.accountCallDue(at: t0 + 600) == .none)

        // Each block in a row doubles the hold, up to 4 h.
        var at = t0 + Self.hour
        for hours in [2.0, 4, 4] {
            let attempt = started(machine.scheduledSignInDue(at: at))
            let next = machine.result(.blocked, attempt: attempt, at: at)
            #expect(next.scheduledFor == at + hours * Self.hour, "hold of \(hours) h")
            #expect(machine.heldUntil(at: at) == at + hours * Self.hour)
            at += hours * Self.hour
        }
        #expect(machine.heldUntil(at: at) == nil, "over once its end is reached")
    }

    @Test func aHoldIsRecordedOnceInPlainWords() {
        var machine = SignInMachine(hasCredentials: true)
        _ = machine.result(.blocked, attempt: started(machine.signInNow(at: t0)), at: t0)

        #expect(machine.drainPending() == [
            .login(ok: false, reason: SignInPolicy.blockedReason),
            .error("Sign-in held for 1 h — DataDome blocked the sign-in"),
        ])
    }

    @Test func aSuccessfulSignInResetsTheHold() {
        var machine = blockedMachine(at: t0)
        let t1 = t0 + Self.hour
        _ = machine.result(.blocked, attempt: started(machine.scheduledSignInDue(at: t1)), at: t1)
        let t2 = t1 + 2 * Self.hour
        #expect(machine.result(signedIn, attempt: started(machine.scheduledSignInDue(at: t2)), at: t2) == .none)
        #expect(machine.heldUntil(at: t2) == nil)
        #expect(machine.health == .signedIn)

        // The next block starts again at one hour.
        let t3 = t2 + 600
        let attempt = started(machine.lapse(host: .map, at: t3))
        #expect(machine.result(.blocked, attempt: attempt, at: t3) == .signInAt(t3 + Self.hour))
    }

    @Test func theHoldSurvivesARestart() throws {
        var machine = try persisted(blockedMachine(at: t0))

        #expect(machine.resume(at: t0 + 600) == .signInAt(t0 + Self.hour))
        #expect(machine.health == .blocked)
        #expect(machine.heldUntil(at: t0 + 600) == t0 + Self.hour)
        #expect(isSignInNow(machine.scheduledSignInDue(at: t0 + Self.hour)))
    }

    /// A sign-in that was running when the brain stopped during a hold (the owner's override)
    /// waits for the hold's end, not for 20 s.
    @Test func anInterruptedOverrideWaitsForTheHoldsEnd() throws {
        var machine = blockedMachine(at: t0)
        _ = started(machine.signInNow(at: t0 + 1800))

        var after = try persisted(machine)
        #expect(after.resume(at: t0 + 1830) == .signInAt(t0 + Self.hour))
        #expect(after.health == .blocked)
    }

    // MARK: The owner's "Sign in now"

    @Test func signInNowIsRefusedWithTheTimeUntilTheHoldIsHalfOver() {
        var machine = blockedMachine(at: t0)

        #expect(machine.signInNow(at: t0 + 60) == .signInAt(t0 + Self.hour))
        #expect(machine.signInNow(at: t0 + 1799) == .signInAt(t0 + Self.hour))
        #expect(machine.ownerOverrideFrom(at: t0 + 60) == t0 + 1800)
        #expect(machine.health == .blocked)
        #expect(machine.nextSignInAt == t0 + Self.hour, "the waiting sign-in is kept")
    }

    @Test func signInNowOverridesOneAttemptOnceTheHoldIsHalfOver() {
        var machine = blockedMachine(at: t0)

        let attempt = started(machine.signInNow(at: t0 + 1800))
        // It fails (not a block): the next try is the hold's end, not 20 s on the ladder.
        #expect(machine.result(timedOut, attempt: attempt, at: t0 + 1805) == .signInAt(t0 + Self.hour))
        #expect(machine.health == .blocked)

        // ONE attempt only: a second press answers with the time.
        #expect(machine.signInNow(at: t0 + 2000) == .signInAt(t0 + Self.hour))
        #expect(machine.ownerOverrideFrom(at: t0 + 2000) == nil)
    }

    @Test func anOverrideThatIsBlockedAgainDoublesTheHold() {
        var machine = blockedMachine(at: t0)
        let attempt = started(machine.signInNow(at: t0 + 2400))

        #expect(machine.result(.blocked, attempt: attempt, at: t0 + 2400) == .signInAt(t0 + 2400 + 2 * Self.hour))
        // A new hold: its own override once half over.
        #expect(machine.signInNow(at: t0 + 2400 + 3599) == .signInAt(t0 + 2400 + 2 * Self.hour))
        #expect(isSignInNow(machine.signInNow(at: t0 + 2400 + 3600)))
    }

    @Test func anOverrideIsStillHeldToTheHourlyCap() {
        // Four sign-ins in the last half hour, then a block: the override would be the sixth.
        var machine = SignInMachine(hasCredentials: true)
        for minute in [0, 5, 10, 15] {
            let at = t0 + Double(minute * 60)
            _ = machine.result(signedIn, attempt: started(machine.lapse(host: .map, at: at)), at: at)
        }
        let blockAt = t0 + 20 * 60
        _ = machine.result(.blocked, attempt: started(machine.lapse(host: .map, at: blockAt)), at: blockAt)
        let half = blockAt + 1800
        #expect(half < t0 + Self.hour, "the cap still counts all five at the half")

        #expect(machine.signInNow(at: half) == .signInAt(blockAt + Self.hour))
        // The refused press did not use the override.
        #expect(machine.ownerOverrideFrom(at: half) == half)
    }

    // MARK: Other entries

    @Test func newCredentialsWaitForTheHold() {
        var machine = blockedMachine(at: t0)

        #expect(machine.credentialsChanged(at: t0 + 60) == .signInAt(t0 + Self.hour))
        #expect(machine.health == .blocked)
    }

    @Test func aClockThatRanAheadCannotStretchTheHold() {
        let ahead = t0 + 365 * 86400
        var machine = blockedMachine(at: ahead)

        // NTP corrects the clock back: the hold ends at most its own length from now.
        let corrected = t0 + 600
        #expect(machine.resume(at: corrected) == .signInAt(corrected + Self.hour))
        #expect(machine.heldUntil(at: corrected) == corrected + Self.hour)
        #expect(machine.ownerOverrideFrom(at: corrected) == corrected + 1800)
    }

    @Test func aStateFileWithoutAHoldReadsAsNoHold() throws {
        let machine = signedInMachine(at: t0)
        var object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(machine)) as? [String: Any])
        object["blockHold"] = nil
        let old = try JSONDecoder().decode(SignInMachine.self, from: JSONSerialization.data(withJSONObject: object))

        #expect(old == machine)
        #expect(old.heldUntil(at: t0) == nil)
    }
}
