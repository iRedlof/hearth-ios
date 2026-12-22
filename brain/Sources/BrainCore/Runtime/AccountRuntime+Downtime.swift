import Foundation
import HearthCore

// The brain was off (QA-127): each account's journal says for how long as it boots, once the clock
// is right, and the owner of a run that was going is told once. No ChargePoint call.
extension AccountRuntime {
    /// Set by the host before the runtime runs.
    func follow(_ uptime: BrainUptime, lastUp: BrainLastUp?) {
        self.uptime = uptime
        self.lastUp = lastUp
    }

    /// At boot, with settings.json and run.json loaded. The first beat follows it, so an outage is
    /// said once: the next start measures from here.
    func noteDowntime(at now: Date) async {
        if let down = BrainDowntime(since: lastUp, at: now) {
            journal.log(JournalEntry(t: now, kind: .downtime).with {
                $0.outcome = down.stop
                $0.ms = down.ms
                $0.note = down.note
            })
            if down.isOutage { await log.warning(down.note) } else { await log.info(down.note) }
            if down.isOutage { await tellOwnerOfOutage(down) }
        }
        lastUp = nil
        await uptime?.beat()
    }

    /// A run was going when the brain went off: nothing watched it since. The clock is synchronized
    /// by now, so there is internet to send it over. Not sent with every alert off.
    private func tellOwnerOfOutage(_ down: BrainDowntime) async {
        guard let record = runRecord, settings.alerts.anyOn else { return }
        let plugged = CP_PLUGGED_PHASES.contains(record.track.phase)
        await pushNotice(CpAlertContent(
            title: "Hearth is back",
            body: "Hearth was offline \(BrainDowntime.words(down.ms)); "
                + (plugged ? "check your car's charging" : "your place in line may be gone"),
            id: "hearth.offline"))
    }
}
