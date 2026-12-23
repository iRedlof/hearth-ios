import Foundation
import HearthCore

// Auto (spec §5.3): each map reading during a run feeds the shared engine, `cpAutoDecide`, with
// the run's `CpRun`, exactly as the iPhone's `CpStateStore.autoTick` does, and its accept and
// snooze steps run through the action executor (`perform`) as requests of source `auto`.
//
// Safety rules (Global Constraints, Review Focus 1 and 4):
// - No step while watch-only is on, while an owner command waits (a manual command pauses Auto's
//   pending step), with no live session, or for a queue outside the saved location.
// - Before an accept or snooze is sent, the offer is kept in run.json as answered
//   (`AnsweredOffer`: charger, port, start) and the run is parked on it (`cpRecordAutoFailure`).
//   Auto never sends the same action for a matching offer again in that run, whatever phases
//   come between or whatever parts a reading leaves out, and a restart mid-step does not repeat
//   it; the next reading decides. The send itself goes only to the very offer decided on
//   (`BrainCommand.offer`: the preflight must show the same `sameTargetKey`).
// - A step that may have reached ChargePoint and failed (refused or uncertain) is never retried
//   for that offer (the iPhone's `parkAutomaticFailure`). One that never left the brain, or was
//   refused with a 401 (nothing happened), is tried
//   again at the next reading, at most `RunPolicy.unsentLimit` times.
// - An offer for an excluded charger (0.3.6) is never accepted and never left: the owner is told
//   once per offer and it lapses (`excludedOffer`).
// - Runs only inside the loop's step, under the gate.
extension AccountRuntime {
    /// Feeds the newest reading to the run: its end rules, then Auto.
    func advanceRun() async {
        guard let observation = auto.pending else { return }
        auto.pending = nil
        guard let record = runRecord else { return }
        let now = clock.now()
        await pushAfterReading(observation.identity)
        if let why = runOver(record, observation.identity, at: now) {
            // QA-07: a session that went straight out of line never showed `PENDING_PLUG_OUT`.
            if why == Self.chargingFinished { await tellChargingDone(observation.identity) }
            return await finishRun(why)
        }
        // A restored run not yet borne out by a reading takes no step.
        guard auto.verifiedRun == record.startedAt else { return }
        guard await trackLine(observation, started: record.startedAt, at: now) else { return }
        // Auto off: the owner answers, and is told of each offer (QA-01).
        guard runRecord?.run.armed == true else {
            return await tellOfferWithAutoOff(observation.identity, started: record.startedAt)
        }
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
        if let device = excludedOffer(identity) {
            // Never accepted, never left: the owner is told once and the offer lapses.
            if changed { _ = await keepRun(started: started) { [run] _ in run } }
            await tellExcludedOffer(device, identity)
            return
        }
        var snoozesLeft: Int?
        if CP_HELD.contains(identity.phase), !run.snoozeUsed {
            // The hold's own count only (Android `cpSnoozesNow`: an offer's is never carried in).
            // Unknown (nil) is not 0: the engine tries the snooze, whose preflight re-read must
            // not show an explicit 0 before anything is sent (`cpPermits`, QA-104). A snooze
            // ChargePoint then refuses is a failed snooze: Drive now, once.
            snoozesLeft = await readSnoozesLeft(for: identity)
            // The detail read suspended: the gates are checked again before deciding.
            guard await autoMayStep(observation) else { return }
        }
        var step = cpAutoDecide(run, state: identity.phase, untilMs: identity.deadlineMs, snoozesLeft: snoozesLeft,
                                charging: identity.sessionID != nil, now: epochMs(now),
                                acceptMarginMs: settings.acceptMode.marginMs,
                                chargerKnown: cpChargerKnown(deviceId: identity.deviceID, port: identity.port))
        let speed = fullSpeedStep(step, run: run, identity, now: now)
        step = speed.step
        switch step {
        case .accept, .snooze:
            if changed, !(await keepRun(started: started, { [run] _ in run })) { return }
            let action = if case .accept = step { "accept" } else { "snooze" }
            if runRecord?.hasAnswered(action, identity, at: now) == true {
                await noteSkip("this offer was already answered (\(action))")
                if case .snooze = step {
                    // A hold Auto may not snooze: decided as with no snooze left (drive now, once).
                    let fallback = cpAutoDecide(run, state: identity.phase, untilMs: identity.deadlineMs, snoozesLeft: 0,
                                                charging: false, now: epochMs(now))
                    if case .alert(let alert, let updated) = fallback,
                       await keepRun(started: started, { _ in updated }) {
                        if alert == .driveNow {
                            await tellDriveNow(identity, noSnoozesLeft: false)
                        } else {
                            await autoAlert(alert, identity)
                        }
                    }
                } else {
                    await tellOwnersTurn(run, started: started, identity)
                }
                return
            }
            await act(step, run: run, started: started, on: identity, speedNote: speed.note)
        case .alert(let alert, let updated):
            guard await keepRun(started: started, { _ in updated }) else { return }
            if alert == .driveNow, let told = auto.driveToldFor, told == identity.deadlineMs {
                // QA-20: told with the accept a moment ago; one alert for one event.
                return await log.info("Auto: Drive now for this hold went with the accept; not told again")
            }
            // The engine's Drive now: the hold has no snooze left (the pass spent, or a count of 0).
            if alert == .driveNow { return await tellDriveNow(identity, noSnoozesLeft: true) }
            await autoAlert(alert, identity)
        case .done:
            run.armed = false
            if await keepRun(started: started, { [run] _ in run }) { await autoAlert(.done, identity) }
        case .wakeAt(let ms):
            if let schedule { self.schedule = schedule.withNextMap(min(schedule.nextMap, Self.date(ms: ms))) }
            // The offer is announced once, when the accept is first scheduled (iPhone parity); one
            // Auto may not accept is announced as the owner's turn instead.
            if identity.phase == "ACCEPT_PENDING", !run.offerPushed, runRecord?.hasAnswered("accept", identity, at: now) == true {
                await tellOwnersTurn(run, started: started, identity)
            } else if identity.phase == "ACCEPT_PENDING", !run.offerPushed {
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

    /// The gates in front of every step: an owner command waiting, then the one predicate the
    /// published Auto owner uses too (`autoWouldActSkip`, F-83a). Logs a skip once, when its
    /// reason changes.
    private func autoMayStep(_ observation: CpObservation) async -> Bool {
        let skip: String? = if actsAllowed, !auto.ownerPending.isEmpty {
            "an owner command is waiting"
        } else {
            await autoWouldActSkip(observation.identity, at: clock.now())
        }
        await noteSkip(skip)
        return skip == nil
    }

    private func noteSkip(_ skip: String?) async {
        guard skip != auto.lastSkip else { return }
        auto.lastSkip = skip
        if let skip { await log.info("Auto takes no step: \(skip)") }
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
    /// they could not be read (no usable token, or no good reply): that is remembered for the
    /// offer too, so the read is not repeated at every reading. A 401 whose `lapse` signs in again
    /// is read once more on the new session, as `lapse` promises its caller.
    private func readSnoozesLeft(for identity: CpObservedIdentity) async -> Int? {
        let key = identity.sameTargetKey
        if let kept = auto.snoozes, kept.target == key { return kept.value }
        var left: Int?
        if let segment = identity.token.flatMap(cpTokenPathSegment) {
            var detail = await read(.snoozeDetail(encodedToken: segment))
            // One retry only: a second 401 is not signed in for again (the next map read decides).
            if detail == .unauthorized, await lapse(.portal) { detail = await read(.snoozeDetail(encodedToken: segment)) }
            if case .ok(_, let body) = detail {
                noteOfferDetail(body, for: identity)
                left = cpSnoozesFrom(body)
                if left == nil { await logUncountedDetail(body, by: "Auto") }
            }
        }
        if left == nil { await log.info("Auto couldn't read the snoozes left for this hold; deciding without them") }
        auto.snoozes = AutoState.ForTarget(target: key, value: left)
        return left
    }

    /// A snooze detail reply that carried no count, logged by its shape only
    /// (`cpSnoozeDetailShape`: key paths and value types, never a value or the token), so the next
    /// "Check snoozes" shows what ChargePoint sent.
    func logUncountedDetail(_ body: String, by reader: String) async {
        await log.warning("snooze detail has no count (\(reader)): \(cpSnoozeDetailShape(body))")
    }

    // MARK: - Full speed only

    /// Test seam: turns "Full speed only" on or off for this runtime (`FullSpeedPolicy`).
    func setFullSpeedEnabled(_ on: Bool) { fullSpeedEnabled = on }

    /// Full speed only (0.3.9, rule 6): an offer on a shared charger whose other port is in use is
    /// snoozed instead while snoozes are left (Auto's own snooze unspent and ChargePoint's count
    /// known above 0); with none left it is accepted as the engine decided, with the note. Ruling:
    /// a slow charge beats losing the place. An unknown count is no snooze left HERE (QA-104 kept
    /// it so): Full speed decides to trade an offer for a snooze only on ChargePoint's own count.
    /// Once decided, the snooze's admission re-read refuses it only on an explicit 0 (`cpPermits`,
    /// QA-104); a snooze ChargePoint refuses is accepted at once. Any other step, or the setting
    /// off, is left as it is.
    ///
    /// Rulings F-41 and F-42: a snooze attempt starts only while it fits in the box
    /// (`FullSpeedPolicy.attemptFits`: its worst case before `deadline − acceptWorst`); else the
    /// offer is accepted now. An offer with no deadline has no box: accepted now, "couldn't snooze".
    func fullSpeedStep(_ step: CpAutoStep, run: CpRun, _ identity: CpObservedIdentity, now: Date)
        -> (step: CpAutoStep, note: CpAlertContent?) {
        // F-44: disabled, Auto follows the Accept offers mode exactly, whatever the setting says.
        guard fullSpeedEnabled, settings.fullSpeedOnly, let about = slowOfferKw(identity) else { return (step, nil) }
        let key = identity.sameTargetKey
        let left = auto.snoozes.flatMap { $0.target == key ? $0.value : nil } ?? 0
        let gaveUp = auto.fullSpeedGaveUp == key
        let note = Self.slowAccepted(about, noneLeft: left <= 0)
        switch step {
        case .accept, .wakeAt:
            if !gaveUp, !run.snoozeUsed, left > 0, fullSpeedOutOfTime(identity, now: now) {
                // F-42: no room in the box for a snooze attempt (or no deadline): accept now.
                auto.fullSpeedGaveUp = key
                return (.accept(run), Self.slowAccepted(about, noneLeft: false))
            }
            guard !run.snoozeUsed, left > 0, !gaveUp else {
                // An offer with no deadline Full speed gave up on: accept now.
                if gaveUp, identity.deadlineMs == nil { return (.accept(run), note) }
                // Full speed no longer applies: the engine's own accept, at the accept mode's time.
                guard case .accept = step else { return (step, nil) }
                return (step, note)
            }
            let kw = cpKwText(about)
            var spent = run
            spent.snoozeUsed = true
            return (.snooze(spent), CpAlertContent(title: "Snoozed: other port in use (about \(kw) kW)",
                                                   body: "Back in line about an hour. Still automating.",
                                                   id: "cp.snoozed"))
        default:
            return (step, nil)
        }
    }

    /// Whether a Full-speed snooze attempt no longer fits in the box (F-42): no deadline, or less
    /// than `acceptWorst + snoozeAttemptWorst` before it.
    func fullSpeedOutOfTime(_ identity: CpObservedIdentity, now: Date) -> Bool {
        guard let ms = identity.deadlineMs else { return true }
        return !FullSpeedPolicy.attemptFits(deadline: Self.date(ms: ms), now: now)
    }

    /// "Accepted at about 3.3 kW: no snoozes left" when the count really is 0 or unknown, else
    /// "Accepted at about 3.3 kW: couldn't snooze" (ruling F-39).
    static func slowAccepted(_ about: Double, noneLeft: Bool) -> CpAlertContent {
        CpAlertContent(title: "Accepted at about \(cpKwText(about)) kW: " + (noneLeft ? "no snoozes left" : "couldn't snooze"),
                       body: "The other port is in use.", id: "cp.accepted")
    }

    /// A Full-speed snooze did not land: ChargePoint refused it or did not confirm it, or its
    /// re-read showed no snooze left (0, or no count). The offer is accepted at once, with the
    /// note, and never snoozed again (`fullSpeedGaveUp`). Never "Drive now": nothing holds a spot yet. The accept's
    /// own preflight re-reads the offer, so a snooze that did land is never answered twice.
    private func acceptAfterFullSpeedSnooze(started: Date, on identity: CpObservedIdentity, noneLeft: Bool) async {
        auto.fullSpeedGaveUp = identity.sameTargetKey
        guard identity.phase == "ACCEPT_PENDING", let run = runRecord?.run, run.armed,
              runRecord?.startedAt == started, let about = slowOfferKw(identity) else { return }
        await log.info("Auto: the Full-speed snooze did not land; accepting instead")
        await act(.accept(run), run: run, started: started, on: identity, speedNote: Self.slowAccepted(about, noneLeft: noneLeft))
    }

    /// Full speed gave up on this offer after its unsent tries (ruling F-39): the park `settle`
    /// left is lifted, so the engine decides the offer again as with Full speed off.
    private func stopFullSpeed(started: Date, on identity: CpObservedIdentity) async {
        auto.fullSpeedGaveUp = identity.sameTargetKey
        auto.unsent = nil
        auto.parkedTarget = nil
        await log.info("Auto: Full speed couldn't snooze this offer; accepting it as usual instead")
        _ = await keepRun(started: started) { cpAfterManual($0, .accept, true) }
    }

    // MARK: - The step

    /// Runs an accept or snooze step as a request of source `auto`, through `perform` (its
    /// preflight re-read checks the offer is still the one decided on).
    private func act(_ step: CpAutoStep, run: CpRun, started: Date, on identity: CpObservedIdentity,
                     speedNote: CpAlertContent? = nil) async {
        let kind: BrainCommandKind = if case .accept = step { .accept } else { .snooze }
        let target = CommandTarget(phase: identity.phase,
                                   stationIds: identity.stationIDs.isEmpty ? nil : identity.stationIDs,
                                   deviceId: identity.deviceID.map(TargetPart.value) ?? .unchecked)
        let command = BrainCommand(requestId: UUID(), source: .auto, kind: kind,
                                   minutes: kind == .snooze ? CP_AUTO_SNOOZE_SECONDS / 60 : nil, target: target,
                                   offer: identity)
        do {
            guard try await acceptCommand(command) else { return }
        } catch {
            // Every step is a request row; without one nothing is sent (the next reading tries again).
            await log.error("Auto's \(kind.rawValue) could not be recorded (\(error)); nothing was sent")
            return
        }
        let parked = cpRecordAutoFailure(run, identity.phase, identity.deadlineMs, AutoNotes.inFlight)
        let answered = AnsweredOffer(action: kind.rawValue, identity: identity)
        guard await keepRecord(started: started, { $0.with(run: parked).answering(answered) }) else {
            let outcome = RequestOutcome.failed(AutoNotes.notSaved)
            await finishRequest(command.requestId, outcome)
            return
        }
        auto.parkedTarget = identity.sameTargetKey
        // Auto's step is one act, as an owner's command is.
        let outcome = await CpLane.act(CpLane.actKind(command.kind) ?? .accept) { await perform(command) }
        let sent = actionCallSent
        let reread = actionPreflight
        // Parked on the offer the call answered (the same one, by the preflight's own check).
        let answeredOffer = reread ?? identity
        await finishRequest(command.requestId, outcome)
        await tellOutcome(command, outcome)
        let gaveUp = await settle(step, before: run, parked: parked, started: started, answered: answered,
                                  on: sent ? answeredOffer : identity, outcome: outcome, sent: sent)
        let told = sent ? answeredOffer : identity
        if kind == .snooze, speedNote != nil, case .failed(let note) = outcome {
            // Full speed only: a snooze ChargePoint refused, or one its re-read showed no snooze
            // left for (0, or no count), never costs the place: accept at once. Anything else that
            // never left (a failed re-read, the gate's hold, an owner command first, signed out)
            // is retried quietly at the next reading, Full speed still in force.
            let noneLeft = note == ActionNotes.notOpen(.snooze) && reread?.sameTargetKey == identity.sameTargetKey
            if sent || noneLeft {
                return await acceptAfterFullSpeedSnooze(started: started, on: identity, noneLeft: noneLeft)
            }
            // Ruling F-42: the box is spent (the attempt ran long): accept in this same step, so
            // no later wake or reading can delay it.
            if fullSpeedOutOfTime(identity, now: clock.now()) {
                return await acceptAfterFullSpeedSnooze(started: started, on: identity, noneLeft: false)
            }
            // Ruling F-39: after the quiet retries, Full speed stops applying to this offer and
            // Auto's own accept resumes, at the accept mode's time. A slow charge beats losing
            // the place.
            if gaveUp { await stopFullSpeed(started: started, on: identity) }
            return
        }
        if kind == .snooze, case .failed(let note) = outcome,
           sent || gaveUp || (note == ActionNotes.notOpen(.snooze) && reread?.sameTargetKey == identity.sameTargetKey) {
            await driveNowAfterFailedSnooze(started: started, on: told)
        } else {
            await pushStepOutcome(kind, outcome, sent: sent, gaveUp: gaveUp, on: told, speedNote: speedNote)
        }
    }

    /// An Auto snooze that did not land: sent and refused or unconfirmed (never sent again:
    /// `settle` parks it), given up on after its re-read kept failing, or refused by that re-read
    /// on the very hold it was decided on (ChargePoint said 0 left). As on Android
    /// (`postFailedNote`), the hold is the owner's to use: Drive now, once, never "Couldn't do
    /// it", and no more snooze tries (`drivePushed` keeps the engine idle for the hold).
    private func driveNowAfterFailedSnooze(started: Date, on identity: CpObservedIdentity) async {
        guard runRecord?.run.drivePushed == false else { return }
        let kept = await keepRun(started: started) { current in
            var next = current
            next.drivePushed = true
            return next
        }
        if kept { await tellDriveNow(identity, noSnoozesLeft: false) }
    }

    /// The run after the step, merged as the iPhone merges a late Auto result
    /// (`cpMergeAutoResult`) onto the run as it is now. Returns whether Auto gave up on the offer
    /// after `RunPolicy.unsentLimit` steps that sent nothing.
    @discardableResult
    private func settle(_ step: CpAutoStep, before run: CpRun, parked: CpRun, started: Date, answered: AnsweredOffer,
                        on identity: CpObservedIdentity, outcome: RequestOutcome, sent: Bool) async -> Bool {
        var gaveUp = false
        let key = identity.sameTargetKey
        let phase = identity.phase, deadline = identity.deadlineMs
        auto.parkedTarget = key
        let change: (RunRecord) -> RunRecord
        switch outcome {
        case .finished:
            auto.unsent = nil
            // Android's Snooze step: the snooze was sent from this phase (`CP_ACT_SNOOZE`).
            let snoozed = if case .snooze = step { true } else { false }
            change = {
                let next = $0.with(run: cpRecordAutoFailure(cpMergeAutoResult(parked, $0.run, step, true), phase, deadline,
                                                            AutoNotes.acted))
                return snoozed ? next.with(track: Self.snoozedFrom(next.track)) : next
            }
        case .failed(let note) where sent:
            auto.unsent = nil
            // The owner is told by the request's own alert (`tellOutcome`). An unconfirmed send keeps
            // its own reason, so turning Auto on again never clears it (`resumed`).
            let reason = note == ActionNotes.uncertain ? AutoNotes.uncertain : AutoNotes.noRetry
            // A snooze that may have reached ChargePoint was sent from this phase (`CP_ACT_SNOOZE`).
            let snoozed = if case .snooze = step, note == ActionNotes.uncertain { true } else { false }
            change = {
                let next = $0.with(run: cpRecordAutoFailure($0.run, phase, deadline, reason))
                return snoozed ? next.with(track: Self.snoozedFrom(next.track)) : next
            }
        case .failed(let note):
            // Nothing reached ChargePoint (never sent, or refused with a 401): the offer was not
            // answered after all.
            let counted = ![ActionNotes.watchOnly, ActionNotes.ownerFirst].contains(note)
            let tries = (auto.unsent?.target == key ? auto.unsent?.value ?? 0 : 0) + (counted ? 1 : 0)
            auto.unsent = AutoState.ForTarget(target: key, value: tries)
            if tries >= RunPolicy.unsentLimit {
                gaveUp = true
                await log.warning("Auto stops trying this offer: \(tries) steps ended with nothing sent")
                change = { $0.with(run: cpRecordAutoFailure($0.run, phase, deadline, AutoNotes.noRetry)) }
            } else {
                // Back to the run as it was, so the next reading decides. A watch-only refusal, or
                // giving way to an owner command, does not count toward the limit.
                auto.parkedTarget = nil
                change = { current in
                    var next = run
                    next.armed = current.run.armed && run.armed
                    return current.with(run: next).unanswering(answered)
                }
            }
        }
        // Merged onto the run as it is at its turn to write; nothing when that run has ended.
        _ = await keepRecord(started: started, change)
        return gaveUp
    }

    // MARK: - Alerts

    /// An offer Auto may not answer (it may be one already answered) is still the owner's turn:
    /// they are told once per offer, with the engine's one-shot guard (`offerPushed`, as
    /// `cpOfferHeadsUp`), when the offer alerts are on.
    private func tellOwnersTurn(_ run: CpRun, started: Date, _ identity: CpObservedIdentity) async {
        guard identity.phase == "ACCEPT_PENDING", !run.offerPushed else { return }
        var pushed = run
        pushed.offerPushed = true
        guard await keepRun(started: started, { [pushed] _ in pushed }) else { return }
        let alert: CpAlert = run.snoozeUsed ? .secondOffer : .offer
        guard cpAlertAllowed(alert, prefs: settings.alerts.cpPrefs) else { return }
        actionAlert = AutoNotes.ownersTurn
        await log.info("Auto alert: \(AutoNotes.ownersTurn)")
        let by = alertSubjects(identity).by
        await pushAlert(alert, CpAlertContent(title: "Your turn", body: "Accept it in the app by \(by).",
                                              id: alert == .secondOffer ? "cp.second" : "cp.offer"))
    }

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
        await pushAlert(alert, content)
    }

    /// Drive now, in the shared words (`cpDriveNowAlert`), in place of the accept's alert.
    /// `noSnoozesLeft`: that is why (the pass is spent, or ChargePoint's count is 0); not after a
    /// snooze that failed or one already answered. Always sent.
    private func tellDriveNow(_ identity: CpObservedIdentity, noSnoozesLeft: Bool) async {
        let subjects = alertSubjects(identity)
        let content = cpDriveNowAlert(charger: subjects.who, by: subjects.by, noSnoozesLeft: noSnoozesLeft)
        let text = "\(content.title): \(content.body)"
        actionAlert = text
        await log.info("Auto alert: \(text)")
        await pushAlert(.driveNow, content)
    }

    /// Auto's step ended: accepted or snoozed (as the iPhone tells it after its own step), or it
    /// failed and the owner must act: the step was sent and refused, or Auto gave up on an offer it
    /// could not send to (`gaveUp`). A step that sent nothing is tried again first, in silence. A
    /// snooze that failed is told as Drive now instead (`driveNowAfterFailedSnooze`).
    private func pushStepOutcome(_ kind: BrainCommandKind, _ outcome: RequestOutcome, sent: Bool, gaveUp: Bool,
                                 on identity: CpObservedIdentity, speedNote: CpAlertContent? = nil) async {
        let alert: CpAlert
        switch outcome {
        case .finished: alert = kind == .accept ? .accepted : .snoozed
        case .failed where sent || gaveUp: alert = .failed
        case .failed: return
        }
        if case .finished = outcome, let speedNote {
            // Full speed only (0.3.9): the owner is told why, in the plan's words.
            actionAlert = speedNote.title
            await log.info("Auto alert: \(speedNote.title)")
            guard cpAlertAllowed(alert, prefs: settings.alerts.cpPrefs) else { return }
            return await pushAlert(alert, speedNote)
        }
        if kind == .accept, case .finished = outcome, let hold = holdWithNoSnoozeLeft() {
            // QA-20: with the pass spent, the hold's next step is always Drive now (the engine, at
            // the next reading, a second later in production). Told once, now, instead of
            // "Accepted … I'll take the next step" followed by Drive now.
            auto.driveToldFor = hold.deadlineMs
            return await tellDriveNow(hold, noSnoozesLeft: true)
        }
        guard cpAlertAllowed(alert, prefs: settings.alerts.cpPrefs) else { return }
        let subjects = alertSubjects(auto.lastIdentity ?? identity)
        await pushAlert(alert, cpAlertContent(alert, who: subjects.who, by: subjects.by))
    }

    /// The hold the accept's confirmation read shows, when Auto will not snooze it: the run's pass
    /// is spent (`snoozeUsed`) and no Drive now has gone for it yet. Nil otherwise (a snooze may
    /// still follow, or the hold is not read yet): "Accepted" is told as before.
    private func holdWithNoSnoozeLeft() -> CpObservedIdentity? {
        guard let run = runRecord?.run, run.armed, run.snoozeUsed, !run.drivePushed,
              let hold = auto.lastIdentity, CP_HELD.contains(hold.phase), hold.deadlineMs != nil else { return nil }
        return hold
    }

    /// The track after a snooze sent from its phase (Android `lastAct = CP_ACT_SNOOZE`).
    static func snoozedFrom(_ track: RunTrack) -> RunTrack {
        var next = track
        next.lastAct = CP_ACT_SNOOZE
        return next
    }

    /// The track after a Leave was sent for the run (`CP_ACT_LEAVE`).
    static func leftFrom(_ track: RunTrack) -> RunTrack {
        var next = track
        next.lastAct = CP_ACT_LEAVE
        return next
    }

    static func charging(_ identity: CpObservedIdentity) -> Bool {
        identity.sessionID != nil || identity.phase == "CHARGING"
    }

    static func date(ms: Int64) -> Date {
        Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
    }
}
