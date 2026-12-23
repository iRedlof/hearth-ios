import Foundation
import HearthCore

// The brain was off (QA-127): each account's journal says for how long as it boots, once the clock
// is right, and an owner with something at stake is told once (`AccountOutage`). No ChargePoint call.
extension AccountRuntime {
    /// Set by the host before the runtime runs. `existing`: the account was there before this start.
    func follow(_ uptime: BrainUptime, existing: Bool) {
        self.uptime = uptime
        wasHereBefore = existing
    }

    nonisolated var outageKeeper: OutageKeeper {
        OutageKeeper(file: paths.outage, run: paths.run, journal: journal, directorySync: config.directorySync)
    }

    /// First of all at boot: a journal line written before it would be taken for the last sign of the
    /// brain if this start is cut off too. The first account here has every account's outage saved
    /// before the new heartbeat (`BrainUptime.begin`). Told once settings.json and run.json are loaded.
    func noteDowntime(at now: Date) async {
        guard let uptime else { return }
        let off = await uptime.begin(at: now)
        guard wasHereBefore else { return }
        outage = outageKeeper.load()
        if outage == nil, let off, off.down.isOutage {
            // Not saved (said there): told now all the same, but a crash would lose it.
            outage = await outageKeeper.outage(since: off.since, until: off.until, stop: off.down.stop)
        }
        if let outage { await journalDowntime(outage.down, at: outage.until) }
        if let off, !off.down.isOutage { await journalDowntime(off.down, at: off.until) }
    }

    /// One `downtime` line per time off: after a crash the journal may have it already.
    private func journalDowntime(_ down: BrainDowntime, at end: Date) async {
        await journal.flush()
        let told = await journal.entries(onDayOf: end)
            .contains { $0.kind == .downtime && abs($0.t.timeIntervalSince(end)) < 1 && $0.ms == down.ms }
        guard !told else { return }
        journal.log(JournalEntry(t: end, kind: .downtime).with {
            $0.outcome = down.stop
            $0.ms = down.ms
            $0.note = down.note
        })
        if down.isOutage { await log.warning(down.note) } else { await log.info(down.note) }
    }

    /// The owner's alert for an outage, until Apple accepts it; every step asks again. Cleared at once
    /// when nothing was at stake or every alert is off, and cancelled when the news is old. The words
    /// are decided at each send.
    func tellOutageIfOwed(at now: Date) async {
        guard let owed = outage, now >= outageRetryAt || owed.lapsed(at: now) else { return }
        guard settings.alerts.anyOn, owed.stake != .nothing else { return await clearOutage(owed) }
        guard !owed.lapsed(at: now) else { return await cancelOutage(owed, "no phone could be told in time", at: now) }
        // Moved on before anything suspends, so two steps never both send it.
        outageRetryAt = now + AccountOutage.retryAfter[min(outageTries, AccountOutage.retryAfter.count - 1)]
        outageTries += 1
        let device = await noticeDevice(), lines = await outageKeeper.lines(since: owed, now: now)
        // Asked last: nothing suspends between the answer and the send.
        guard outage == owed else { return }
        let alert: CpAlertContent
        switch owed.telling(since: lines, run: runRecord, now: now) {
        case .nothing: return await clearOutage(owed)
        case .wait(let until):
            // Not a send: the next one keeps its place in `retryAfter`.
            outageTries -= 1
            outageRetryAt = until
            return
        case .cancel(let why): return await cancelOutage(owed, why, at: now)
        case .tell(let content): alert = content
        }
        guard let device else { return }
        await pushes.enqueue(.alert(alert, timeSensitive: true), for: device.deviceId) { [weak self] accepted in
            guard accepted else { return }
            await self?.clearOutage(owed)
        }
    }

    /// The run's own alert that the place is gone, on its way: once Apple accepts it the outage's says
    /// nothing new. Refused like the outage's own, that one stays owed (QA-203). It isn't sent while this one
    /// waits for its answer.
    func placeLossTold(at now: Date) -> @Sendable (Bool) async -> Void {
        let owed = outage
        outageRetryAt = max(outageRetryAt, now + AccountOutage.ownAlertAnswer)
        return { [weak self] accepted in
            guard accepted, let owed else { return }
            await self?.cancelOutage(owed, "another alert told the owner the place is gone", at: now)
        }
    }

    private func cancelOutage(_ owed: AccountOutage, _ why: String, at now: Date) async {
        guard outage == owed else { return }
        let note = "\"Hearth is back\" alert cancelled: \(why)"
        journal.log(JournalEntry(t: now, kind: .downtime).with {
            $0.outcome = AccountOutage.cancelled
            $0.note = note
        })
        await log.info(note)
        await clearOutage(owed)
    }

    private func clearOutage(_ told: AccountOutage) async {
        guard outage == told else { return }
        outage = nil
        do {
            try outageKeeper.clear()
        } catch {
            await log.error("\(AccountOutage.fileName) could not be removed; a restart may tell the outage again: \(error)")
        }
    }
}
