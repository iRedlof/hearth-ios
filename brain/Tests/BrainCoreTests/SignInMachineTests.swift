import Foundation
import Testing
@testable import BrainCore

// 2026-12-08T09:00:00-08:00
private let t0 = Date(timeIntervalSince1970: 1_796_749_200)
private let failingAlert = "ChargePoint sign-in is failing — use the ChargePoint app"
private let rejectedAlert = "Sign-in rejected — update the password"
private let fakeSession = "fake-session-SECRET"
private let fakeCookie = "fake-cookie-SECRET"
private let signedIn = CpSignInResult.signedIn(session: fakeSession, userId: 42,
                                               cookies: ["coulomb_sess": fakeCookie, "auth-session": fakeCookie])

/// A machine whose session started at `at`, with its events drained.
private func signedInMachine(at: Date) -> SignInMachine {
    var machine = SignInMachine(hasCredentials: true)
    _ = machine.signInNow(at: at)
    _ = machine.result(signedIn, at: at)
    _ = machine.drainPending()
    return machine
}

@Suite struct SignInMachineTests {
    @Test func startDateIsTheBriefsT0() throws {
        let iso = ISO8601DateFormatter()
        #expect(t0 == iso.date(from: "2026-12-08T09:00:00-08:00"))
    }

    @Test func mapLapseSignsInAtOnce() {
        var machine = signedInMachine(at: t0 - 600)

        #expect(machine.lapse(host: .map, at: t0) == .signInNow)
        #expect(machine.drainPending() == [.logout(host: .map, sessionAge: 600)])
        #expect(machine.health == .signingIn)
        #expect(machine.sessionStartedAt == nil)
        #expect(machine.nextSignInAt == t0)
    }

    @Test func portalLapseSignsInAtOnce() {
        var machine = signedInMachine(at: t0 - 60)

        #expect(machine.lapse(host: .portal, at: t0) == .signInNow)
        #expect(machine.drainPending() == [.logout(host: .portal, sessionAge: 60)])
    }

    @Test func lapseWithUnknownSessionStartHasZeroAge() {
        var machine = SignInMachine(hasCredentials: true)

        #expect(machine.lapse(host: .map, at: t0) == .signInNow)
        #expect(machine.drainPending() == [.logout(host: .map, sessionAge: 0)])
    }

    @Test func accountLapseWaitsUntilNeeded() {
        var machine = signedInMachine(at: t0 - 7200)

        #expect(machine.lapse(host: .account, at: t0) == .signInWhenAccountNeeded)
        #expect(machine.drainPending() == [.logout(host: .account, sessionAge: 7200)])
        #expect(machine.health == .signedIn)
        #expect(machine.nextSignInAt == nil)

        // A second account 401 before the sign-in is the same lapse: no second logout.
        #expect(machine.lapse(host: .account, at: t0 + 30) == .signInWhenAccountNeeded)
        #expect(machine.drainPending().isEmpty)

        // The account call falls due: the runtime asks for the sign-in.
        #expect(machine.signInNow(at: t0 + 300) == .signInNow)
    }

