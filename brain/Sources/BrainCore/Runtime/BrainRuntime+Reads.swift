import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore

// The periodic jobs: the sign-in timer, the two reads and the daily prune.
extension BrainRuntime {
    /// The single sign-in timer fired: `scheduledSignInDue` decides (carry-forward item 6).
    func fireTimerIfDue() async {
        let now = clock.now()
        guard signInState?.holdUntil == nil, let due = signInTimer, now >= due else { return }
        await perform(await drive(at: now) { $0.machine.scheduledSignInDue(at: now) })
    }

    /// Map host `user_status`, every 5 min. A 401 signs in at once and retries the read once on
    /// the new session (spec §5.2).
    func readMapIfDue() async {
        let now = clock.now()
        guard let schedule, schedule.mapDue(at: now), session.isLive else { return }
        self.schedule = schedule.afterMap(at: now)
        let first = await read(.userStatus)
        guard first == .unauthorized else { return await observe(first) }
        guard await lapse(.map), !Task.isCancelled else { return }
        let retry = await read(.userStatus)
        if retry == .unauthorized { _ = await lapse(.map) } else { await observe(retry) }
    }

    /// Account host profile, every 30 min. An account-host call is due, so the machine hears
    /// `accountCallDue` first: after an account-host 401 that is when it signs in again
    /// (spec §5.2), and the read then goes out on the new session.
    func readAccountIfDue() async {
        let now = clock.now()
        guard let schedule, schedule.accountDue(at: now), session.isLive else { return }
        self.schedule = schedule.afterAccount(at: now)
        if signInState?.holdUntil == nil {
            await perform(await drive(at: now) { $0.machine.accountCallDue(at: now) })
        }
        guard session.isLive, !Task.isCancelled else { return }
        if await read(.profile) == .unauthorized { _ = await lapse(.account) }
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
        if let event = outcome.event(read, ms: ms) { await record(event, at: now) }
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

    /// Updates the waitlist the map read shows. In phase 1 a place in line is only ever "seen,
    /// not owned": shown and logged, never acted on.
    private func observe(_ outcome: CpReadOutcome) async {
        guard case .ok(_, let body) = outcome else { return }
        let next = SeenSpot.from(statusJson: body, previous: spot, at: clock.now())
        if next?.state != spot?.state {
            await log.info(next.map { "Waitlist seen, not owned: \($0.state)" } ?? "Not in line")
        }
        spot = next
    }
}
