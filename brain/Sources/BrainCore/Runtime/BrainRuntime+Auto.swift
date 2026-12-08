import Foundation
import HearthCore

// Auto (spec §5.3): each map reading during a run feeds the shared engine, `cpAutoDecide`, with
// the run's `CpRun`, exactly as the iPhone's `CpStateStore.autoTick` does, and its accept and
// snooze steps run through the action executor (`perform`) as requests of source `auto`.
//
// Safety rules (Global Constraints, Review Focus 1 and 4):
// - No step while watch-only is on, while an owner command waits (a manual command pauses Auto's
//   pending step), with no live session, or for a queue outside the saved location.
// - Before an accept or snooze is sent, the run is parked on that offer in run.json
//   (`cpRecordAutoFailure`): a restart mid-step finds it parked and does not repeat the step
//   blindly; the next reading decides. After a confirmed step it stays parked on that offer, so
//   one offer is never accepted twice, even while ChargePoint still shows it.
// - A step that may have reached ChargePoint and failed (refused or uncertain) is never retried
//   for that offer (the iPhone's `parkAutomaticFailure`). One that never left the brain is tried
//   again at the next reading, at most `RunPolicy.unsentLimit` times.
// - Runs only inside the loop's step, under the gate.
extension BrainRuntime {
    /// Feeds the newest reading to the run: its end rules, then Auto.
    func advanceRun() async {
        guard let observation = auto.pending else { return }
        auto.pending = nil
        guard let record = runRecord else { return }
        let now = clock.now()
        if let why = runOver(record, observation.identity, at: now) { return await finishRun(why) }
        await autoStep(observation, at: now)
    }

    private func autoStep(_ observation: CpObservation, at now: Date) async {
        guard let started = runRecord?.startedAt, var run = runRecord?.run, run.armed else { return }
        guard await autoMayStep(observation) else { return }
        let identity = observation.identity
        var changed = false
        // A fresh offer episode re-arms the one-shot "your turn" alert (as on the iPhone).
        if identity.phase != "ACCEPT_PENDING", run.offerPushed {
            run.offerPushed = false
            changed = true
        }
        if unpark(&run, for: identity) { changed = true }
        var snoozesLeft: Int?
        if CP_HELD.contains(identity.phase), !run.snoozeUsed {
            guard let left = await readSnoozesLeft(for: identity) else { return }
            // The detail read suspended: the gates are checked again before deciding.
            guard await autoMayStep(observation) else { return }
            snoozesLeft = left.value
        }
        let step = cpAutoDecide(run, state: identity.phase, untilMs: identity.deadlineMs, snoozesLeft: snoozesLeft,
                                charging: identity.sessionID != nil, now: epochMs(now),
                                acceptMarginMs: settings.acceptMode.marginMs,
                                chargerKnown: cpChargerKnown(deviceId: identity.deviceID, port: identity.port))
        switch step {
        case .accept, .snooze:
            if changed, !(await keepRun(started: started, { [run] _ in run })) { return }
            await act(step, run: run, started: started, on: identity)
        case .alert(let alert, let updated):
            if await keepRun(started: started, { _ in updated }) { await autoAlert(alert, identity) }
        case .done:
            run.armed = false
            if await keepRun(started: started, { [run] _ in run }) { await autoAlert(.done, identity) }
        case .wakeAt(let ms):
            if let schedule { self.schedule = schedule.withNextMap(min(schedule.nextMap, Self.date(ms: ms))) }
            // The offer is announced once, when the accept is first scheduled (iPhone parity).
            if identity.phase == "ACCEPT_PENDING", !run.offerPushed {
                run.offerPushed = true
                if await keepRun(started: started, { [run] _ in run }) {
                    await autoAlert(run.snoozeUsed ? .secondOffer : .offer, identity)
                }
            } else if changed {
                _ = await keepRun(started: started) { [run] _ in run }
            }
        case .idle:
            if changed { _ = await keepRun(started: started) { [run] _ in run } }
        }
    }

    /// The gates in front of every step. Logs a skip once, when its reason changes.
    private func autoMayStep(_ observation: CpObservation) async -> Bool {
        let skip: String? = if !actsAllowed {
            "watch-only is on"
        } else if !auto.ownerPending.isEmpty {
            "an owner command is waiting"
        } else if !session.isLive {
            "not signed in"
        } else if !Self.charging(observation.identity),
                  !(settings.location.map { Self.withinLocation(observation.identity, $0) } ?? false) {
            // Charging needs no location: the engine's only step then is `.done` (no call).
            "the queue is not at the saved location"
        } else {
            nil
        }
        if skip != auto.lastSkip {
            auto.lastSkip = skip
            if let skip { await log.info("Auto takes no step: \(skip)") }
        }
        return skip == nil
    }

    /// Clears a park that no longer applies: the reading shows another phase or another offer
    /// (the iPhone clears it when the target changes). Returns whether `run` changed.
    private func unpark(_ run: inout CpRun, for identity: CpObservedIdentity) -> Bool {
        guard !run.failedState.isEmpty else { return false }
        let otherOffer = auto.parkedTarget.map { $0 != identity.sameTargetKey } ?? false
        guard run.failedState != identity.phase || otherOffer else { return false }
        run = cpAfterManual(run, .accept, true)
        auto.parkedTarget = nil
        return true
    }

