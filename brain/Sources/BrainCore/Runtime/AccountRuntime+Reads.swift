import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore

// The periodic jobs: the sign-in timer, the two reads and the daily prune.
extension AccountRuntime {
    /// The single sign-in timer fired: `scheduledSignInDue` decides (carry-forward item 6).
    func fireTimerIfDue() async {
        let now = clock.now()
        guard signInState?.holdUntil == nil, let due = signInTimer, now >= due else { return }
        await perform(await drive(at: now) { $0.machine.scheduledSignInDue(at: now) })
    }

    /// Map host `user_status`, every 5 min with no run, and at the run's cadence while one is
    /// active (`planRunReads`). A 401 signs in at once and retries the read once on
    /// the new session (spec §5.2). A 401 on that retry (the map host refuses even a brand-new
    /// session) starts no second sign-in: it is recorded, and the map read backs off (10, 20, 40,
    /// then 60 min) until a read succeeds, so a broken host cannot burn the hourly cap.
    func readMapIfDue() async {
        let now = clock.now()
        guard let schedule, schedule.mapDue(at: now, running: runRecord != nil), session.isLive else { return }
        self.schedule = schedule.afterMap(at: now)
        lastMapReadAt = now
        let first = await read(.userStatus)
        guard first == .unauthorized else { return await observeAndPlan(first, readAt: now) }
        guard await lapse(.map), !Task.isCancelled else { return }
        let retry = await read(.userStatus)
        guard retry == .unauthorized else { return await observeAndPlan(retry, readAt: now) }
        // Ruling R15: back off rather than "sign in at once"; the lockout anti-goal outranks it.
        freshSessionRefusals += 1
        let period = ReadPolicy.mapBackoff(refusals: freshSessionRefusals)
        self.schedule = self.schedule?.afterMap(at: clock.now(), period: period)
        let note = "map host · user status: refused a new session; next map read in \(Int(period / 60)) min"
        await log.warning(note)
        await record(.error(note), at: clock.now())
    }

    /// Account host profile, every 30 min, through `accountRead` (it signs in first after an
    /// account-host 401, spec §5.2, and backs off while the host refuses new sessions).
    func readAccountIfDue() async {
        let now = clock.now()
        guard let schedule, schedule.accountDue(at: now, running: runRecord != nil), session.isLive else { return }
        self.schedule = schedule.afterAccount(at: now)
        _ = await accountRead(.profile)
    }

    /// Event detail older than `retentionDays` goes once a day at 03:00 local time
    /// (carry-forward item 12; `prune` checkpoints itself).
    func pruneIfDue() async {
        let now = clock.now()
        guard let schedule, schedule.pruneDue(at: now) else { return }
        self.schedule = schedule.afterPrune(at: now, days: days)
        let cutoff = now - TimeInterval(config.retentionDays) * 86_400
        await journal.prune(at: now)
        do {
            try await store.prune(olderThan: cutoff)
            await log.info("Pruned event detail older than \(config.retentionDays) days")
        } catch {
            await log.error("The daily prune failed: \(error)")
            await record(.error("Daily prune failed"), at: now)
        }
    }

    /// The place-in-line read, an account-host call like any other (`accountRead`). Returns the
    /// reply body, or nil when there is none.
    private func readPlaceInLine() async -> String? {
        guard case .ok(_, let body) = await accountRead(.placeInLine) else { return nil }
        return body
    }

    /// One account-host read. The machine hears `accountCallDue` first: after an account-host
    /// 401 that is when it signs in again, and the read goes out on the new session. Its 401 is
    /// an account lapse.
    ///
    /// Ruling R15 for the account host (final review MINOR 4): a 401 on a session younger than
    /// `ReadPolicy.freshSession` means the host refuses even a new sign-in, so the account reads
    /// are skipped (no read, no sign-in) for 10, 20, 40, then 60 min, until one succeeds. Returns
    /// nil when no read was made.
    private func accountRead(_ read: CpRead) async -> CpReadOutcome? {
        guard session.isLive, !Task.isCancelled else { return nil }
        if let until = accountBackoffUntil {
            // Pulled in to at most one back-off limit ahead, so a clock stepped back never stalls it.
            let now = clock.now()
            accountBackoffUntil = min(until, now + ReadPolicy.mapBackoffLimit)
            if now < until { return nil }
        }
        if signInState?.holdUntil == nil {
            let now = clock.now()
            await perform(await drive(at: now) { $0.machine.accountCallDue(at: now) })
        }
        guard session.isLive, !Task.isCancelled else { return nil }
        let outcome = await self.read(read)
        switch outcome {
        case .ok:
            accountFreshRefusals = 0
            accountBackoffUntil = nil
        case .unauthorized:
            let fresh = sessionIsFresh(at: clock.now())
            _ = await lapse(.account)
            if fresh { await markNewSessionRefused(after: read.name) }
        case .blocked, .refused, .unreachable, .cancelled:
            break
        }
        return outcome
    }

