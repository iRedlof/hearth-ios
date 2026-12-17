import Foundation
import HearthCore

// The reads the owner waits on during a run (0.3.15; the owner's day on production 0.3.14):
//
// - An owner's refresh (`checkPlugs`) during a run reads the run at once, the session's numbers
//   with it while charging, then pushes (`refreshRun`). Before, a refresh during a run read only the
//   plug counts (and none while the run read them), so the car plugged in showed nothing new.
// - A 401 from the account or driver host mid-charge signs in again at once (`signInAgainMidCharge`):
//   before, an account-host 401 waited for the next account read (5 min, production 2026-12-11,
//   12-14 and 12-16) and the numbers stayed away until then.
//
// Every call goes through the gate like any other read; a refresh takes the run's own next read
// slot, so it brings a read forward rather than adding one.
extension AccountRuntime {
    /// The owner's refresh during a run: one map read now (`readMapNow`, on the run-read lane), the
    /// session's numbers with it while charging (`refreshingRun`: at most every
    /// `LiveReadPolicy.refreshDetailGap`), unless the map was read within
    /// `LiveReadPolicy.refreshGap`, the hour's refresh budget is spent
    /// (`LiveReadPolicy.refreshCallsPerHour`), the map host is refusing new sessions, or there is no
    /// run. A refresh only uses the session the brain has: a 401 it meets starts no sign-in (the
    /// run's own reads handle it). A phone's refresh is pushed at the loop's next step
    /// (`refreshPushOwed`). Returns whether it read.
    func refreshRun(for command: BrainCommand) async -> Bool {
        guard runRecord != nil, command.source != .auto, session.isLive, freshSessionRefusals == 0,
              schedule != nil, !Task.isCancelled else { return false }
        let now = clock.now()
        if let last = lastMapReadAt, now >= last, now.timeIntervalSince(last) < LiveReadPolicy.refreshGap {
            return false
        }
        guard refreshCallAllowed(at: now) else { return false }
        refreshCalls.append(now)
        refreshingRun = true
        await CpLane.working(.runRead) { await readMapNow(at: now, signsIn: false) }
        refreshingRun = false
        if command.source == .iphone { refreshPushOwed = true }
        return true
    }

    /// A run is active and its last reading shows the live session.
    var chargingInRun: Bool {
        runRecord != nil && auto.lastIdentity.map(Self.charging) == true
    }

    /// Whether an owner's refresh may make one more call at `now` (`refreshCalls`, pruned here).
    func refreshCallAllowed(at now: Date) -> Bool {
        refreshCalls = refreshCalls.filter { now >= $0 && now.timeIntervalSince($0) < 3600 }
        return refreshCalls.count < LiveReadPolicy.refreshCallsPerHour
    }

    /// After `read` was refused (401) mid-charge in a run: one sign-in now, so the session's numbers
    /// come back at once. Only through the sign-in machine (`accountCallDue`: never while a sign-in
    /// runs or waits, past the hourly cap, or in DataDome's 1/2/4 h hold), never in the damaged-file
    /// hold or the account host's new-session back-off, never for a session that is itself new
    /// (`ReadPolicy.freshSession`), never for an owner's refresh, and at most one an hour
    /// (`AccountLapsePolicy`, kept on disk). The caller reads once more on the new session, so a
    /// host that refuses it is found within that read. Returns whether a new session was adopted.
    func signInAgainMidCharge(after read: CpRead) async -> Bool {
        guard runRecord != nil, session.isLive, !refreshingRun, signInState?.holdUntil == nil, !Task.isCancelled
        else { return false }
        let now = clock.now()
        if let until = accountBackoffUntil, now < until { return false }
        guard !sessionIsFresh(at: now), signInState?.machine.sessionStartedAt != nil,
              accountLapseSignInAllowed(at: now) else { return false }
        await log.info("\(read.host.rawValue) host · \(read.name): refused mid-charge; signing in again now")
        // A driver-host 401 marks the account host lapsed as well (the same sign-in serves both); the
        // map host's session is kept, so the run's reads go on whatever the sign-in does.
        if read.host != .account { _ = await drive(at: now) { $0.machine.lapse(host: .account, at: now) } }
        let before = signInState?.machine.sessionStartedAt
        let report = await perform(await drive(at: now) { $0.machine.accountCallDue(at: now) })
        if signInState?.machine.sessionStartedAt != before || report != nil { await noteAccountLapseSignIn(at: now) }
        return report?.adopted == true && session.isLive
    }

    /// Whether an account-lapse sign-in may go at `now`: none in the last hour (a time ahead of a
    /// clock stepped back counts as now).
    func accountLapseSignInAllowed(at now: Date) -> Bool {
        guard let last = accountLapseSignInAt else { return true }
        return now.timeIntervalSince(min(last, now)) >= AccountLapsePolicy.signInEvery
    }

    /// An account-lapse sign-in went at `now`: kept, so a restart never spends the hour's one again.
    func noteAccountLapseSignIn(at now: Date) async {
        accountLapseSignInAt = now
        await writeKept(AccountLapseSignIns(lastAt: now), to: paths.accountLapseSignIns, "account-lapse-signins.json")
    }
}
