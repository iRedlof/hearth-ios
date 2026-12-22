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

    /// At boot, with settings.json and run.json loaded. The first account here has every account's
    /// outage saved before the new heartbeat (`BrainUptime.begin`).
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
        await tellOutageIfOwed(at: now)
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
    /// when nothing was at stake or every alert is off.
    func tellOutageIfOwed(at now: Date) async {
        guard let owed = outage, now >= outageRetryAt else { return }
        guard let alert = owed.alert, settings.alerts.anyOn, !owed.lapsed(at: now) else { return await clearOutage(owed) }
        // Moved on before anything suspends, so two steps never both send it.
        outageRetryAt = now + AccountOutage.retryAfter[min(outageTries, AccountOutage.retryAfter.count - 1)]
        outageTries += 1
        guard let device = await noticeDevice() else { return }
        await pushes.enqueue(.alert(alert, timeSensitive: true), for: device.deviceId) { [weak self] accepted in
            guard accepted else { return }
            await self?.clearOutage(owed)
        }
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
