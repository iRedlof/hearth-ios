import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore

/// What the preflight read found.
private enum Preflight {
    /// ChargePoint's state now (the action is permitted or not against it).
    /// `status`: the read it came from, shown in the view when the command is refused for it.
    case read(CpObservation, status: CpReadOutcome)
    /// A host answered 401: sign in again, then start over.
    case lapsed(CpHost)
    /// The state could not be read: nothing is sent.
    case failed(String)
}

// The action executor: the owner's join, leave, accept, snooze, rejoin, still and done.
//
// Safety rules (Phase 2 Global Constraints and Review Focus 2, 3, 5):
// - watch-only on (or not yet known, before boot) means no action call, ever (`actsAllowed`,
//   checked first and again right before the send);
// - an action is sent at most once per attempt, and a second attempt happens only after a 401
//   (refused, so nothing happened) and a new sign-in within the cap, with a fresh preflight;
// - an uncertain reply is never retried: it fails with CP_ACTION_UNCERTAIN and is re-read at once;
// - every ChargePoint call is a step of the request (`actionRequest`), and no step carries a
//   token, cookie or body.
extension AccountRuntime {
    /// Whether the brain may act on ChargePoint now: the kept settings are loaded, watch-only is
    /// off, and no watch-only on was asked for before boot.
    var actsAllowed: Bool { keptFilesLoaded && !pendingWatchOnlyOn && !settings.watchOnly }

    /// Records an owner command as received, with its "Received from ..." step, so it is durable
    /// before the API answers 202. Returns false when the store already has this id: the caller
    /// must not run it again. A new command from the iPhone makes it the phone a run started off
    /// the phone is pushed to (`PushCenter.noteCommand`).
    public func acceptCommand(_ command: BrainCommand) async throws -> Bool {
        let fresh = try await store.receive(id: command.requestId, source: command.source.rawValue,
                                            command: command.kind.rawValue,
                                            label: command.receivedLabel, at: clock.now())
        if fresh {
            journal.log(.request(id: command.requestId, command: command.kind.rawValue, source: command.source.rawValue,
                                 via: command.via?.rawValue, at: clock.now()))
            ownerCommandReceived(command)
        }
        if fresh, let phone = Self.phoneId(command) { await pushes.noteCommand(from: phone) }
        return fresh
    }

    /// Runs an accepted command under the gate and finishes its row: an acting command through
    /// `perform`, then what it means for the run (`followCommand`); `autoOn` / `autoOff` through
    /// `setAuto`. Auto takes no step while an owner command waits (`AutoState.ownerPending`).
    ///
    /// A stop ChargePoint took is finished outside the gate: its acknowledgement is polled for at
    /// most `stopAckLimit` (`awaitStopAck`), so the gate is held for one stopSession call only.
    public func runCommand(_ command: BrainCommand) async {
        await CpLane.working(CpLane.of(command.kind)) {
            // The whole flow, a stop's acknowledgement included, is one act.
            if let act = CpLane.actKind(command.kind) {
                await CpLane.act(act) { await runCommandOnLane(command) }
            } else {
                await runCommandOnLane(command)
            }
        }
    }