    /// Whether the current session began less than `ReadPolicy.freshSession` ago.
    func sessionIsFresh(at now: Date) -> Bool {
        guard let started = signInState?.machine.sessionStartedAt else { return false }
        return now.timeIntervalSince(started) < ReadPolicy.freshSession
    }

    /// The account host refused a brand-new session (`ReadPolicy.freshSession`) on the call
    /// `name`: the "new session refused" mark. Until `accountBackoffUntil` no account read is made
    /// and no action signs in for the account host (`BrainActions`); the next good account read
    /// clears it.
    func markNewSessionRefused(after name: String) async {
        accountFreshRefusals += 1
        let period = ReadPolicy.mapBackoff(refusals: accountFreshRefusals)
        let now = clock.now()
        accountBackoffUntil = now + period
        let note = "account host · \(name): refused a new session; next account read in \(Int(period / 60)) min"
        await log.warning(note)
        await record(.error(note), at: now)
    }

    // MARK: - One read

    /// Sends one read on the kept session with the whole (validated) cookie jar, keeps the
    /// cookies the reply set, and records the call: `.callBlocked` for DataDome, `.call`
    /// otherwise (carry-forward item 11); a transport error is a call with no code plus one
    /// `error` event, never a logout. Nothing is recorded when the task was cancelled.
    func read(_ read: CpRead) async -> CpReadOutcome {
        // Callers read only on a live session; without one there is nothing to send or record.
        guard let token = session.token, let userId = session.userId else { return .cancelled }
        let tap = CpReplyTap()
        let client = CpClient(token: token, userId: userId, transport: tap.wrapping(transport, cookie: session.jar.header))
        let started = ContinuousClock.now
        var failure: Error?
        do {
            _ = try await read.call(client)
        } catch {
            // Classified from the raw reply below; `CpClient`'s own error text is not needed.
            failure = error
        }
        let ms = cpElapsedMs(since: started)
        let reply = tap.reply
        if let reply { await absorbCookies(from: reply.response) }
        let classified = CpReadOutcome.classify(reply: reply, error: failure)
        let outcome = read.twoHundredMayBeDataDome ? CpReadOutcome.twoHundredDataDome(classified, reply: reply) : classified
        let now = clock.now()
        if case .ok = outcome, read.host == .map || read.host == .account { lastReadAt = now }
        if let event = outcome.event(read, ms: ms) { await record(event, at: now) }
        if let code = outcome.stepCode { await recordCallStep(host: read.host, name: read.name, code: code, ms: ms) }
        await report(outcome, of: read, ms: ms, at: now)
        return outcome
    }

    private func report(_ outcome: CpReadOutcome, of read: CpRead, ms: Int, at now: Date) async {
        let what = "\(read.host.rawValue) host · \(read.name)"
        switch outcome {
        case .unreachable(let reason):
            await log.warning("\(what): ChargePoint \(reason)")
            await record(.error("\(what): ChargePoint \(reason)"), at: now)
        case .refused(let code) where (300..<400).contains(code):
            await log.warning("\(what): redirected (HTTP \(code)); not followed")
            await record(.error("\(what): redirected (HTTP \(code)); not followed"), at: now)
        case .refused(let code):
            await log.warning("\(what): ChargePoint replied \(code)")
        case .blocked:
            await log.warning("\(what): blocked by DataDome")
        case .ok, .unauthorized, .cancelled:
            break
        }
    }

    private func observeAndPlan(_ outcome: CpReadOutcome, readAt now: Date) async {
        let identity = await observe(outcome)
        planRunReads(after: outcome, readAt: now)
        planQueueReads(after: outcome, readAt: now)
        // After planning: the lease runs to the next planned read + 60 s (F-83a).
        noteLeaseRead(identity, at: clock.now())
        await renewAutoLease(at: clock.now())
    }

