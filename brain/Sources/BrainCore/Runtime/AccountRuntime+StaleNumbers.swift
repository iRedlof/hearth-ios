import Foundation
import HearthCore

// QA-45: the charging numbers' watch. A stale session answers the detail with HTTP 200 and no
// numbers. 3 such replies in a row, at least 7 min apart end to end, while charging in a run
// (`StaleNumbersPolicy`), make ONE sign-in through the sign-in machine (`refreshSession`: its cap
// and DataDome hold, never retried). It goes only when the damaged-file hold, the new-session
// back-off, the pause and the brain-wide gate (asked read-only, `peekSignIn`) allow it, and never
// inside an act. F-67: at most one such sign-in per account per 12 h, whatever the session ids do,
// kept in stale-sign-in.json before the sign-in starts (an unreadable file counts as one just made).
// QA-181: and never while another account of the brain has a run.
// Still empty after it: no more sign-ins. What the surfaces say meanwhile (`unavailableLine`) is
// `ChargingNumbersWords`' alone (QA-181).
// QA-181: for one exact reply on an old session the same sign-in goes earlier (`EarlySignInPolicy`).
extension AccountRuntime {
    /// After every fresh 200 charging-detail reply for `sessionId`: what the surfaces say of its numbers.
    func wordChargingNumbers(_ body: String, sessionId: Int64, identity: CpObservedIdentity) {
        guard StaleNumbersPolicy.charging(identity, runActive: true),
              StaleNumbersPolicy.namedSession(body).map({ $0 == sessionId }) ?? true else { return }
        numbersWords.after(StaleNumbersPolicy.classify(body), saysError: StaleNumbersPolicy.saysError(body),
                           sessionId: sessionId)
    }

    /// After every fresh 200 charging-detail reply for `sessionId` (never a kept one). True: signed in
    /// early, and the numbers are to be read again at once.
    @discardableResult
    func watchChargingNumbers(_ body: String, sessionId: Int64, identity: CpObservedIdentity) async -> Bool {
        guard StaleNumbersPolicy.charging(identity, runActive: runRecord != nil), identity.sessionID == sessionId else {
            staleNumbers.reset()
            return false
        }
        let extra = takeEarlyExtraRead(sessionId)
        // A reply naming another session is not this one's: it neither counts nor resets (review 7).
        if let named = StaleNumbersPolicy.namedSession(body), named != sessionId {
            tellOnce("another session", "Charging detail names another session; not counted")
            return false
        }
        let reply = StaleNumbersPolicy.classify(body)
        // The extra read without numbers is not one of this rule's own: it is not counted here.
        if extra, reply == .empty { return await earlySignInStep(body, sessionId: sessionId) }
        switch staleNumbers.after(reply, sessionId: sessionId, at: clock.now()) {
        case .none:
            return reply == .empty ? await earlySignInStep(body, sessionId: sessionId) : false
        case .back:
            journalNumbers("back", "Charging numbers back", kwh: cpChargingFrom(body)?.energyKwh)
            await log.info("Charging numbers: back (\(Self.chargingNumbers(body)))")
        case .stale:
            let count = staleNumbers.emptyInARow
            let shape = StaleNumbersPolicy.emptyShape(body)
            journalNumbers("empty", "Charging numbers empty ×\(count) (\(shape))")
            await log.warning("Charging numbers: \(count) empty replies in a row (\(shape)); the session looks stale")
            await decideStaleSession()
        case .stillStale:
            await decideStaleSession()
        }
        return false
    }

    /// A detail read that failed says nothing about the numbers: the count starts again, said when
    /// it had begun (QA-57: no reason the watch does not sign in is silent). The early sign-in's extra
    /// read that failed counts as if it had not been made.
    func restartChargingNumbersCount(becauseOf why: String, sessionId: Int64) {
        if takeEarlyExtraRead(sessionId) { return }
        guard staleNumbers.emptyInARow > 0 else { return staleNumbers.restartCount() }
        staleNumbers.restartCount()
        journalNumbers("restarted", "Charging numbers count started again (\(why))")
    }

    /// The detail read met DataDome's check (a 403, or its page sent with 200): never counted; the
    /// read's back-off holds the next one (`PacedRead`), and the journal says so each time.
    func noteChargingDetailBlocked() {
        endEarlySignInWhenBlocked()
        staleNumbers.restartCount()
        journalNumbers("blocked", "Charging detail blocked by DataDome; not counted")
    }

