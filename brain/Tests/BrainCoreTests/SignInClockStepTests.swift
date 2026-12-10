import Foundation
import Testing
@testable import BrainCore

private let capWindow = SignInPolicy.capWindow
/// Two hours behind, just after the fifth of `fiveSignInsInFortyMinutes`.
private let stepBack = t0 + 2400 - 7200

/// Five sign-ins at t0, +10, +20, +30 and +40 minutes on a true clock, each one signed in.
private func fiveSignInsInFortyMinutes() -> SignInMachine {
    var machine = SignInMachine(hasCredentials: true)
    _ = machine.result(signedIn, attempt: started(machine.signInNow(at: t0)), at: t0)
    for minute in [10, 20, 30, 40] {
        let at = t0 + Double(minute * 60)
        _ = machine.result(signedIn, attempt: started(machine.lapse(host: .map, at: at)), at: at)
    }
    _ = machine.drainPending()
    return machine
}

/// Five failed sign-ins (real t0, +20, +110, +710, +1310) while the clock runs `offset` ahead,
/// then capped until an hour after the first on that clock.
private func cappedWithClockAhead(by offset: TimeInterval) -> (machine: SignInMachine, ahead: Date) {
    let ahead = t0 + offset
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

private func cappedAYearAhead() -> (machine: SignInMachine, ahead: Date) {
    cappedWithClockAhead(by: 365 * 86400)
}

/// The state layout HEAD 64b0bc8 wrote: each counted sign-in a plain `Date`.
private struct StateFrom64b0bc8: Encodable {
    let health: SignInHealth
    let sessionStartedAt: Date?
    let attempts: [Date]
    let failuresInARow: Int
    let accountLapsed: Bool
    let lastAttemptID: Int
}

@Suite struct SignInClockStepTests {
    // MARK: Backward steps

    @Test func capHoldsWhenTheClockStepsBack() {
        var machine = fiveSignInsInFortyMinutes()

        // The clock steps back 2 h (say, a boot before NTP sync): the clamped stamps are pulled
        // down to the step and still count for a full hour of the new clock.
        #expect(machine.lapse(host: .map, at: stepBack) == .signInAt(stepBack + 3600))
        #expect(machine.health == .capped)
        #expect(machine.signInNow(at: stepBack + 60) == .signInAt(stepBack + 3600))
        #expect(machine.resume(at: stepBack + 120) == .signInAt(stepBack + 3600))
    }

    @Test func capHoldsWhenAStepBackIsCorrectedForward() throws {
        // A reboot before NTP: the clock reads 2 h behind and the brain resumes.
        var machine = try persisted(fiveSignInsInFortyMinutes())
        #expect(machine.resume(at: stepBack) == .none)
        machine = try persisted(machine)

        // NTP steps the clock forward to real time, 41 minutes after the first sign-in: the five
        // real sign-ins still count, through their raw stamps.
        #expect(machine.lapse(host: .map, at: t0 + 2460) == .signInAt(t0 + 3600))
        #expect(machine.health == .capped)
        #expect(machine.signInNow(at: t0 + 2470) == .signInAt(t0 + 3600))

        // From then on the hour rolls on as if the clock had never stepped.
        let sixth = started(machine.scheduledSignInDue(at: t0 + 3600))
        _ = machine.result(signedIn, attempt: sixth, at: t0 + 3600)
        #expect(machine.lapse(host: .map, at: t0 + 3700) == .signInAt(t0 + 4200))
    }

    @Test func capHoldsWhenACappedWaitSpansTheCorrection() {
        var machine = fiveSignInsInFortyMinutes()
        // A 401 while the clock is 2 h behind: the clamped stamps hold the cap on that clock.
        #expect(machine.lapse(host: .map, at: stepBack) == .signInAt(stepBack + 3600))

        // NTP steps forward, and the wall-clock timer for stepBack+3600 fires at once.
        #expect(machine.scheduledSignInDue(at: t0 + 2460) == .signInAt(t0 + 3600))
        #expect(machine.nextSignInAt == t0 + 3600)
        #expect(machine.health == .capped)
        #expect(isSignInNow(machine.scheduledSignInDue(at: t0 + 3600)))
    }

    @Test func repeatedStepBackCyclesNeverFreeASlotInTheRealHour() {
        var machine = fiveSignInsInFortyMinutes()

        // Three times inside the real hour the clock drops 2 h behind and is then corrected.
        let firstBehind = t0 + 2500 - 7200
        for real in [t0 + 2500, t0 + 2800, t0 + 3100] {
            #expect(machine.signInNow(at: real - 7200) == .signInAt(firstBehind + 3600))
            #expect(machine.signInNow(at: real + 100) == .signInAt(t0 + 3600))
        }
        #expect(machine.health == .capped)
        #expect(isSignInNow(machine.scheduledSignInDue(at: t0 + 3600)))
    }

    /// The residual risk the "wait for NTP" rule closes, and the bound's k + 1 factor: sign-ins
    /// made on a clock that is behind are forgotten when it steps forward.
    @Test func aForwardStepForgetsSignInsMadeBehindIt() {
        var machine = SignInMachine(hasCredentials: true)
        var realStarts: [Date] = []
        for minute in [0, 10, 20, 30, 40] {
            let real = t0 + Double(minute * 60)
            let attempt = started(machine.signInNow(at: real - 7200))
            _ = machine.result(signedIn, attempt: attempt, at: real - 7200)
            realStarts.append(real)
        }
        #expect(machine.signInNow(at: t0 + 2460 - 7200) == .signInAt(t0 - 7200 + 3600))

        // One forward step (k = 1): at most 5 x (k + 1) sign-ins in this real hour.
        for minute in [42, 44, 46, 48, 50] {
            let real = t0 + Double(minute * 60)
            let attempt = started(machine.signInNow(at: real))
            _ = machine.result(signedIn, attempt: attempt, at: real)
            realStarts.append(real)
        }
        #expect(realStarts.count == 2 * SignInPolicy.hourlyCap)
        #expect(realStarts[realStarts.count - 1].timeIntervalSince(realStarts[0]) < capWindow)
        #expect(machine.signInNow(at: t0 + 3060) == .signInAt(t0 + 42 * 60 + 3600))
    }

    // MARK: Forward jumps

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

    @Test func aForwardJumpLeavesNoGhostWhenTheClockReachesIt() {
        var (machine, ahead) = cappedAYearAhead()
        let corrected = t0 + 1500
        #expect(machine.signInNow(at: corrected) == .signInAt(corrected + 3600))
        let attempt = started(machine.scheduledSignInDue(at: corrected + 3600))
        _ = machine.result(signedIn, attempt: attempt, at: corrected + 3600)

        // A year on the clock reaches the jump's raw stamps. The timer entry above forgot them
        // (neither stamp counted there), so they cannot cap the machine again.
        #expect(isSignInNow(machine.lapse(host: .map, at: ahead + 1400)))
    }

    /// A jump of under an hour, corrected back, gives the same readings as five real sign-ins
    /// at t0+1800... followed by a step back to t0+1400 and its correction. The cap must hold
    /// in that case, so here the owner waits until the raw stamps are an hour old: 4000 s after
    /// the correction, within the documented 2 x capWindow.
    @Test func aForwardJumpUnderAnHourHoldsTheCapUntilItsRawStampsAgeOut() {
        var (machine, ahead) = cappedWithClockAhead(by: 1800)
        let corrected = t0 + 1400

        #expect(machine.signInNow(at: corrected) == .signInAt(ahead + 3600))
        #expect(ahead + 3600 < corrected + 2 * capWindow)
        #expect(isSignInNow(machine.scheduledSignInDue(at: ahead + 3600)))
    }

    @Test func sessionAgeAfterAForwardJumpCountsFromTheCorrection() {
        var machine = signedInMachine(at: t0 + 365 * 86400)

        #expect(machine.lapse(host: .account, at: t0) == .signInWhenAccountNeeded)
        _ = isSignInNow(machine.lapse(host: .map, at: t0 + 600))
        #expect(machine.drainPending() == [
            .logout(host: .account, sessionAge: 0), .logout(host: .map, sessionAge: 600),
        ])
    }

    // MARK: The running sign-in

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

    // MARK: Persistence

    @Test func aStateFromBeforeTheTwoStampsStillCounts() throws {
        let old = StateFrom64b0bc8(health: .signedIn, sessionStartedAt: t0 + 2400,
                                   attempts: (0...4).map { t0 + Double($0 * 600) },
                                   failuresInARow: 0, accountLapsed: false, lastAttemptID: 5)
        var machine = try JSONDecoder().decode(SignInMachine.self, from: JSONEncoder().encode(old))

        // Each old stamp became both stamps.
        #expect(machine == fiveSignInsInFortyMinutes())
        #expect(machine.resume(at: stepBack) == .none)
        #expect(machine.lapse(host: .map, at: t0 + 2460) == .signInAt(t0 + 3600))
    }

    // MARK: Property: the documented bound

    /// Drives the machine like the runtime would on a clock that steps back, forward and back to
    /// true at random, then settles. Checks the cap bound on every sign-in and, two capWindows
    /// (plus two ticks) after the clock settles, that the machine is an exact rolling-hour cap.
    @Test(arguments: 1...6 as ClosedRange<UInt64>)
    func theCapBoundHoldsUnderRandomClockSteps(seed: UInt64) throws {
        var run = ClockStepRun(rng: SeededGenerator(state: seed))
        for _ in 0..<4000 { try run.tick(stepping: true) }
        run.settle()
        let settledAt = run.real
        // No DataDome block once settled: the liveness below is the cap's (the holds have their
        // own suite, `SignInBlockHoldTests`). The last hold ends within its 4 h of the settle.
        run.blocking = false
        for _ in 0..<2000 { try run.tick(stepping: false) }

        // Cap: a sixth sign-in starts only when real time plus forward steps since the
        // fifth-latest one reach capWindow.
        for j in SignInPolicy.hourlyCap..<run.starts.count {
            let i = j - SignInPolicy.hourlyCap
            let elapsed = run.starts[j].real.timeIntervalSince(run.starts[i].real)
            let forward = run.starts[j].forward - run.starts[i].forward
            #expect(elapsed + forward >= capWindow, "seed \(seed): sign-ins \(i) and \(j)")
        }
        #expect(run.starts.count > 200)
        #expect(run.ownerPresses.filter { $0.action.scheduledFor != nil }.count > 50)

        // Liveness after the clock settles.
        // (`.none` means a sign-in is running, which the press leaves alone.)
        var refusalsChecked = 0
        let lastHoldOver = settledAt + (SignInPolicy.blockHolds.max() ?? 0)
        let live = max(settledAt + 2 * capWindow, lastHoldOver) + 1200
        for press in run.ownerPresses where press.real >= live && press.action != .none {
            let recent = run.starts[..<press.startsBefore].map(\.real)
                .filter { $0 > press.real - capWindow && $0 <= press.real }
            if recent.count >= SignInPolicy.hourlyCap {
                let release = recent[recent.count - SignInPolicy.hourlyCap] + capWindow
                #expect(press.action == .signInAt(release), "seed \(seed) at \(press.real)")
                refusalsChecked += 1
            } else {
                #expect(press.action.scheduledFor == nil, "seed \(seed) at \(press.real)")
            }
        }
        #expect(refusalsChecked > 10)
    }
}

