import Foundation
import HearthCore

// Android's lifecycle step at each reading of a run (ChargePointRepository.kt `advanceAuto`:
// `trackRun`, then its event), before Auto decides: the reading is followed (`cpTrackPhase`), an
// unseen pass is spent, an offer or hold that ran out unanswered is told, and leaving the line ends
// the run once a second reading agrees. Runs under the gate, from `advanceRun`.
extension AccountRuntime {
    /// Follows the run through `observation`. Returns whether Auto may step on this reading (it
    /// may not after a first reading out of line, nor once the run has ended).
    func trackLine(_ observation: CpObservation, started: Date, at now: Date) async -> Bool {
        let identity = observation.identity
        // An offer Auto may take: the excluded one before it is no longer the one lapsing.
        if identity.phase == "ACCEPT_PENDING", excludedOffer(identity) == nil { auto.excludedLapsing = nil }
        // Android's `line?.state` and `cpShowsOutOfQueue`: the waitlist the reply parsed to. A
        // live session is in line, as `hasWaitlist` has it: with no waitlist section, or one that
        // says NOT_QUEUED, it reads as CHARGING, and it is never a miss.
        let charging = Self.charging(identity)
        // A phase this build does not know says nothing about the line: not tracked (as `runOver`).
        if identity.phase == "UNKNOWN", !charging { return true }
        let live: String?
        if case .inLine(_, let state, _, _, _) = observation.provider.waitlist {
            live = state
        } else {
            live = charging ? "CHARGING" : nil
        }
        let nowMs = epochMs(now)
        var tracked: CpTrack?
        let kept = await keepRecord(started: started) { current in
            let step = cpTrackPhase(current.run, current.track, live: live, liveUntil: identity.deadlineMs,
                                    liveStart: identity.startMs, outOfQueue: live == nil, charging: charging,
                                    now: nowMs)
            tracked = step
            return current.with(run: step.run).with(track: step.track)
        }
        guard kept, let tracked else { return false }
        return await follow(tracked.event, after: tracked, live: live, at: now)
    }

    /// Not private: tests hand it an event.
    func follow(_ event: CpTrackEvent, after tracked: CpTrack, live: String?, at now: Date) async -> Bool {
        switch event {
        case .none:
            return true
        case .confirmOut:
            // One empty reply isn't proof: read again shortly, and that read decides.
            await log.warning("Auto: out of line after \(tracked.track.phase): confirming")
            // Never while the map host backs off (ruling R15), as `planRunReads`. With Auto off too
            // after an offer (QA-10): the owner is told at once that the offer took the place.
            if tracked.run.armed || tracked.track.phase == "ACCEPT_PENDING", freshSessionRefusals == 0,
               let schedule {
                let soon = now + TimeInterval(CP_AUTO_OUT_CONFIRM_MS) / 1000
                self.schedule = schedule.withNextMap(min(schedule.nextMap, soon))
            }
            return false
        case .awaitPlugIn(let untilMs):
            let by = ActionAlerts.clockTime(Self.date(ms: untilMs), in: config.timeZone)
            await log.info("Auto: out of line during the hold (plug in by \(by)): waiting for the plug-in, run kept")
            return false
        case .ended(let cause, let alert, let untilMs):
            await log.warning("Auto: run ended: out of line (\(cpRunEndName(cause))) alert=\(alert)")
            if alert { await lineAlert(.ended(cause), untilMs: untilMs, onResult: placeLossTold(at: now)) }
            await finishRun("out of line (\(cpRunEndName(cause)))")
            return false
        case .ranOutWithAutoOff:
            await log.warning("Auto off: run ended: out of line (offer ran out, unanswered)")
            await tellRanOutWithAutoOff()
            await finishRun("out of line (\(cpRunEndName(.offerRanOut)))")
            return false
        case .missedWithAutoOff:
            await log.warning("Auto off: MissedOffer: deadline passed unanswered, now \(live ?? "-"); still in line")
            await tellOfferMissedWithAutoOff()
            return true
        case .missed(let kind, let untilMs):
            await log.warning("Auto: \(Self.missedName(kind)): deadline passed unanswered, now \(live ?? "-")")
            // An excluded offer Auto let lapse has had its one note ("… (excluded): not accepted").
            if kind == .missedOffer, auto.excludedLapsing != nil {
                auto.excludedLapsing = nil
                await log.info("Auto: the excluded offer lapsed as meant; no missed-offer note")
                return true
            }
            await lineAlert(kind, untilMs: untilMs)
            return true
        }
    }

    /// Tells the run's phone a lifecycle note, in Android's words. These are Android's
    /// always-sent notes (`cpAutoShouldNotify`): no alert switch turns them off.
    private func lineAlert(_ alert: BrainLineAlert, untilMs: Int64?,
                           onResult: (@Sendable (Bool) async -> Void)? = nil) async {
        let by = untilMs.map { ActionAlerts.clockTime(Self.date(ms: $0), in: config.timeZone) } ?? CP_ALERT_UNKNOWN_DEADLINE
        let content = alert.content(by: by)
        let text = "\(content.title): \(content.body)"
        actionAlert = text
        await log.info("Auto alert: \(text)")
        await pushNotice(content, onResult: onResult)
    }

    private static func missedName(_ kind: BrainLineAlert) -> String {
        kind == .missedHold ? "MissedHold" : "MissedOffer"
    }
}