    /// The snoozes left on a held offer (`get_notification_detail`), read once per offer. Nil when
    /// they could not be read: Auto takes no step at this reading.
    private func readSnoozesLeft(for identity: CpObservedIdentity) async -> AutoState.ForTarget<Int?>? {
        let key = identity.sameTargetKey
        if let kept = auto.snoozes, kept.target == key { return kept }
        guard let token = identity.token, CpActionCall.isPathSafe(token) else { return nil }
        let detail = await read(.snoozeDetail(offerToken: token))
        if detail == .unauthorized {
            _ = await lapse(.portal)
            return nil
        }
        guard case .ok(_, let body) = detail else { return nil }
        let read = AutoState.ForTarget(target: key, value: cpSnoozesFrom(body))
        auto.snoozes = read
        return read
    }

    // MARK: - The step

    /// Runs an accept or snooze step as a request of source `auto`, through `perform` (its
    /// preflight re-read checks the offer is still the one decided on).
    private func act(_ step: CpAutoStep, run: CpRun, started: Date, on identity: CpObservedIdentity) async {
        let kind: BrainCommandKind = if case .accept = step { .accept } else { .snooze }
        let target = CommandTarget(phase: identity.phase,
                                   stationIds: identity.stationIDs.isEmpty ? nil : identity.stationIDs,
                                   deviceId: identity.deviceID)
        let command = BrainCommand(requestId: UUID(), source: .auto, kind: kind,
                                   minutes: kind == .snooze ? CP_AUTO_SNOOZE_SECONDS / 60 : nil, target: target)
        do {
            guard try await acceptCommand(command) else { return }
        } catch {
            // Every step is a request row; without one nothing is sent (the next reading tries again).
            await log.error("Auto's \(kind.rawValue) could not be recorded (\(error)); nothing was sent")
            return
        }
        let parked = cpRecordAutoFailure(run, identity.phase, identity.deadlineMs, AutoNotes.inFlight)
        guard await keepRun(started: started, { _ in parked }) else {
            let outcome = RequestOutcome.failed(AutoNotes.notSaved)
            await finishRequest(command.requestId, outcome)
            return
        }
        auto.parkedTarget = identity.sameTargetKey
        let outcome = await perform(command)
        let sent = actionCallSent
        await finishRequest(command.requestId, outcome)
        await tellOutcome(command, outcome)
        await settle(step, before: run, parked: parked, started: started, on: identity, outcome: outcome, sent: sent)
    }

    /// The run after the step, merged as the iPhone merges a late Auto result
    /// (`cpMergeAutoResult`) onto the run as it is now.
    private func settle(_ step: CpAutoStep, before run: CpRun, parked: CpRun, started: Date,
                        on identity: CpObservedIdentity, outcome: RequestOutcome, sent: Bool) async {
        let key = identity.sameTargetKey
        let phase = identity.phase, deadline = identity.deadlineMs
        let change: (CpRun) -> CpRun
        switch outcome {
        case .finished:
            auto.unsent = nil
            change = { cpRecordAutoFailure(cpMergeAutoResult(parked, $0, step, true), phase, deadline, AutoNotes.acted) }
        case .failed where sent:
            auto.unsent = nil
            // The owner is told by the request's own alert (`tellOutcome`).
            change = { cpRecordAutoFailure($0, phase, deadline, AutoNotes.noRetry) }
        case .failed:
            let tries = (auto.unsent?.target == key ? auto.unsent?.value ?? 0 : 0) + 1
            auto.unsent = AutoState.ForTarget(target: key, value: tries)
            if tries >= RunPolicy.unsentLimit {
                await log.warning("Auto stops trying this offer: \(tries) steps ended with nothing sent")
                change = { cpRecordAutoFailure($0, phase, deadline, AutoNotes.noRetry) }
            } else {
                // Nothing left the brain: back to the run as it was, so the next reading decides.
                auto.parkedTarget = nil
                change = { current in
                    var next = run
                    next.armed = current.armed && run.armed
                    return next
                }
            }
        }
        // Merged onto the run as it is at its turn to write; nothing when that run has ended.
        _ = await keepRun(started: started, change)
    }

    // MARK: - Alerts

    /// Tells the owner what Auto did or wants, in the iPhone's words (`cpAlertContent`), when the
    /// alert preferences allow it. Phase 2 has no push: it is the snapshot's alert, and logged.
    private func autoAlert(_ alert: CpAlert, _ identity: CpObservedIdentity) async {
        guard cpAlertAllowed(alert, prefs: settings.alerts.cpPrefs) else { return }
        let who = spot?.offerCharger ?? "your charger"
        let by = identity.deadlineMs.map { ActionAlerts.clockTime(Self.date(ms: $0), in: config.timeZone) }
            ?? "the deadline"
        let content = cpAlertContent(alert, who: who, by: by)
        let text = "\(content.title): \(content.body)"
        actionAlert = text
        await log.info("Auto alert: \(text)")
    }

    static func charging(_ identity: CpObservedIdentity) -> Bool {
        identity.sessionID != nil || identity.phase == "CHARGING"
    }

    static func date(ms: Int64) -> Date {
        Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
    }
}