/// SplitMix64: a seeded generator, so the property runs the same on every platform.
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}

/// A runtime that follows the contract (one timer, persist and resume on restart) on a wall
/// clock that steps. Every tick makes at least one call into the machine.
private struct ClockStepRun {
    var machine = SignInMachine(hasCredentials: true)
    var rng: SeededGenerator
    var real = t0
    var offset: TimeInterval = 0
    /// Total forward clock steps so far.
    var forward: TimeInterval = 0
    var timer: Date?
    var running: SignInAttemptID?
    /// Every sign-in: its real start and the forward steps before it.
    var starts: [(real: Date, forward: TimeInterval)] = []
    var ownerPresses: [(real: Date, action: SignInAction, startsBefore: Int)] = []
    /// Whether a sign-in may be blocked by DataDome.
    var blocking = true

    init(rng: SeededGenerator) { self.rng = rng }

    var reading: Date { real + offset }

    mutating func tick(stepping: Bool) throws {
        real += Double.random(in: 1...600, using: &rng)
        if stepping, Double.random(in: 0..<1, using: &rng) < 0.04 { stepClock() }
        if let due = timer, reading >= due {
            timer = nil
            apply(machine.scheduledSignInDue(at: reading))
        }
        if let attempt = running, Bool.random(using: &rng) { deliverResult(of: attempt) }
        try callAnEntry()
    }