    private func runCommandOnLane(_ command: BrainCommand) async {
        let ack: Int64? = await exclusively {
            // The location a join is sent for: its run starts only while it is still the saved one.
            let location = settings.location
            stopAck = nil
            joinConfirmed = false
            // 0.3.12: the re-read after ChargePoint's answer comes after the row (`deferReRead`).
            deferReRead = true
            refusedCheckShown = false
            var outcome = BrainCommandKind.auto.contains(command.kind) ? await setAuto(command) : await perform(command)
            deferReRead = false
            if command.kind == .stop, case .finished = outcome, let ack = stopAck {
                stopAck = nil
                await reReadIfOwed()
                return ack
            }
            // Join + Auto: the run the join starts is armed before the row ends, in this one act.
            if command.kind == .joinAuto { outcome = await joinThenAuto(command, outcome, location: location) }
            // What the owner is told and the run it starts or ends come first, so the snapshot the
            // result push leads to already shows them; the re-read only adds the place.
            correction = nil
            let reReading = reReadOwed
            let preflight = actionPreflight
            await tellOutcome(command, outcome)
            // An accept's or snooze's answer is recorded on what its re-read shows, as before
            // (Auto reads the two together); every other follow-up (a run started or ended) first.
            let followsReRead = [.accept, .snooze].contains(command.kind)
            if command.kind != .joinAuto, !followsReRead { await followCommand(command, outcome, location: location) }
            if reReading { readingAfter = command.requestId }
            await finishRequest(command.requestId, outcome)
            await commandEnded(command, outcome, reReading: reReading, preflight: preflight,
                               then: followsReRead ? { await self.followCommand(command, outcome, location: location) } : nil)
            ownerCommandDone(command)
            // Not while the re-read is owed: the view is still the one from before the command.
            if reReadRetry == nil {
                await pushRunState(force: command.source == .iphone)
                await pushWidgetsIfChanged(urgent: true)
            }
            return nil
        }
        if let ack {
            let outcome = await awaitStopAck(ack, requestId: command.requestId)
            await tellOutcome(command, outcome)
            await finishRequest(command.requestId, outcome)
            ownerCommandDone(command)
            // Its end reaches the phone's widget like any command's.
            if command.source == .iphone { await pushWidgetsForResult() }
        }
        // F-90: an Auto off, a leave or a join that didn't take may have cleared the owner.
        await announceAutoLeaseIfChanged()
        wakeEarly()
    }

    /// A command's row is done: the phone hears it at once (its widget; a failure too), queued for
    /// the push loop, which sends it while the account gate is held only by the re-read. Then the
    /// owed re-read runs, the snapshot naming the request meanwhile (`readingAfter`); a confirmed
    /// action it does not bear out is corrected; and the widget hears the place it read.
    private func commandEnded(_ command: BrainCommand, _ outcome: RequestOutcome, reReading: Bool,
                              preflight: CpObservedIdentity?, then follow: (() async -> Void)?) async {
        let phone = command.source == .iphone
        // A command with no re-read to come (a failure, a refusal) pushes its end now. One with a
        // re-read pushes once, after it: live on the sandbox (2026-12-15) none of 3 result pushes
        // sent 4–5 s before their place push arrived (APNs kept only the later widget push), so a
        // separate result push only spent WidgetKit's rationed budget (0.3.13).
        if phone, !reReading { await pushWidgetsForResult(ofNewView: refusedCheckShown) }
        refusedCheckShown = false
        await afterFinishHook?(command.requestId)
        let readAt = clock.now()
        // The request stays named (`readingAfter`) until its words are final: a phone that closes
        // onto it once it is no longer named reads the accept's hold, never the words from before
        // the re-read (the race behind the flaky `theSnapshotAlertSaysHowTheActionEnded`).
        await reReadIfOwed(command, preflight: preflight, keepsNamed: true)
        await follow?()
        guard reReading, reReadRetry == nil else { return }
        defer { if readingAfter == command.requestId { readingAfter = nil } }
        if case .finished = outcome, correction == nil {
            await correctIfNotTaken(command, preflight: preflight, readAt: readAt)
        }
        // An accept's words name the hold the re-read found ("plug in by …").
        if command.kind == .accept, correction == nil { await tellOutcome(command, outcome) }
        if phone {
            if let view = phoneView(at: clock.now()) { widgetsCarry(WidgetMoment(view)) }
            await pushes.enqueueWidgets(urgent: true)
        }
    }

    /// The re-read after a confirmed action, taken at or after `readAt`, against what the action
    /// should have left: a join in line, a leave out of it, an accepted or snoozed offer gone.
    /// A re-read that failed proves nothing and corrects nothing.
    private func correctIfNotTaken(_ command: BrainCommand, preflight: CpObservedIdentity?, readAt: Date) async {
        guard let action = command.kind.action, let read = auto.lastIdentityAt, read >= readAt,
              let identity = auto.lastIdentity else { return }
        let took: Bool = switch action {
        case .join: identity.queued
        case .leave: !identity.queued
        case .accept, .snooze:
            preflight.map { identity.sameTargetKey != $0.sameTargetKey || identity.phase != $0.phase } ?? true
        default: true
        }
        guard !took else { return }
        let note = ActionNotes.didntTake(action)
        correction = BrainCorrection(requestId: command.requestId, note: note, at: clock.now())
        actionAlert = note
        await log.warning("\(command.kind.rawValue) \(command.requestId.uuidString.lowercased()): ChargePoint said yes, "
            + "but the re-read does not show it; the owner is told to try again")
        // A join that didn't take leaves no run, nor the Auto a joinAuto armed on it.
        if action == .join, runRecord != nil { await finishRun("the join didn't take") }
    }