    /// Not charging any more (in line, held, finishing, no session): nothing shown, nor counted (nor
    /// without a run).
    func resetChargingNumbersWatch(_ identity: CpObservedIdentity) {
        if !StaleNumbersPolicy.charging(identity, runActive: true) { numbersWords = ChargingNumbersWords() }
        guard !StaleNumbersPolicy.charging(identity, runActive: runRecord != nil) else { return }
        staleNumbers.reset()
    }

    /// The session is stale: the account's one sign-in when it may go now. Nil: signed in; else why not,
    /// in words without a clock time.
    @discardableResult
    func decideStaleSession() async -> String? {
        // Never inside an act (a confirming re-read): it would borrow the act's sign-in allowance
        // in a DataDome hold. The next read of the loop decides.
        guard GateAct.current == nil else { return await tellHeld("an owner action is running") }
        let now = clock.now()
        if staleSignInSpent(at: now) {
            await tellNotAgain()
            return EarlySignInPolicy.spent
        }
        if let held = await staleSignInHeld(at: now) { return await tellHeld(held) }
        guard let previous = await spendStaleSignIn(at: now) else {
            journalNumbers("held", "Session stale; not signing in (stale-sign-in.json could not be saved)")
            await log.error("Charging numbers: not signing in; the account's mark could not be saved first")
            return "the sign-in's mark could not be saved"
        }
        journalNumbers("stale", "Session stale: signing in once")
        await log.warning("Charging numbers: signing in once (at most one such sign-in in 12 h)")
        let report = await GateAct.$current.withValue(nil) {
            await CpLane.working(.runRead) {
                let at = clock.now()
                return await perform(await drive(at: at) { $0.machine.refreshSession(at: at) })
            }
        }
        return await tellStaleSignIn(report, previous: previous)
    }

    /// Journals `note` once in this spell, under `key`.
    private func tellOnce(_ key: String, _ note: String) {
        guard staleNumbers.told.insert(key).inserted else { return }
        journalNumbers("notCounted", note)
    }

    private func tellNotAgain() async {
        guard !staleNumbers.unavailableTold else { return }
        staleNumbers.unavailableTold = true
        journalNumbers("unavailable", "Still empty; not signing in again")
        await log.warning("Charging numbers: still empty after this account's stale sign-in; not signing in again")
    }

    /// Returns the reason without its clock time.
    @discardableResult
    private func tellHeld(_ why: String) async -> String {
        // Each reason is told once a spell, by what it says without its clock time (QA-57).
        let key = StaleNumbersPolicy.reasonKey(why)
        guard staleNumbers.told.insert(key).inserted else { return key }
        journalNumbers("held", "Session stale; not signing in now (\(why)); once when allowed")
        await log.warning("Charging numbers: the session looks stale; not signing in now (\(why))")
        return key
    }

    /// Nil: signed in; else why not, in fixed words.
    private func tellStaleSignIn(_ report: SignInReport?, previous: StaleSignInMark?) async -> String? {
        guard let report, report.sent else {
            // Nothing left (the gate or the machine refused it first): the mark is given back.
            await returnStaleSignIn(previous)
            let why = report.map { Self.describe($0.result, adopted: false, ms: $0.ms) } ?? "no sign-in started"
            await tellHeld(why)
            return "it was held before it left"
        }
        if report.adopted {
            journalNumbers("signedIn", "Signed in; the next read uses the new session")
            return nil
        }
        staleNumbers.unavailableTold = true
        let why = Self.describe(report.result, adopted: false, ms: report.ms)
        journalNumbers("notSignedIn", "No new session (\(why)); not signing in again")
        await log.warning("Charging numbers: no new session (\(why)); not signing in again")
        return report.result == .blocked ? "DataDome blocked it" : "it failed"
    }

