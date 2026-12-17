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
    /// session's numbers with it while charging (`refreshingRun`), unless the map was read within
    /// `LiveReadPolicy.refreshGap`, the map host is refusing new sessions, or there is no run. A
    /// phone's refresh is pushed at the loop's next step (`refreshPushOwed`). Returns whether it read.
    func refreshRun(for command: BrainCommand) async -> Bool {
        guard runRecord != nil, command.source != .auto, session.isLive, freshSessionRefusals == 0,
              schedule != nil, !Task.isCancelled else { return false }
        let now = clock.now()
        if let last = lastMapReadAt, now >= last, now.timeIntervalSince(last) < LiveReadPolicy.refreshGap {
            return false
        }
        refreshingRun = true
        await CpLane.working(.runRead) { await readMapNow(at: now) }
        refreshingRun = false
        if command.source == .iphone { refreshPushOwed = true }
        return true
    }

    /// After `read` was refused (401) mid-charge in a run: one sign-in now, so the session's numbers
    /// come back at once. Only through the sign-in machine (`accountCallDue`: never while a sign-in
    /// runs or waits, past the hourly cap, or in DataDome's 1/2/4 h hold), never in the damaged-file
    /// hold or the account host's new-session back-off, never for a session that is itself new
    /// (`ReadPolicy.freshSession`: a host that refuses a new session would only burn sign-ins), and
    /// once per session. Returns whether a new session was adopted.
    func signInAgainMidCharge(after read: CpRead) async -> Bool {
        guard runRecord != nil else { return false }
        return await signInAgainAfterRefusal(after: read, note: "refused mid-charge")
    }

    /// After a loop read of the account or driver host was refused (401) on a session that is not
    /// new: one sign-in now (QA-06: with no run it waited for the next account read, 30 min). The
    /// same guards as mid-charge, and the same once-per-session mark (`refusedSignInFor`): only
    /// through the sign-in machine (cap, DataDome hold), never in the damaged-file hold or the
    /// new-session back-off. Only the loop's own reads call this, never a command: a tap never signs
    /// in for it. Returns whether a new session was adopted.
    func signInAgainAfterRefusal(after read: CpRead, note: String = "refused") async -> Bool {
        guard session.isLive, signInState?.holdUntil == nil, !Task.isCancelled else { return false }
        let now = clock.now()
        if let until = accountBackoffUntil, now < until { return false }
        let started = signInState?.machine.sessionStartedAt
        guard !sessionIsFresh(at: now), started != nil, refusedSignInFor != started else { return false }
        refusedSignInFor = started
        await log.info("\(read.host.rawValue) host · \(read.name): \(note); signing in again now")
        // A driver-host 401 marks the account host lapsed as well (the same sign-in serves both); the
        // map host's session is kept, so the run's reads go on whatever the sign-in does.
        if read.host != .account { _ = await drive(at: now) { $0.machine.lapse(host: .account, at: now) } }
        let report = await perform(await drive(at: now) { $0.machine.accountCallDue(at: now) })
        return report?.adopted == true && session.isLive
    }
}