    /// The owed re-read (`reReadOwed`), then nothing pending. `keepsNamed`: a read that went through
    /// leaves the request named; the caller clears it once the command's words are final.
    func reReadIfOwed(_ command: BrainCommand? = nil, preflight: CpObservedIdentity? = nil,
                      keepsNamed: Bool = false) async {
        guard reReadOwed else { return }
        reReadOwed = false
        let readAt = clock.now()
        switch await reReadAfterAction() {
        case .read:
            if !keepsNamed { readingAfter = nil }
        case .unreachable where readingAfter != nil && command != nil:
            // ChargePoint could not be reached: the view is still the one from before the command,
            // so the request stays named (no phone closes onto it) and the loop reads again soon.
            let now = clock.now()
            reReadRetry = OwedReRead(since: now, next: now + ReReadRetry.every, command: command!,
                                     preflight: preflight, readAt: readAt)
            await log.warning("The re-read after a confirmed command could not reach ChargePoint; retrying every \(Int(ReReadRetry.every)) s")
        default:
            // Refused (a 403, a 429) or no session: not retried; the owner is told to check.
            if let id = readingAfter { await couldNotConfirm(id) }
            readingAfter = nil
        }
    }

    /// The loop's retry of an owed re-read ChargePoint could not be reached for. Once it reads, the
    /// request is no longer named, the command is checked as at its end (`correctIfNotTaken`) and the
    /// phones' widgets hear it. A refusal, or `ReReadRetry.giveUpAfter` with no read, ends it with
    /// "Couldn't confirm with ChargePoint", pushed.
    func retryOwedReRead() async {
        guard let retry = reReadRetry, readingAfter != nil else { reReadRetry = nil; return }
        let now = clock.now()
        guard now >= retry.next else { return }
        let result = await reReadAfterAction()
        let expired = clock.now().timeIntervalSince(retry.since) >= ReReadRetry.giveUpAfter
        if result == .unreachable, !expired {
            reReadRetry = OwedReRead(since: retry.since, next: clock.now() + ReReadRetry.every, command: retry.command,
                                     preflight: retry.preflight, readAt: retry.readAt)
            return
        }
        let id = retry.command.requestId
        reReadRetry = nil
        readingAfter = nil
        if result == .read {
            await correctIfNotTaken(retry.command, preflight: retry.preflight, readAt: retry.readAt)
        } else {
            await couldNotConfirm(id)
        }
        if let view = phoneView(at: clock.now()) { widgetsCarry(WidgetMoment(view)) }
        await pushes.enqueueWidgets(urgent: true)
    }

    /// The command went through at ChargePoint, but no read could show what it left.
    private func couldNotConfirm(_ id: UUID) async {
        correction = BrainCorrection(requestId: id, note: ReReadRetry.couldNotConfirm, at: clock.now())
        actionAlert = ReReadRetry.couldNotConfirm
        await log.warning("\(id.uuidString.lowercased()): ChargePoint's answer could not be confirmed by a read")
    }

    /// Ends a request's row: a Finished / Failed step carrying the note, then its outcome.
    func finishRequest(_ requestId: UUID, _ outcome: RequestOutcome) async {
        let now = clock.now()
        let ok = outcome.wire == "finished"
        await record(.requestStep(id: requestId, label: ok ? "Finished" : "Failed", detail: outcome.note,
                                  tone: ok ? "ok" : "fail"), at: now)
        await record(.requestFinished(id: requestId, outcome: outcome.wire, note: outcome.note), at: now)
    }