    /// Updates the waitlist the map read shows, and hands the reading to Auto (`advanceRun`).
    /// With no run a place in line is only "seen, not owned": shown and logged, never acted on.
    /// While in line, the account host's place in line is read too (ruling R13): when the state
    /// changes, and at most every `QueueReadPolicy.placeEvery` (0.3.23: run or not, since a queue
    /// with no run is read every 60 s too).
    /// Returns the reading's identity: nil when there was no good reply, or it did not map.
    /// `checkOnly`: a refused command's check (QA-212). Shown only: no further read (the next reading makes
    /// them), and not handed to Auto, which acts on its own readings.
    @discardableResult
    func observe(_ outcome: CpReadOutcome, checkOnly: Bool = false) async -> CpObservedIdentity? {
        guard case .ok(_, let body) = outcome else {
            phone = phone.markedStale()
            return nil
        }
        freshSessionRefusals = 0
        let now = clock.now()
        var inline: String?
        var placeSkipped = false
        if case .inLine(_, let state, _, _, _) = cpWaitlistFrom(body, nil) {
            let paced = paceTime(at: now)
            if checkOnly {
                // A place kept from another state is not this one's.
                if state != spot?.state { (auto.placeInLineReadAt, phone.inline) = (nil, nil) }
                placeSkipped = true
            } else if placeInLineDue(state: state, at: paced) {
                inline = await readPlaceInLine()
                auto.placeInLineReadAt = paced
            } else {
                placeSkipped = true
            }
        }
        let next = SeenSpot.from(statusJson: body, inlineJson: inline, previous: spot, at: clock.now())
        if next?.state != spot?.state {
            let seen = runRecord == nil ? "Waitlist seen, not owned" : "Run waitlist"
            await log.info(next.map { "\(seen): \($0.state)" } ?? "Not in line")
        }
        let held = spot?.offerCharger
        spot = next
        // `try?`: a reply the shared mapping refuses is no state to act on (Auto waits for the
        // next reading); its reason is not needed and its text could quote the body.
        let observation = try? cpOwnedObservation(statusJson: body)
        if let identity = observation?.identity { await watchHold(identity, charger: next?.offerCharger, held: held) }
        auto.lastIdentity = observation?.identity
        auto.lastIdentityAt = now
        await journalReadingIfChanged(JournalReading(identity: observation?.identity, spot: next),
                                      mapped: observation != nil)
        journalUnreadable(observation == nil)
        await logStationsWithoutState(cpStationsWithoutState(body))
        if !checkOnly { auto.pending = observation }
        await observePhone(statusJson: body, inline: inline, placeSkipped: placeSkipped, keptOnly: checkOnly)
        // F-98b: only a reading that mapped is a good one: it ends the lapse's warning (and its kept start).
        if observation != nil { await endSignInLapse() }
        return observation?.identity
    }

    /// A good, mapped reading: the lapse's warning goes, and its start is no longer kept (F-98b).
    func endSignInLapse() async {
        signInLapsedSinceRead = false
        guard let record = runRecord, record.lapseCheckedAt != nil else { return }
        _ = await keepRecord(started: record.startedAt) { $0.with(lapseCheckedAt: nil) }
    }

    /// Follows the hold the readings show (`HoldWatch`), and logs once when it ended before its
    /// deadline. `held`: the charger the previous reading offered.
    private func watchHold(_ identity: CpObservedIdentity, charger: String?, held: String?) async {
        let watched = auto.watchedHold
        let step = HoldWatch.next(watched, phase: identity.phase, charging: Self.charging(identity), charger: charger,
                                  deadlineMs: identity.deadlineMs, nowMs: epochMs(clock.now()))
        auto.watchedHold = step.watch
        guard let ended = step.ended else { return }
        await log.warning(HoldWatch.message(ended, held: watched?.charger ?? held))
    }

    /// What a paced read made at `now`, right after a map read, is timed from (QA-54): the start of
    /// that map read. The run's map reads start evenly; ChargePoint's replies do not come evenly, and
    /// timed from the reply, a pace of five reads was as often as not a moment short of over at the
    /// fifth, and waited a sixth. `now` when no map read started within `LiveReadPolicy.paceSlack`.
    func paceTime(at now: Date) -> Date {
        guard let started = lastMapReadAt, started <= now,
              now.timeIntervalSince(started) <= LiveReadPolicy.paceSlack else { return now }
        return started
    }

    private func placeInLineDue(state: String, at now: Date) -> Bool {
        guard let last = auto.placeInLineReadAt, now >= last else { return true }
        return state != spot?.state || now.timeIntervalSince(last) >= QueueReadPolicy.placeEvery
    }
}
