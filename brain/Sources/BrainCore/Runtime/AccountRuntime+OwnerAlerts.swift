import Foundation
import HearthCore

// The alerts for a run the owner answers themselves (Auto off), in the words the brain, the iPhone
// and Android share (`cpOfferYoursAlert`). Auto's own announcements stay in AccountRuntime+Auto.
// Nothing here calls ChargePoint: the snoozes left are the ones the phone view already read for
// the offer (`AutoState.snoozes`). Runs under the gate, from `advanceRun`.
extension AccountRuntime {
    /// QA-01 (2026-12-16): an offer during a run Auto is off for is the owner's to answer. They
    /// are told once per offer (`CpRun.offerPushed`, which the line's tracking clears for the next
    /// offer, `cpTrackPhase`), by the Live Activity when the phone has one, else by an alert push
    /// (`pushAlert`), when the offer alerts (or, after the pass, the second-offer alerts) are on.
    /// The activity and the widgets show the offer and its deadline from the same reading
    /// (`pushRunState`, `pushWidgetsIfChanged`). Watch-only does not silence it: the place is the
    /// owner's to keep, in Hearth or in ChargePoint's app.
    func tellOfferWithAutoOff(_ identity: CpObservedIdentity, started: Date) async {
        guard identity.phase == "ACCEPT_PENDING", let run = runRecord?.run, !run.armed, !run.offerPushed else { return }
        // Kept before it is told, so a restart right after never tells it twice.
        let kept = await keepRun(started: started) { current in
            var next = current
            next.offerPushed = true
            return next
        }
        guard kept else { return }
        let alert: CpAlert = run.snoozeUsed ? .secondOffer : .offer
        let subjects = alertSubjects(identity)
        let left = auto.snoozes.flatMap { $0.target == identity.sameTargetKey ? $0.value : nil }
        let content = cpOfferYoursAlert(charger: subjects.who, by: subjects.by, snoozesLeft: left,
                                        second: alert == .secondOffer)
        let text = "\(content.title): \(content.body)"
        guard cpAlertAllowed(alert, prefs: settings.alerts.cpPrefs) else {
            return await log.info("Offer with Auto off: \(text) (not sent: that alert is off)")
        }
        actionAlert = text
        await log.info("Offer alert (Auto off): \(text)")
        await pushAlert(alert, content)
    }
}