    /// Executes one acting command: preflight re-read, `cpPermits`, the action call, the shared
    /// reply rules (a 401 signs in again and starts over once), and a re-read after any send.
    /// Records every call as a step; the caller finishes the row. Must run under the gate.
    func perform(_ command: BrainCommand) async -> RequestOutcome {
        // First, so a gate refusal below never inherits the previous command's sent call.
        actionCallSent = false
        actionPreflight = nil
        guard let action = command.kind.action else { return .failed(ActionNotes.notAction) }
        guard actsAllowed else { return await refuseWatchOnly(command) }
        if action == .stop, command.stopTarget == nil { return .failed(APIInput.stopTargetRule) }
        var snoozeSeconds = CP_AUTO_SNOOZE_SECONDS
        if action == .snooze {
            guard let minutes = command.minutes, BrainCommand.snoozeMinutes.contains(minutes) else {
                return .failed(ActionNotes.badMinutes)
            }
            snoozeSeconds = minutes * 60
        }
        if action == .join, settings.location == nil { return .failed(ActionNotes.noLocation) }
        if action == .join, await joinLocation() == nil { return .failed(ActionNotes.allExcluded) }
        // New credentials not yet applied: the session is the old details' account.
        guard !credentialsChanged else { return .failed(ActionNotes.newCredentials) }
        guard session.isLive else { return .failed(ActionNotes.notSignedIn) }
        if BrainCommandKind.targeted.contains(command.kind), command.target == nil {
            // The API refuses this (`APIInput.targetRequired`); only an in-process command gets here.
            await log.info("\(command.kind.rawValue) \(command.requestId.uuidString.lowercased()) names no target: "
                + "the offer is not checked against what the owner was shown")
        }
        actionRequest = command.requestId
        defer { actionRequest = nil }
        return await attempt(action, command: command, snoozeSeconds: snoozeSeconds)
    }

    private func refuseWatchOnly(_ command: BrainCommand) async -> RequestOutcome {
        await log.info("Refused \(command.kind.rawValue): the brain is watch-only; nothing was sent")
        return .failed(ActionNotes.watchOnly)
    }