    mutating func settle() { setOffset(0) }

    private mutating func stepClock() {
        let size = Double.random(in: 1...(4 * 3600), using: &rng)
        switch Int.random(in: 0..<3, using: &rng) {
        case 0: setOffset(offset - size)
        case 1: setOffset(offset + size)
        default: setOffset(0)
        }
    }

    private mutating func setOffset(_ newOffset: TimeInterval) {
        forward += max(0, newOffset - offset)
        offset = newOffset
    }

    private mutating func deliverResult(of attempt: SignInAttemptID) {
        let results: [CpSignInResult] = blocking ? [signedIn, signedIn, timedOut, .blocked] : [signedIn, signedIn, timedOut]
        running = nil
        apply(machine.result(results.randomElement(using: &rng)!, attempt: attempt, at: reading))
    }

    private mutating func callAnEntry() throws {
        switch Int.random(in: 0..<20, using: &rng) {
        case 0..<6:
            let startsBefore = starts.count
            let action = machine.signInNow(at: reading)
            ownerPresses.append((real, action, startsBefore))
            apply(action)
        case 6..<11: apply(machine.lapse(host: .map, at: reading))
        case 11..<13: apply(machine.lapse(host: .account, at: reading))
        case 13..<15: apply(machine.accountCallDue(at: reading))
        case 15..<19:
            // A restart: the in-flight sign-in and the timer are gone; the state file is not.
            machine = try persisted(machine)
            running = nil
            timer = nil
            apply(machine.resume(at: reading))
        default: apply(machine.credentialsChanged(at: reading))
        }
    }

    private mutating func apply(_ action: SignInAction) {
        if let attempt = action.attempt {
            running = attempt
            starts.append((real, forward))
        }
        if let due = action.scheduledFor { timer = due }
    }
}
