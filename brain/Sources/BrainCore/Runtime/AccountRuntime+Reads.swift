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
        await readMapNow(at: now)
    }

    /// One map read now, as the loop makes it (an owner's refresh brings it forward,
    /// `refreshRun`): the run's next read is planned from it.
    /// `signsIn` false (an owner's refresh): a 401 starts no sign-in; the schedule is left as it
    /// was, so the run's own read meets the 401 at its time and the loop's rules handle it.
    func readMapNow(at now: Date, signsIn: Bool = true) async {
        guard let schedule, session.isLive else { return }
        self.schedule = schedule.afterMap(at: now)
        lastMapReadAt = now
        let first = await read(.userStatus)
        guard first == .unauthorized else { return await observeAndPlan(first, readAt: now) }
        guard signsIn else {
            self.schedule = schedule
            return
        }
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
        _ = await accountRead(.profile, midCharge: chargingInRun)
    }

    /// Event detail older than `retentionDays` goes once a day at 03:00 local time
    /// (carry-forward item 12; `prune` checkpoints itself).
    func pruneIfDue() async {
        let now = clock.now()
        guard let schedule, schedule.pruneDue(at: now) else { return }
        self.schedule = schedule.afterPrune(at: now, days: days)
        let cutoff = now - TimeInterval(config.retentionDays) * 86_400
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
    private func readPlaceInLine(midCharge: Bool) async -> String? {
        guard case .ok(_, let body) = await accountRead(.placeInLine, midCharge: midCharge) else { return nil }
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
    /// `midCharge`: the reading shows the run's live session, whose numbers need a session the
    /// account and driver hosts take: a 401 on a session that is not new signs in again at once
    /// (`signInAgainMidCharge`), not at the next account read (5 min later, production 2026-12-16).
    private func accountRead(_ read: CpRead, midCharge: Bool = false) async -> CpReadOutcome? {
        guard session.isLive, !Task.isCancelled else { return nil }
        if let until = accountBackoffUntil {
            // Pulled in to at most one back-off limit ahead, so a clock stepped back never stalls it.
            let now = clock.now()
            accountBackoffUntil = min(until, now + ReadPolicy.mapBackoffLimit)
            if now < until { return nil }
        }
        if signInState?.machine.accountLapsed == true {
            // A refresh only uses the session the brain has; and mid-charge, past the hour's one
            // account-lapse sign-in, a read on the refused session is not made either (it would
            // only 401). Outside a charging run the new-session back-off above rules (R15).
            guard !refreshingRun, !midCharge || accountLapseSignInAllowed(at: clock.now()) else { return nil }
        }
        if signInState?.holdUntil == nil, !refreshingRun {
            let now = clock.now()
            let before = signInState?.machine.sessionStartedAt
            await perform(await drive(at: now) { $0.machine.accountCallDue(at: now) })
            if midCharge, signInState?.machine.sessionStartedAt != before { await noteAccountLapseSignIn(at: now) }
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
            if fresh {
                await markNewSessionRefused(after: read.name)
            } else if midCharge, await signInAgainMidCharge(after: read) {
                // Once more on the new session: a 401 there is the new session refused (the back-off
                // above, and no further sign-in), found within this one read.
                return await accountRead(read)
            }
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
        let outcome = CpReadOutcome.classify(reply: reply, error: failure)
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
        await observe(outcome)
        planRunReads(after: outcome, readAt: now)
    }

    /// Updates the waitlist the map read shows, and hands the reading to Auto (`advanceRun`).
    /// With no run a place in line is only "seen, not owned": shown and logged, never acted on.
    /// While in line, the account host's place in line is read too (ruling R13): once per map
    /// read with no run, and during a run (whose reads are far more frequent) when the state
    /// changes or at most every `ReadPolicy.mapEvery`.
    func observe(_ outcome: CpReadOutcome) async {
        guard case .ok(_, let body) = outcome else {
            phone = phone.markedStale()
            return
        }
        freshSessionRefusals = 0
        let now = clock.now()
        // `try?`: a reply the shared mapping refuses is no state to act on (Auto waits for the
        // next reading); its reason is not needed and its text could quote the body.
        let observation = try? cpOwnedObservation(statusJson: body)
        let midCharge = runRecord != nil && observation.map { Self.charging($0.identity) } == true
        var inline: String?
        var placeSkipped = false
        if case .inLine(_, let state, _, _, _) = cpWaitlistFrom(body, nil) {
            if placeInLineDue(state: state, at: now) {
                inline = await readPlaceInLine(midCharge: midCharge)
                auto.placeInLineReadAt = now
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
        if let identity = observation?.identity { await watchHold(identity, charger: next?.offerCharger, held: held) }
        auto.lastIdentity = observation?.identity
        auto.lastIdentityAt = now
        auto.pending = observation
        await observePhone(statusJson: body, inline: inline, placeSkipped: placeSkipped)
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

    private func placeInLineDue(state: String, at now: Date) -> Bool {
        guard runRecord != nil, let last = auto.placeInLineReadAt, now >= last else { return true }
        return state != spot?.state || now.timeIntervalSince(last) >= ReadPolicy.mapEvery
    }
}