    /// At most two attempts; the second only after a 401 and a new sign-in. At most one sign-in is
    /// made for the action itself (a lapse the machine hears after a second 401 is its own).
    private func attempt(_ action: CpOwnedAction, command: BrainCommand, snoozeSeconds: Int) async -> RequestOutcome {
        let forAccount = CpActionCall.host(of: action) == .account
        // The account host refuses new sessions: back off as the account reads do.
        if forAccount, let note = newSessionsRefusedNote() { return .failed(note) }
        // An account host that lapsed earlier signs in now, before the preflight, so no sign-in
        // ever sits between the re-read and the send.
        var signedInAgain = forAccount ? await signInForAccountIfLapsed() : false
        while true {
            let observation: CpObservation, status: CpReadOutcome
            switch await preflight(action) {
            case .failed(let note): return .failed(note)
            case .lapsed(let host):
                if signedInAgain {
                    await reportRepeatedLapse(host)
                    return .failed(ActionNotes.checkFailed)
                }
                guard await signInAgain(after: host) else { return .failed(ActionNotes.signInFailed) }
                signedInAgain = true
                continue
            case .read(let read, let reply): (observation, status) = (read, reply)
            }
            func refused(_ note: String) async -> RequestOutcome {
                await showRefusedCheck(status, of: command)
                return .failed(note)
            }
            // What the owner was shown must still be what ChargePoint shows (iPhone parity); for
            // Auto, the very offer it decided on.
            if let target = command.target,
               !(action == .leave ? target.allowsLeave(of: observation.identity) : target.matches(observation.identity)) {
                return await refused(ActionNotes.offerChanged)
            }
            if let offer = command.offer, offer.sameTargetKey != observation.identity.sameTargetKey {
                return await refused(ActionNotes.offerChanged)
            }
            if let stop = command.stopTarget, !stop.matches(observation.identity) {
                return await refused(ActionNotes.sessionChanged)
            }
            actionPreflight = observation.identity
            // The iPhone's gate: a live entry naming a charger (stop needs a session instead, as on
            // the iPhone), then the phase rules.
            guard action == .stop || cpHasActionableQueue(observation) else {
                let unread = action == .leave && !observation.identity.queueKnown
                return await refused(unread ? ActionNotes.lineUnknown : ActionNotes.noLiveEntry)
            }
            guard cpPermits(action, observation: observation, now: clock.now()) else {
                let unproved = action == .leave && !Self.showsEmptyLine(observation.identity, in: status)
                return await refused(unproved ? ActionNotes.lineUnknown : ActionNotes.notOpen(action))
            }
            // A join names the location's chargers less the excluded ones (`joinLocation`), which a
            // settings change during the preflight may have left empty.
            if action == .join, await joinLocation() == nil { return .failed(ActionNotes.allExcluded) }
            guard let call = CpActionCall.make(action, identity: observation.identity, location: joinLocationNow(),
                                               snoozeSeconds: snoozeSeconds, udid: udid) else {
                return await refuseUnusable(command)
            }
            await actionSendHook?()
            // The last check, with no suspension before the send: watch-only may have been
            // turned on, new credentials saved, the session lost, or (for Auto) an owner command
            // received, while the preflight ran. The owner's command goes first.
            guard actsAllowed else { return await refuseWatchOnly(command) }
            if command.source == .auto, !auto.ownerPending.isEmpty { return .failed(ActionNotes.ownerFirst) }
            guard !credentialsChanged else { return .failed(ActionNotes.newCredentials) }
            guard session.isLive, !Task.isCancelled else { return .failed(ActionNotes.notSignedIn) }
            let (verdict, code) = await sendAction(call)
            if code == 401 {
                // Refused by the shared rules: nothing happened at ChargePoint, so nothing was sent
                // (`sendAction` never marks a 401; cleared here, before the retry or the
                // sign-in failure, so neither inherits a mark).
                actionCallSent = false
                if call.host == .account, sessionIsFresh(at: clock.now()) {
                    // A brand-new session refused: signing in again is futile (incident
                    // 2026-12-10). Mark it, as an account read does, and say when.
                    _ = await lapse(.account)
                    await markNewSessionRefused(after: call.name)
                    await reReadAfterAction()
                    return .failed(newSessionsRefusedNote() ?? ActionNotes.checkFailed)
                } else if signedInAgain {
                    // On the new session too: the machine hears it; no further retry.
                    await reportRepeatedLapse(call.host)
                } else if await signInAgain(after: call.host) {
                    signedInAgain = true
                    continue
                } else {
                    await reReadAfterAction()
                    return .failed(ActionNotes.signInFailed)
                }
            }
            var reRead: ReReadResult?
            // QA-68: a join's or leave's unexpected 2xx is settled by its re-read, so that one is
            // read before the row ends; every other re-read still comes after it (0.3.12).
            let settles: Bool = if case .uncertain = verdict, [.join, .leave].contains(action), let code,
                                   (200..<300).contains(code) { true } else { false }
            if deferReRead, !settles { reReadOwed = true } else { reRead = await reReadAfterAction() }
            // F-87a: a settling read that failed or could not reach ChargePoint falls back to the
            // deferred read after the row, with its retry, so the view is never left stale.
            if settles, deferReRead, reRead != .read { reReadOwed = true }
            // F-90a: ChargePoint's reply itself confirmed the join (F-87: a 2xx that is neither a
            // challenge nor delivery unknown), with no settling read; a settled join is vouched for
            // by its read instead, and a refusal or a non-2xx unknown is no join at all.
            joinConfirmed = action == .join && verdict == .confirmed && !settles
            switch verdict {
            case .confirmed: return .finished(ActionNotes.done(action, minutes: command.minutes))
            case .refused(let note): return .failed(note)
            case .uncertain:
                // QA-68: a join's or leave's unexpected 2xx is delivery unknown, never a refusal:
                // its re-read settles it (in line after a join, out of line after a leave).
                if let code, (200..<300).contains(code), reRead == .read, landed(action) {
                    await log.info("\(call.host.rawValue) host · \(call.name): settled by the re-read")
                    return .finished(ActionNotes.done(action, minutes: command.minutes))
                }
                return .failed(ActionNotes.uncertain)
            }
        }
    }

    /// QA-68: whether the latest reading (the action's own re-read) shows a join or a leave done. A
    /// leave needs a known NOT_QUEUED with no session, not merely "not queued": an UNKNOWN phase is
    /// `!queued` too, and says nothing about whether the leave landed.
    private func landed(_ action: CpOwnedAction) -> Bool {
        guard let identity = auto.lastIdentity else { return false }
        switch action {
        case .join: return identity.queued || identity.sessionID != nil
        case .leave: return identity.phase == "NOT_QUEUED" && identity.sessionID == nil
        default: return false
        }
    }

    /// ChargePoint sent a token that cannot be a URL path segment (`cpTokenPathSegment`:
    /// empty or unreasonably long): nothing is sent.
    private func refuseUnusable(_ command: BrainCommand) async -> RequestOutcome {
        await log.warning("\(command.kind.rawValue) not sent: the token in ChargePoint's reply is not usable in a request")
        return .failed(ActionNotes.unusableReply)
    }