    @Test func failuresRetryAt20And90Seconds() {
        var machine = SignInMachine(hasCredentials: true)
        #expect(machine.signInNow(at: t0) == .signInNow)

        #expect(machine.result(.failed(reason: "timed out"), at: t0) == .signInAt(t0 + 20))
        #expect(machine.health == .retrying)
        let t1 = t0 + 20
        #expect(machine.result(.failed(reason: "rate limited"), at: t1) == .signInAt(t1 + 90))
        let t2 = t1 + 90
        #expect(machine.result(.failed(reason: "timed out"), at: t2) == .alert(failingAlert))
        #expect(machine.nextSignInAt == t2 + 600)
        #expect(machine.health == .retrying)

        // From then on: every 10 minutes, without a second alert.
        let t3 = t2 + 600
        #expect(machine.result(.failed(reason: "timed out"), at: t3) == .signInAt(t3 + 600))
        #expect(machine.drainPending() == [
            .login(ok: false, reason: "timed out"), .login(ok: false, reason: "rate limited"),
            .login(ok: false, reason: "timed out"), .login(ok: false, reason: "timed out"),
        ])
    }

    @Test func rejectedCredentialsStopRetrying() {
        var machine = SignInMachine(hasCredentials: true)
        _ = machine.signInNow(at: t0)

        #expect(machine.result(.rejected(httpCode: 401), at: t0) == .alert(rejectedAlert))
        #expect(machine.health == .rejected)
        #expect(machine.nextSignInAt == nil)
        #expect(machine.drainPending() == [.login(ok: false, reason: "rejected (HTTP 401)")])

        #expect(machine.lapse(host: .map, at: t0 + 60) == .none)
        #expect(machine.lapse(host: .portal, at: t0 + 120) == .none)
        #expect(machine.lapse(host: .account, at: t0 + 180) == .none)
        #expect(machine.drainPending().isEmpty)
        #expect(machine.health == .rejected)

        #expect(machine.credentialsChanged(at: t0 + 600) == .signInNow)
        #expect(machine.health == .signingIn)
    }

    @Test func signInNowOverridesRejected() {
        var machine = SignInMachine(hasCredentials: true)
        _ = machine.signInNow(at: t0)
        _ = machine.result(.rejected(httpCode: 403), at: t0)

        #expect(machine.signInNow(at: t0 + 60) == .signInNow)
        #expect(machine.health == .signingIn)
    }

    @Test func blockedIsItsOwnReason() {
        var machine = SignInMachine(hasCredentials: true)
        _ = machine.signInNow(at: t0)

        #expect(machine.result(.blocked, at: t0) == .signInAt(t0 + 20))
        #expect(machine.health == .blocked)
        let t1 = t0 + 20
        #expect(machine.result(.blocked, at: t1) == .signInAt(t1 + 90))
        let t2 = t1 + 90
        #expect(machine.result(.blocked, at: t2) == .alert(failingAlert))
        #expect(machine.nextSignInAt == t2 + 600)
        #expect(machine.health == .blocked)
        #expect(machine.drainPending().allSatisfy { $0 == .login(ok: false, reason: "blocked by DataDome") })
    }

    @Test func capFivePerHour() {
        var machine = SignInMachine(hasCredentials: true)
        #expect(machine.signInNow(at: t0) == .signInNow)
        _ = machine.result(signedIn, at: t0)
        for minute in [10, 20, 30, 40] {
            let at = t0 + Double(minute * 60)
            #expect(machine.lapse(host: .map, at: at) == .signInNow)
            _ = machine.result(signedIn, at: at)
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

        // The capped sign-in runs at first+3600 and counts toward the next hour.
        _ = machine.result(signedIn, at: t0 + 3600)
        #expect(machine.health == .signedIn)
        #expect(machine.lapse(host: .map, at: t0 + 3700) == .signInAt(t0 + 600 + 3600))
    }

    @Test func capOverridesRetryLadder() {
        var machine = SignInMachine(hasCredentials: true)
        _ = machine.signInNow(at: t0)
        _ = machine.result(signedIn, at: t0)
        for second in [60, 120, 180] {
            _ = machine.lapse(host: .map, at: t0 + Double(second))
            _ = machine.result(signedIn, at: t0 + Double(second))
        }
        #expect(machine.lapse(host: .map, at: t0 + 240) == .signInNow)

        // The ladder says +20 s, but that would be a 6th sign-in inside the hour.
        #expect(machine.result(.failed(reason: "timed out"), at: t0 + 240) == .signInAt(t0 + 3600))
        #expect(machine.health == .capped)
    }

    @Test func successRecordsLoginAndSessionStart() {
        var machine = SignInMachine(hasCredentials: true)
        #expect(machine.signInNow(at: t0) == .signInNow)

        #expect(machine.result(signedIn, at: t0 + 2) == .none)
        #expect(machine.health == .signedIn)
        #expect(machine.sessionStartedAt == t0 + 2)
        #expect(machine.nextSignInAt == nil)
        #expect(machine.drainPending() == [.login(ok: true, reason: nil)])
    }

    @Test func successResetsTheLadder() {
        var machine = SignInMachine(hasCredentials: true)
        _ = machine.signInNow(at: t0)
        _ = machine.result(.failed(reason: "timed out"), at: t0)
        _ = machine.result(.failed(reason: "timed out"), at: t0 + 20)
        _ = machine.result(signedIn, at: t0 + 110)

        #expect(machine.lapse(host: .map, at: t0 + 1000) == .signInNow)
        #expect(machine.result(.failed(reason: "timed out"), at: t0 + 1000) == .signInAt(t0 + 1020))
    }

    @Test func signInNowWhileOneIsRunningIsIgnoredUntilItGoesStale() {
        var machine = SignInMachine(hasCredentials: true)
        #expect(machine.signInNow(at: t0) == .signInNow)
        #expect(machine.signInNow(at: t0 + 5) == .none)
        #expect(machine.lapse(host: .map, at: t0 + 6) == .none)
        // No result within the attempt timeout: the attempt is treated as lost.
        #expect(machine.signInNow(at: t0 + 61) == .signInNow)
    }

    @Test func aLapseAfterALostResultSignsInAgain() {
        var machine = SignInMachine(hasCredentials: true)
        #expect(machine.signInNow(at: t0) == .signInNow)
        #expect(machine.lapse(host: .map, at: t0 + 59) == .none)
        #expect(machine.lapse(host: .map, at: t0 + 60) == .signInNow)
    }

    @Test func signInNowOverridesAWaitingRetry() {
        var machine = SignInMachine(hasCredentials: true)
        _ = machine.signInNow(at: t0)
        _ = machine.result(.failed(reason: "timed out"), at: t0)
        _ = machine.result(.failed(reason: "timed out"), at: t0 + 20)
        #expect(machine.nextSignInAt == t0 + 110)
        // A lapse while a retry is waiting changes nothing.
        #expect(machine.lapse(host: .map, at: t0 + 50) == .none)

        #expect(machine.signInNow(at: t0 + 60) == .signInNow)
        #expect(machine.health == .signingIn)
        // The override restarts the ladder.
        #expect(machine.result(.failed(reason: "timed out"), at: t0 + 60) == .signInAt(t0 + 80))
    }

    @Test func forgottenCredentialsStopEverything() {
        var machine = signedInMachine(at: t0)
        #expect(machine.credentialsForgotten(at: t0 + 10) == .none)
        #expect(machine.health == .noCredentials)
        #expect(machine.lapse(host: .map, at: t0 + 20) == .none)
        #expect(machine.signInNow(at: t0 + 30) == .none)
        #expect(machine.credentialsChanged(at: t0 + 40) == .signInNow)
        #expect(machine.health == .signingIn)
    }

    @Test func noCredentialsAtStart() {
        var machine = SignInMachine(hasCredentials: false)
        #expect(machine.health == .noCredentials)
        #expect(machine.signInNow(at: t0) == .none)
        #expect(machine.lapse(host: .map, at: t0) == .none)
    }

    @Test func codableRoundTripKeepsTheMachine() throws {
        var machine = SignInMachine(hasCredentials: true)
        _ = machine.signInNow(at: t0)
        _ = machine.result(.failed(reason: "timed out"), at: t0)

        let data = try JSONEncoder().encode(machine)
        var restored = try JSONDecoder().decode(SignInMachine.self, from: data)

        #expect(restored == machine)
        #expect(restored.result(.failed(reason: "timed out"), at: t0 + 20) == .signInAt(t0 + 110))
    }

    @Test func noSecretInStateOrEvents() throws {
        var machine = SignInMachine(hasCredentials: true)
        _ = machine.signInNow(at: t0)
        _ = machine.result(signedIn, at: t0)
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
