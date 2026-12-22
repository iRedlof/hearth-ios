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
        await pushNotice(CpAlertContent(title: "Hearth is back", body: down.told(phase: record.track.phase),
                                        id: "hearth.offline"))
    }
}

extension BrainDowntime {
    /// Phases with a place in line to lose: waiting, snoozed, or offered a charger (not a hold, which
    /// is a charger already accepted).
    private static let inLine: Set<String> = ["WAITING", "PENDING", "PASS", "ACCEPT_PENDING"]

    /// What the outage may have cost a run last seen in `phase`; empty when nothing is known to be at
    /// risk: then the alert says only that Hearth is back.
    func told(phase: String) -> String {
        let offline = "Hearth was offline \(Self.words(ms)); "
        if phase == "CHARGING" { return offline + "check your car's charging" }
        return Self.inLine.contains(phase) ? offline + "your place in line may be gone" : ""
    }
}