    /// An owner's command is refused for what its check just read: the view shows that reading at once
    /// (QA-212), not at the next one, up to a minute later, with the owner refused again meanwhile. No
    /// further call, and the next read stays when it was. Auto's own refusals wait for its next reading.
    private func showRefusedCheck(_ status: CpReadOutcome, of command: BrainCommand) async {
        guard command.source != .auto else { return }
        await observe(status, checkOnly: true)
        refusedCheckShown = true
    }

    /// Whether a Leave's check shows an empty line (QA-268), the only one it may call "Not in line". Stations
    /// named without a state are read as idle everywhere (a join must not be stopped by them); here alone
    /// they are no proof.
    private static func showsEmptyLine(_ identity: CpObservedIdentity, in status: CpReadOutcome) -> Bool {
        guard identity.phase == "NOT_QUEUED", case .ok(_, let body) = status else { return false }
        return !cpStationsWithoutState(body)
    }

    // MARK: - Preflight

    /// Reads `user_status` (and, for a snooze, the offer's snoozes left) and maps it as the
    /// iPhone does (`cpOwnedObservation`).
    private func preflight(_ action: CpOwnedAction) async -> Preflight {
        let status = await read(.userStatus)
        if status == .unauthorized { return .lapsed(.map) }
        guard case .ok(_, let body) = status, let first = try? cpOwnedObservation(statusJson: body) else {
            // `try?`: a reply that does not map is simply not a state to act on; the reason is
            // not needed (and its text could quote the body).
            return .failed(ActionNotes.checkFailed)
        }
        if action == .stop { return await stopPreflight(statusJson: body, status: status, first: first) }
        guard action == .snooze, let token = first.identity.token, cpPermitsSnoozePhase(first) else {
            return .read(first, status: status)
        }
        guard let segment = cpTokenPathSegment(token) else {
            await log.warning("snooze not sent: the token in ChargePoint's reply is not usable in a request")
            return .failed(ActionNotes.unusableReply)
        }
        let detail = await read(.snoozeDetail(encodedToken: segment))
        if detail == .unauthorized { return .lapsed(.portal) }
        guard case .ok(_, let detailBody) = detail,
              let full = try? cpOwnedObservation(
                  statusJson: body, details: CpDetailEvidence(allowanceToken: token, allowanceJson: detailBody)) else {
            // `try?`: as above; an offer that changed between the two reads is not acted on.
            return .failed(ActionNotes.checkFailed)
        }
        if full.provider.snoozesLeft == nil { await logUncountedDetail(detailBody, by: "snooze preflight") }
        return .read(full, status: status)
    }

    /// Stop's preflight: the session's own numbers too, which say whether ChargePoint lets this
    /// account stop it (`canStop`), read as the iPhone's fetch reads them.
    private func stopPreflight(statusJson: String, status: CpReadOutcome, first: CpObservation) async -> Preflight {
        guard let session = first.identity.sessionID else { return .read(first, status: status) }
        let detail = await read(.chargingDetail(sessionId: session))
        if detail == .unauthorized { return .read(first, status: status) } // no detail: not stoppable, nothing sent
        // DataDome's check on the detail (a 403, or its page sent with 200, QA-60): not sent, said so.
        if detail == .blocked { return .failed(ActionNotes.checkFailed) }
        guard case .ok(_, let detailBody) = detail,
              let full = try? cpOwnedObservation(statusJson: statusJson, details: CpDetailEvidence(
                  chargingSessionID: session, chargingJson: detailBody)) else {
            // `try?`: as above; a session that changed between the two reads is not stopped.
            return .read(first, status: status)
        }
        return .read(full, status: status)
    }

    /// Whether the phase is one a snooze can answer (the snoozes left are read only then).
    private func cpPermitsSnoozePhase(_ observation: CpObservation) -> Bool {
        ["ACCEPT_PENDING", "PENDING_PLUG_IN", "DIB_PENDING_PLUG_IN"].contains(observation.identity.phase)
            && observation.identity.sessionID == nil
    }

    // MARK: - Signing in

