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

extension AccountRuntime {
    /// QA-10 (2026-12-16): an offer ran out unanswered with Auto off, and ChargePoint took you out
    /// of the line. One alert, always sent (as Auto's own "Offer missed", `BrainLineAlert`): no
    /// switch turns off losing the place. The run's end then ends the Live Activity, and the
    /// widgets get the change.
    func tellRanOutWithAutoOff() async {
        let content = cpOfferRanOutAlert(site: settings.location?.title)
        let text = "\(content.title): \(content.body)"
        actionAlert = text
        await log.info("Line alert (Auto off): \(text)")
        await pushNotice(content, onResult: placeLossTold(at: clock.now()))
    }

    /// QA-07 (2026-12-16): the session finished charging: "Charging done", once per run, whichever
    /// way it ended (`PENDING_PLUG_OUT`, or straight out of line, as on 12-14 and 12-16), when the
    /// move alerts are on. The move-by is ChargePoint's deadline for the reading, else the site's
    /// limit for the session (`PowerTrack.moveBy`), while it is ahead; else "free the charger".
    /// Not told when a reading already showed the car unplugged (`DIB_PLUG_OUT`) since it last
    /// charged: there is nothing to move. When the plug is not known (the session went straight out
    /// of line) it says "Charging finished at <charger>." with no move line (2026-12-17).
    func tellChargingDone(_ identity: CpObservedIdentity) async {
        guard runRecord != nil, !pushTrack.doneChargingTold else { return }
        pushTrack.doneChargingTold = true
        let now = clock.now()
        let deadline = identity.deadlineMs.map(Self.date(ms:))
        let moveBy = [deadline, power.moveBy, endedSessionMoveBy].compactMap { $0 }.first { $0 > now }
        // Plugged in: move the car. Not known (straight out of line): no move line (Android's rule).
        let content = pushTrack.plug == .plugged
            ? cpChargingDoneAlert(moveBy: moveBy.map { ActionAlerts.clockTime($0, in: config.timeZone) })
            : cpChargingFinishedAlert(charger: endedSessionCharger ?? chargingChargerNow ?? "your charger")
        let text = "\(content.title): \(content.body)"
        guard pushTrack.plug != .unplugged else {
            return await log.info("Charging alert: \(text) (not sent: the car was already unplugged)")
        }
        guard cpAlertAllowed(.doneCharging, prefs: settings.alerts.cpPrefs) else {
            return await log.info("Charging alert: \(text) (not sent: the move alerts are off)")
        }
        await log.info("Charging alert: \(text)")
        await pushAlert(.doneCharging, content)
    }
}

extension AccountRuntime {
    /// With Auto off, an offer went unanswered and ChargePoint kept you in line on its pass
    /// (2026-12-17). One alert, always sent, in the shared words. Auto on keeps Android's note.
    func tellOfferMissedWithAutoOff() async {
        let content = cpOfferMissedAlert(site: settings.location?.title)
        let text = "\(content.title): \(content.body)"
        actionAlert = text
        await log.info("Line alert (Auto off): \(text)")
        await pushNotice(content)
    }
}

extension AccountRuntime {
    /// The live session's charger (short name), if the newest reading names one.
    var chargingChargerNow: String? {
        phone.evidence?.reading.observation.provider.charging?.charger.map(cpChargerShort).flatMap { $0.isEmpty ? nil : $0 }
    }
}