    /// Why the sign-in may not start now; nil: it may.
    /// Asked before the mark is spent; the gate only read-only (`peekSignIn`). The peek is advisory
    /// (`admitSignIn` decides): if the gate changes in between, nothing is sent and the mark is
    /// given back, so it may be spent and returned more than once, but no more than one sign-in
    /// ever leaves per `StaleNumbersPolicy.signInEvery`.
    private func staleSignInHeld(at now: Date) async -> String? {
        guard let state = signInState, session.isLive else { return "not signed in" }
        if state.holdUntil != nil { return "sign-ins held after a damaged sign-in file" }
        if state.machine.heldUntil(at: now) != nil { return "DataDome hold" }
        if context.pause.isOn { return "paused" }
        if let until = accountBackoffUntil, now < until { return "ChargePoint refused a new session" }
        if freshSessionRefusals > 0 { return "ChargePoint refused a new session" }
        if sessionIsFresh(at: now) { return "the session is new" }
        if !state.machine.refreshAllowed(at: now) {
            let busy = state.machine.health != .signedIn || state.machine.nextSignInAt != nil
            return busy ? "a sign-in is already under way" : "the hourly sign-in cap"
        }
        let until = await GateAct.$current.withValue(nil) {
            await CpLane.working(.runRead) { await signInRefusal(at: now, peek: true) }
        }
        if let until { return "sign-ins held until \(localTime(until))" }
        // QA-181: last, after the gate's wait. A block met now would hold that account's sign-ins too.
        return context.runs.another(than: id) ? "another account has a run" : nil
    }

    // MARK: - The account's mark (stale-sign-in.json)

    /// Whether a stale-triggered sign-in was made within `signInEvery`, by the wall clock or by
    /// the uptime (`StaleSignInMark.holds`). A mark ahead of the clock is taken as made now.
    func staleSignInSpent(at now: Date) -> Bool {
        guard let mark = staleSignIn?.normalized(at: now, uptime: config.uptime()) else { return false }
        staleSignIn = mark
        return mark.holds(at: now, uptime: config.uptime())
    }

    /// Marks the sign-in as made at `now`, on disk first. Returns the mark it replaced (`.some(nil)`:
    /// none), or nil when it could not be saved (then no sign-in goes, and the mark stays spent).
    private func spendStaleSignIn(at now: Date) async -> StaleSignInMark?? {
        let previous = staleSignIn
        let mark = StaleSignInMark(at: now, uptime: config.uptime())
        staleSignIn = mark
        do {
            await note(try OwnerOnlyFile.write(try JSONEncoder().encode(mark), to: paths.staleSignIn,
                                               directorySync: config.directorySync))
            return .some(previous)
        } catch {
            await log.error("stale-sign-in.json could not be saved (\(type(of: error)))")
            return nil
        }
    }

    /// Gives the mark back after a sign-in that never left. When that cannot be saved, it stays spent.
    private func returnStaleSignIn(_ previous: StaleSignInMark?) async {
        do {
            if let previous {
                await note(try OwnerOnlyFile.write(try JSONEncoder().encode(previous), to: paths.staleSignIn,
                                                   directorySync: config.directorySync))
            } else {
                await note(try OwnerOnlyFile.remove(paths.staleSignIn, directorySync: config.directorySync))
            }
            staleSignIn = previous
        } catch {
            await log.warning("stale-sign-in.json could not be put back (\(type(of: error))); the mark stays spent")
        }
    }

    /// At boot. No file: none made. A file that cannot be read or is not ours counts as a sign-in
    /// made now (fail safe: no stale-triggered sign-in for the next 12 h). A mark ahead of the clock
    /// is taken as made now.
    func loadStaleSignInMark() async {
        let now = clock.now()
        let spentNow = StaleSignInMark(at: now, uptime: config.uptime())
        let data: Data?
        do {
            data = try OwnerOnlyFile.read(paths.staleSignIn)
        } catch {
            await log.warning("stale-sign-in.json could not be read (\(type(of: error))); counted as spent")
            staleSignIn = spentNow
            return
        }
        guard let data else { return }
        do {
            let mark = try JSONDecoder().decode(StaleSignInMark.self, from: data)
            guard mark.version == StaleSignInMark.currentVersion else { throw StaleMarkError.version }
            staleSignIn = mark.normalized(at: now, uptime: config.uptime())
        } catch {
            await log.warning("stale-sign-in.json is not readable (\(type(of: error))); counted as spent")
            staleSignIn = spentNow
        }
    }

    private enum StaleMarkError: Error { case version }

    private func journalNumbers(_ outcome: String, _ note: String, kwh: Double? = nil) {
        journal.log(JournalEntry(t: clock.now(), kind: .chargingNumbers).with {
            $0.outcome = outcome
            $0.note = note
            $0.kwh = kwh
        })
    }
}