    /// After a 401 from `host`: `lapse`, which signs in at once for the map and portal hosts
    /// (within the cap). The account host signs in when its next call is due, which is now.
    /// Returns whether a new session was taken.
    private func signInAgain(after host: CpHost) async -> Bool {
        if await lapse(host) { return true }
        guard host == .account, signInState?.holdUntil == nil else { return false }
        let now = clock.now()
        return await perform(await drive(at: now) { $0.machine.accountCallDue(at: now) })?.adopted == true
    }

    /// While the account host is marked "new session refused" (`markNewSessionRefused`) and
    /// backing off: the note an account-host action fails with. Nil otherwise.
    private func newSessionsRefusedNote() -> String? {
        guard let until = accountBackoffUntil, clock.now() < until else { return nil }
        return ActionNotes.refusingNewSessions(tryAgainAt: localTime(until))
    }

    /// Before an account-host action: an account host that lapsed earlier is signed in first, as
    /// before an account read (never while it backs off; `attempt` refuses the action then).
    /// Returns whether a sign-in was made.
    private func signInForAccountIfLapsed() async -> Bool {
        guard signInState?.holdUntil == nil else { return false }
        let now = clock.now()
        return await perform(await drive(at: now) { $0.machine.accountCallDue(at: now) }) != nil
    }

    /// A 401 again, on the session signed in for this action: the sign-in machine hears it as any
    /// lapse (Phase 1 rule), and the action is not retried. The map host keeps ruling R15 (a host
    /// that refuses a brand-new session starts no second sign-in; the map read decides).
    private func reportRepeatedLapse(_ host: CpHost) async {
        guard host != .map else {
            let note = "map host · user status: refused a new session during an action"
            await log.warning(note)
            await record(.error(note), at: clock.now())
            return
        }
        _ = await lapse(host)
    }

    // MARK: - The call

    /// Sends `call` once on the kept session, keeps the cookies the reply set, records the call
    /// (event and step) and classifies the reply by the shared rules. Returns the reply's code.
    func sendAction(_ call: CpActionCall) async -> (CpActionReply, Int?) {
        guard let token = session.token, let userId = session.userId else {
            return (.refused(CP_ACTION_NOT_SENT), nil)
        }
        let tap = CpReplyTap()
        let tapped = tap.wrapping(transport, cookie: session.jar.header)
        let client = CpClient(token: token, userId: userId, transport: tapped)
        let started = ContinuousClock.now
        var failure: Error?
        do {
            if let raw = call.raw {
                _ = try await tapped(try raw(token))
            } else {
                try await call.send(client)
            }
        } catch {
            // Classified from the raw reply below; `CpClient`'s own error text is not needed.
            failure = error
        }
        let ms = cpElapsedMs(since: started)
        let reply = tap.reply
        if let reply { await absorbCookies(from: reply.response) }
        let code = reply?.response.statusCode
        // Sent means it may have reached ChargePoint: a 401 is a refusal, so nothing happened.
        if tap.started, code != 401 {
            actionCallSent = true
            // The hold this may end is the brain's doing: its end is not reported (`HoldWatch`).
            auto.watchedHold?.quiet = true
        }
        var verdict = cpClassifyActionReply(call.action, status: code, body: reply?.data,
                                            delivery: tap.started ? .mayHaveReached : .neverLeft)
        // QA-68 / F-87, F-87a: a join's or leave's 2xx is delivery unknown on DataDome's challenge or
        // an explicit failure, settled by the re-read; otherwise confirmed. Its shape is logged.
        if [.join, .leave].contains(call.action), let reply, (200..<300).contains(reply.response.statusCode) {
            await log.info("\(call.host.rawValue) host · \(call.name) reply shape: \(CpJoinLeaveReply.shape(reply.data))")
            verdict = CpJoinLeaveReply.verdict(reply.data)
        }
        // A stop ChargePoint took names the acknowledgement to poll for (outside the gate); one
        // with no such id cannot be confirmed: uncertain at once (the iPhone's rule).
        if call.action == .stop, case .confirmed = verdict {
            if let ack = reply.flatMap({ StopAck.id(in: $0.data) }) { stopAck = ack } else {
                verdict = .uncertain(CP_ACTION_UNCERTAIN)
            }
        }
        // A DataDome block: a 403, or (F-87a) a 2xx whose body is the challenge, on any host.
        let blocked = reply.map {
            $0.response.statusCode == 403 ? cpIsDataDomeBlock(data: $0.data, response: $0.response)
                : (200..<300).contains($0.response.statusCode) && cpBodyIsDataDomeChallenge($0.data)
        }
        await record(blocked == true ? .callBlocked(host: call.host, name: call.name, ms: ms)
            : .call(host: call.host, name: call.name, code: code, ms: ms), at: clock.now())
        await recordCallStep(host: call.host, name: call.name, code: code, ms: ms)
        await log.info("\(call.host.rawValue) host · \(call.name): \(Self.describe(verdict, code: code, error: failure))")
        return (verdict, code)
    }

    private static func describe(_ verdict: CpActionReply, code: Int?, error: Error?) -> String {
        switch verdict {
        case .confirmed: "confirmed (\(code.map(String.init) ?? "no reply"))"
        case .refused(let note): "refused (\(code.map(String.init) ?? "not sent")): \(note)"
        case .uncertain: "not confirmed (\(code.map(String.init) ?? cpUnreachableReason(error)))"
        }
    }

    /// The re-read after any action that was sent: the next state decides (an uncertain reply
    /// above all). A map 401 here is a lapse like any other.
    /// `.read` when it read (the view now shows what the action left); `.unreachable` for a
    /// timeout or network failure, the only one retried.
    @discardableResult
    private func reReadAfterAction() async -> ReReadResult {
        let result = await reReadOnce()
        // F-90a: on every way out of the re-read (no session, cancelled, a map 401, or a read), a
        // provisional lease the read did not replace ends now: cleared and announced, never left
        // standing with no reading. A usable reading has already renewed it (`renewAutoLease`).
        await endProvisionalAutoLease()
        return result
    }

    private func reReadOnce() async -> ReReadResult {
        guard session.isLive, !Task.isCancelled else { return .failed }
        let readAt = clock.now()
        lastMapReadAt = readAt
        let outcome = await read(.userStatus)
        schedule = schedule?.afterMap(at: readAt)
        if outcome == .unauthorized {
            _ = await lapse(.map)
            return .failed
        }
        let identity = await observe(outcome)
        planRunReads(after: outcome, readAt: readAt)
        noteLeaseRead(identity, at: clock.now()) // F-83a: a command's re-read is a map read too
        // QA-72: and it applies the lease at once, so a joinAuto's own confirm read publishes the
        // owner by the end of its act (same rules: only while Auto would act, no DataDome hold).
        await renewAutoLease(at: clock.now())
        switch outcome {
        case .ok: return .read
        case .unreachable: return .unreachable
        default: return .failed
        }
    }

    /// One ChargePoint call made for `actionRequest`, as its step: "map host · user status · 200 ·
    /// 480 ms". Nothing when no action is running. No token, cookie or body is ever in it.
    func recordCallStep(host: CpHost, name: String, code: Int?, ms: Int) async {
        guard let id = actionRequest else { return }
        let tone = switch code {
        case .some(200..<300): "plain"
        case .some(401): "warn"
        default: "fail"
        }
        await record(.requestStep(id: id, label: "ChargePoint call",
                                  detail: cpCallDetail(host: host, name: name, code: code, ms: ms), tone: tone),
                     at: clock.now())
    }

    /// Test seam (see `afterFinishHook`).
    func setAfterFinishHook(_ hook: (@Sendable (UUID) async -> Void)?) {
        afterFinishHook = hook
    }

    /// Test seam (see `actionSendHook`).
    func setActionSendHook(_ hook: (@Sendable () async -> Void)?) {
        actionSendHook = hook
    }
}

/// A failed re-read after a confirmed owner command (0.3.14): tried again this often, until it
/// reads or this long has passed.
enum ReReadRetry {
    static let every: TimeInterval = 5
    /// The phone's confirm step waits the same (`CP_REREAD_RETRY_SECONDS`).
    static let giveUpAfter: TimeInterval = CP_REREAD_RETRY_SECONDS
    static let couldNotConfirm = "Couldn't confirm with ChargePoint · check the card"
}

enum ReReadResult { case read, unreachable, failed }

/// An owed re-read being retried: when it began and is next due, and the command it confirms.
struct OwedReRead: Sendable {
    let since: Date
    let next: Date
    let command: BrainCommand
    let preflight: CpObservedIdentity?
    let readAt: Date
}
