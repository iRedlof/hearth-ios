import Foundation
import HearthCore

// The run the brain owns (spec §5.3): it starts on `join`, or on `autoOn` while in line, and ends
// on Leave, Done, Auto off with no place in line, charging finished, or 12 h with no waitlist.
// A run restored at boot that the first reading does not bear out is ended (it may come from an
// old backup). Everything here runs under the gate (`exclusively`).
extension AccountRuntime {
    // MARK: - Owner commands

    /// An owner command that runs through `runCommand` was received: Auto waits for it.
    func ownerCommandReceived(_ command: BrainCommand) {
        guard Self.waitsForOwner(command) else { return }
        auto.ownerPending.insert(command.requestId)
    }

    func ownerCommandDone(_ command: BrainCommand) {
        auto.ownerPending.remove(command.requestId)
    }

    private static func waitsForOwner(_ command: BrainCommand) -> Bool {
        command.source != .auto && (command.kind.action != nil || BrainCommandKind.auto.contains(command.kind))
    }

    /// What an owner's command means for the run: a finished Join starts it, a finished Leave or
    /// Done ends it, and the others fold into it as on the iPhone (`cpAfterManual`: a snooze spends
    /// Auto's). An accept or snooze that was sent is an answered offer whatever its outcome, so
    /// Auto never answers that offer again (`recordManualAnswer`). `location`: the one saved
    /// when the command started.
    func followCommand(_ command: BrainCommand, _ outcome: RequestOutcome, location: CpLocation?) async {
        guard command.kind.action != nil else { return }
        if [.accept, .snooze].contains(command.kind), actionCallSent {
            await recordManualAnswer(command, outcome)
        }
        // A Join from another phone takes the run over, whatever ChargePoint answered (spec §5.3).
        if [.join, .joinAuto].contains(command.kind), let phone = Self.phoneId(command), let record = runRecord,
           record.deviceId != phone {
            await takeOver(record, by: phone)
        }
        // A Leave that may have reached ChargePoint with an unclear reply leaves the run open: the
        // empty line that follows is the owner's doing, so the run ends without "Out of the
        // waitlist". A finished one ends the run below; a refused one changed nothing.
        if command.kind == .leave, actionCallSent, outcome.note == ActionNotes.uncertain, let record = runRecord {
            _ = await keepRecord(started: record.startedAt) { $0.with(track: Self.leftFrom($0.track)) }
        }
        guard case .finished = outcome else { return }
        switch command.kind {
        case .join, .joinAuto: await startRun(source: command.source, deviceId: Self.phoneId(command), via: command.via,
                                              location: location, logsStart: command.kind != .joinAuto)
        case .leave: await finishRun("left the waitlist")
        case .done: await finishRun("told ChargePoint you're done")
        case .rejoin: await foldManual(.unsnooze)
        case .still: await foldManual(.still)
        default: break
        }
    }

    /// A manual accept or snooze that was sent: the offer its preflight showed is answered. An
    /// accept answers Auto's accept only (Auto may still snooze the hold that follows); a snooze
    /// answers both (Auto never accepts an offer the owner snoozed). Kept in the run, or with no
    /// run in owner-answer.json for a run started later (`keepOwnerAnswer`). The run folds it in
    /// when it was confirmed, and a re-read that still shows the phase it answered parks the run
    /// there (`acted` when confirmed; `uncertain` or `noRetry` when not).
    private func recordManualAnswer(_ command: BrainCommand, _ outcome: RequestOutcome) async {
        let actions = command.kind == .accept ? ["accept"] : ["accept", "snooze"]
        let answered = actionPreflight.map { offer in actions.map { AnsweredOffer(action: $0, identity: offer) } } ?? []
        guard let record = runRecord else {
            if let offer = actionPreflight { await keepOwnerAnswer(answered, deadlineMs: offer.deadlineMs) }
            return
        }
        let phases: Set<String> = command.kind == .accept ? ["ACCEPT_PENDING"] : CP_HELD.union(["ACCEPT_PENDING"])
        let still = auto.lastIdentity.flatMap { phases.contains($0.phase) ? $0 : nil }
        let confirmed = outcome.wire == "finished"
        let reason = confirmed ? AutoNotes.acted
            : outcome.note == ActionNotes.uncertain ? AutoNotes.uncertain : AutoNotes.noRetry
        let manual: CpCommand = command.kind == .accept ? .accept
            : .snooze((command.minutes ?? CP_AUTO_SNOOZE_SECONDS / 60) * 60)
        auto.unsent = nil
        auto.parkedTarget = still?.sameTargetKey
        _ = await keepRecord(started: record.startedAt) { current in
            var run = confirmed ? cpAfterManual(current.run, manual, true) : current.run
            if let still { run = cpRecordAutoFailure(run, still.phase, still.deadlineMs, reason) }
            // Android `cpAfterManual(Snooze)`: the snooze was sent from this phase (confirmed, or
            // it may have reached ChargePoint: the empty line after it is the snooze's doing).
            let snoozed = command.kind == .snooze && (confirmed || outcome.note == ActionNotes.uncertain)
            let next = current.with(run: run)
            let tracked = snoozed ? next.with(track: Self.snoozedFrom(next.track)) : next
            return answered.reduce(tracked) { $0.answering($1) }
        }
    }

    private func foldManual(_ command: CpCommand) async {
        guard let record = runRecord else { return }
        auto.parkedTarget = nil
        auto.unsent = nil
        _ = await keepRun(started: record.startedAt) { cpAfterManual($0, command, true) }
    }

    // MARK: - Auto on / off

    /// `autoOn` arms the run (`cpResumeRun`), starting one when a recent reading shows a place in
    /// line at the saved location; `autoOff` disarms it (`cpPauseRun`) and ends it when there is
    /// no place in line. Neither calls ChargePoint. Watch-only does not stop either: while it is
    /// on, Auto takes no step.
    /// `joinAuto`'s second half, under the same act: a join that finished starts its run
    /// (`followCommand`), then Auto goes on for it. A join that did not finish arms nothing. Auto
    /// refused after a finished join fails the row with both facts ("Joined, but Auto didn't
    /// start: …"), so the phone shows it, never a silent join without Auto.
    func joinThenAuto(_ command: BrainCommand, _ joined: RequestOutcome, location: CpLocation?) async -> RequestOutcome {
        guard case .finished = joined else { return joined }
        let kept = runRecord?.startedAt
        // QA-74: the journal's start line of the run the join starts waits for its Auto.
        holdingRunStart = true
        await followCommand(command, joined, location: location)
        let started = runRecord.map { $0.startedAt != kept } ?? false
        let armed = await autoOn(source: command.source, deviceId: Self.phoneId(command), via: command.via)
        releaseHeldRunStart()
        if case .finished = armed { await leaseAfterArming() }
        // The run's start line says the Auto it ended up with (0.3.15: it said "Auto off" before Auto
        // went on, for every joinAuto).
        if started { await log.info(Self.runStartLine(command.source, autoOn: runRecord?.run.armed == true)) }
        await log.info(Self.joinAutoLine(command.requestId, from: command.source, armed))
        switch armed {
        case .finished: return .finished(JoinAutoNotes.joinedAutoOn)
        case .failed(let note): return .failed(JoinAutoNotes.autoNotStarted(note))
        }
    }

    /// The lease once a joinAuto has armed its run:
    /// - F-90a, a join ChargePoint's reply confirmed: its confirm re-read is still owed (after the
    ///   row), so the owner is published now on a provisional lease (`startProvisionalAutoLease`),
    ///   and that re-read then renews it or clears it.
    /// - QA-72 (F-90), QA-68's settles path: the join's own re-read came before the run was armed,
    ///   so its lease was refused ("Auto is off"). Now the run is armed and its reads planned on the
    ///   run's cadence, that same reading vouches again: candidate from the run's plan, then applied
    ///   on the usual rules.
    private func leaseAfterArming() async {
        let now = clock.now()
        if reReadOwed {
            if joinConfirmed { await startProvisionalAutoLease(at: now, preflight: actionPreflight) }
            return
        }
        noteLeaseRead(auto.lastIdentity, at: now)
        await renewAutoLease(at: now)
    }

    /// `joinAuto`'s line: each fact once (QA-22: it said "joined, Auto Auto is on").
    static func joinAutoLine(_ id: UUID, from source: BrainRequestSource, _ armed: RequestOutcome) -> String {
        let auto = switch armed {
        case .finished(let note): "joined; \(note)"
        case .failed(let note): "joined, but Auto didn't start: \(note)"
        }
        return "joinAuto \(id.uuidString.lowercased()) from \(source.rawValue): \(auto)"
    }

    func setAuto(_ command: BrainCommand) async -> RequestOutcome {
        guard keptFilesLoaded else { return .failed(WatchOnlyNotes.starting) }
        let outcome = command.kind == .autoOn
            ? await autoOn(source: command.source, deviceId: Self.phoneId(command), via: command.via)
            : await autoOff()
        await log.info("\(command.kind.rawValue) \(command.requestId.uuidString.lowercased()) "
            + "from \(command.source.rawValue): \(outcome.note)")
        return outcome
    }

    private func autoOn(source: BrainRequestSource, deviceId: String?, via: BrainCommandVia?) async -> RequestOutcome {
        let now = clock.now()
        let note = actsAllowed ? AutoNotes.on : AutoNotes.onWatchOnly
        if let record = runRecord {
            let nowMs = epochMs(now)
            guard await keepRun(started: record.startedAt, { Self.resumed($0, at: nowMs) }) else {
                return .failed(AutoNotes.notSaved)
            }
            auto.unsent = nil
            planRunReads(readAt: now)
            return .finished(note)
        }
        guard let location = settings.location else { return .failed(ActionNotes.noLocation) }
        guard let identity = auto.lastIdentity, let readAt = auto.lastIdentityAt else {
            return .failed(AutoNotes.notRead)
        }
        // With no run the map is read every 5 min: an older reading cannot say "in line" now.
        guard now >= readAt, now.timeIntervalSince(readAt) <= ReadPolicy.mapEvery else {
            return .failed(AutoNotes.staleReading)
        }
        guard identity.queued, Self.withinLocation(identity, location) else { return .failed(AutoNotes.notInLine) }
        guard await saveNewRun(cpResumeRun(CpRun(), nil, epochMs(now)), source: source, deviceId: deviceId, via: via,
                               at: now, location: location)
        else {
            return .failed(AutoNotes.notSaved)
        }
        return .finished(note)
    }

    /// `cpResumeRun`, which clears a parked failure (the owner recovers it by turning Auto on), but
    /// keeps a park on an offer that was answered or may have been (`AutoNotes.keptByResume`).
    /// The run's answered offers are kept either way.
    static func resumed(_ run: CpRun, at nowMs: Int64) -> CpRun {
        let armed = cpResumeRun(run, nil, nowMs)
        guard AutoNotes.keptByResume.contains(run.failedReason) else { return armed }
        return cpRecordAutoFailure(armed, run.failedState, run.failedUntil, run.failedReason)
    }

    private func autoOff() async -> RequestOutcome {
        guard let record = runRecord else { return .finished(AutoNotes.alreadyOff) }
        if let identity = auto.lastIdentity, !Self.hasWaitlist(identity) {
            await finishRun("Auto off with no place in line")
            return .finished(AutoNotes.offEnded)
        }
        guard await keepRun(started: record.startedAt, cpPauseRun) else {
            await holdAutoOffInMemory(started: record.startedAt)
            return .finished(AutoNotes.offNotSaved)
        }
        return .finished(AutoNotes.off)
    }

    /// The off could not be saved: it holds in memory even so (nothing acts for the run until a
    /// restart). In the write order, and only for the same run, so it never brings back a run
    /// that ended meanwhile.
    private func holdAutoOffInMemory(started: Date) async {
        await keptFilesExclusively {
            guard let current = runRecord, current.startedAt == started else { return }
            runRecord = current.with(run: cpPauseRun(current.run))
        }
    }

    // MARK: - Start and end

    /// A finished Join starts a run (Auto off until `autoOn`). A run already kept, and borne out
    /// by a reading, goes on; a restored one not yet borne out is ended, and a new one starts.
    /// `logsStart`: false for `joinAuto`, whose start line comes once Auto is on (`joinThenAuto`).
    private func startRun(source: BrainRequestSource, deviceId: String?, via: BrainCommandVia?,
                          location: CpLocation?, logsStart: Bool = true) async {
        let now = clock.now()
        if let record = runRecord {
            guard auto.verifiedRun != record.startedAt else {
                auto.idleSince = nil
                return
            }
            await finishRun("a new join replaced the restored run")
        }
        _ = await saveNewRun(CpRun(startedAt: epochMs(now)), source: source, deviceId: deviceId, via: via, at: now,
                             location: location, logsStart: logsStart)
    }

    /// The log line of a run's start, with its Auto.
    static func runStartLine(_ source: BrainRequestSource, autoOn: Bool) -> String {
        "Run started from \(source.rawValue); Auto \(autoOn ? "on" : "off")"
    }

    /// Why an off-phone run was given `device`, for the log.
    static func whyChosen(_ device: PushDevice) -> String {
        device.lastCommandAt == nil ? "the phone that registered last" : "the phone that last sent a command"
    }

    /// The phone a command came from: the iPhone's own install id, never a dashboard's.
    static func phoneId(_ command: BrainCommand) -> String? {
        command.source == .iphone ? command.deviceId : nil
    }

    /// Starts a run, only when at its turn in the write order there is none and `location` is
    /// still the saved one (a location changed while a join was in flight starts no run, so the
    /// run never belongs to a site it was not joined at; ruling R24). `device` is the source;
    /// `deviceId` the initiating phone (never a push token: those stay in push-tokens.json).
    private func saveNewRun(_ run: CpRun, source: BrainRequestSource, deviceId: String?, via: BrainCommandVia? = nil,
                            at now: Date, location: CpLocation?, logsStart: Bool = true) async -> Bool {
        // A run started off the phone is given its phone as it starts (`PushBook.offPhoneTarget`).
        let offPhone = deviceId == nil && source != .iphone ? await pushes.offPhoneDevice() : nil
        let deviceId = deviceId ?? offPhone?.deviceId
        var moved = false
        do {
            let started = try await updateRun { current in
                guard current == nil else { return nil }
                guard settings.location == location, location != nil else {
                    moved = true
                    return nil
                }
                // What the owner answered before the run counts in it too.
                return RunRecord(run: run, startedAt: now, source: source.rawValue, device: source.rawValue,
                                 answered: ownerAnswerInForce(at: now), deviceId: deviceId)
            }
            guard started != nil else {
                await log.warning(moved ? "No run started: the saved location changed while joining"
                                        : "A run was already kept; it goes on")
                return false
            }
        } catch {
            await log.error("The run could not be started (\(error)); there is no run")
            return false
        }
        auto.resetRun(verified: now)
        // A new run on the phone owed an end clears the debt: its activity token is the new run's.
        if let phone = deviceId { await pushes.clearOwedEnd(for: phone, because: "a new run on this phone") }
        runStartVia = (now, via)
        await dropOwnerAnswer()
        if logsStart { await log.info(Self.runStartLine(source, autoOn: run.armed)) }
        if let offPhone { await log.info("The run's pushes go to \(offPhone.label), \(Self.whyChosen(offPhone))") }
        planRunReads(readAt: now)
        return true
    }

    // MARK: - The owner's answer with no run

    /// Keeps the owner's answer in memory and in owner-answer.json, in the write order, until the
    /// offer's deadline plus the late-accept grace. It fails closed: a failed write is remembered,
    /// and a run started then counts the offer showing as answered (`ownerAnswerInForce`).
    private func keepOwnerAnswer(_ answered: [AnsweredOffer], deadlineMs: Int64?) async {
        let now = clock.now()
        let until = Self.ownerAnswerUntil(deadlineMs: deadlineMs, at: now)
        let kept = OwnerAnswer(answered: answered.map { AnsweredOffer(action: $0.action, offer: $0, until: until) },
                               until: until)
        auto.ownerAnswer = kept
        do {
            try await keptFilesExclusively {
                try await landed("owner-answer.json") {
                    try config.keptFiles.write(try JSONEncoder().encode(kept), paths.ownerAnswer, config.directorySync)
                }
            }
            auto.ownerAnswerWriteFailed = false
        } catch {
            auto.ownerAnswerWriteFailed = true
            await log.error("The owner's answer could not be kept (\(error)); it holds in memory until a restart")
        }
    }

    private static func ownerAnswerUntil(deadlineMs: Int64?, at now: Date) -> Date {
        let until = deadlineMs.map { date(ms: $0) } ?? now + RunPolicy.ownerAnswerWithoutDeadline
        return until + TimeInterval(CP_ACCEPT_LATE_GRACE_MS) / 1000
    }

    /// The owner's answer in force for a run starting now (read inside its write turn): the copy
    /// in memory (this process's newest), else the file. Fails closed: when the file is there but
    /// does not load cleanly, or the last write failed with nothing in memory, the offer showing
    /// now (an offer or a hold) counts as answered for both actions.
    private func ownerAnswerInForce(at now: Date) -> [AnsweredOffer] {
        var disk: OwnerAnswer?
        var untrusted = false
        switch RuntimeFiles.loadKept(OwnerAnswer.self, from: paths.ownerAnswer, what: "an owner answer file") {
        case .missing: break
        case .loaded(let kept): disk = kept
        case .damaged, .unreadable, .newer: untrusted = true
        }
        let kept = auto.ownerAnswer ?? disk
        var answered = kept.map { now <= $0.until ? $0.answered : [] } ?? []
        let unknown = untrusted || (auto.ownerAnswerWriteFailed && auto.ownerAnswer == nil)
        if unknown, let shown = auto.lastIdentity, shown.phase == "ACCEPT_PENDING" || CP_HELD.contains(shown.phase) {
            let until = Self.ownerAnswerUntil(deadlineMs: shown.deadlineMs, at: now)
            answered += AnsweredOffer.actions.sorted().map { AnsweredOffer(action: $0, identity: shown, until: until) }
        }
        return answered
    }

    /// Drops the owner's answer once a run has it (memory and file; in the write order).
    private func dropOwnerAnswer() async {
        auto.ownerAnswer = nil
        auto.ownerAnswerWriteFailed = false
        do {
            try await keptFilesExclusively {
                try await landed("owner-answer.json") { try config.keptFiles.remove(paths.ownerAnswer, config.directorySync) }
            }
        } catch {
            // Harmless: it expires at the offer's deadline, and only ever blocks Auto for that offer.
            await log.warning("owner-answer.json could not be removed (\(error))")
        }
    }

    /// At boot (inside the write order): an owner answer that has expired is removed. One that does
    /// not load is left, so a run started later fails closed on it.
    func removeExpiredOwnerAnswer(at now: Date) async {
        guard case .loaded(let kept) = RuntimeFiles.loadKept(OwnerAnswer.self, from: paths.ownerAnswer,
                                                             what: "an owner answer file"),
              now > kept.until else { return }
        do {
            try await landed("owner-answer.json") { try config.keptFiles.remove(paths.ownerAnswer, config.directorySync) }
        } catch {
            await log.warning("The expired owner-answer.json could not be removed (\(error))")
        }
    }

    /// Ends the run (`endRun`: it is over in memory at once, whatever the file removal does).
    func finishRun(_ why: String) async {
        guard runRecord != nil else { return }
        runEndReason = why
        await pushRunEnded()
        do {
            try await endRun()
        } catch {
            // `endRun` logged and recorded the failure, and set the file aside if it could.
            await log.warning("The run ended (\(why)), but its file could not be removed cleanly")
        }
        auto.resetRun(verified: nil)
        // The ended session's move-by belongs to this run only (QA-07 review).
        endedSessionMoveBy = nil
        endedSessionCharger = nil
        await log.info("Run ended: \(why)")
        // F-90a: no run, no owner: the clear is announced now, not after a later re-read.
        if autoLeaseProvisional { await endProvisionalAutoLease() } else { await announceAutoLeaseIfChanged() }
    }

    /// Saves `change` applied to the engine run in force at its turn in the write order (see
    /// `keepRecord`).
    func keepRun(started: Date, _ change: (CpRun) -> CpRun) async -> Bool {
        await keepRecord(started: started) { $0.with(run: change($0.run)) }
    }

    /// Saves `change` applied to the run record in force at its turn in the write order, and only
    /// while that is still the run that started at `started`: a change built before a suspension
    /// never brings back a run that ended (or was replaced) meanwhile. Returns false when that run
    /// is gone or the save failed; true when saved or nothing changed.
    func keepRecord(started: Date, _ change: (RunRecord) -> RunRecord) async -> Bool {
        var unchanged = false
        var gone = false
        do {
            let saved = try await updateRun { current in
                guard let current, current.startedAt == started else {
                    gone = true
                    return nil
                }
                let next = change(current)
                guard next != current else {
                    unchanged = true
                    return nil
                }
                return next
            }
            if gone { await log.info("Not saved: the run it was for has ended") }
            return saved != nil || unchanged
        } catch {
            await log.error("The run could not be saved (\(error))")
            return false
        }
    }

    // MARK: - The run's end rules, at each reading

    /// Why the run is over at this reading, or nil. A restored run must first be borne out: a
    /// waitlist at the saved location, or charging (until then Auto takes no step for it).
    /// `runOver`'s reason once the session that was charging is gone.
    static let chargingFinished = "charging finished"

    func runOver(_ record: RunRecord, _ identity: CpObservedIdentity, at now: Date) -> String? {
        let charging = Self.charging(identity)
        let waitlist = Self.hasWaitlist(identity)
        if auto.verifiedRun != record.startedAt {
            // A phase this build does not know says nothing either way: wait for a real reading.
            if identity.phase == "UNKNOWN", !charging { return nil }
            let bornOut = charging
                || (waitlist && settings.location.map { Self.withinLocation(identity, $0) } == true)
            guard bornOut else { return "the restored run no longer matches ChargePoint" }
            auto.resetRun(verified: record.startedAt)
        }
        if charging {
            auto.sawCharging = true
            auto.idleSince = nil
            return nil
        }
        if auto.sawCharging { return Self.chargingFinished }
        guard !waitlist else {
            auto.idleSince = nil
            return nil
        }
        // Pulled in to now if the clock was stepped back, so the limit is never pushed out.
        let since = min(auto.idleSince ?? now, now)
        auto.idleSince = since
        return now.timeIntervalSince(since) >= RunPolicy.idleLimit ? "12 h with no waitlist" : nil
    }

    // MARK: - Cadence

    /// After a map read at `now` during a run: the next one at the run's cadence (never while the
    /// map host backs off, ruling R15). A read that failed keeps the active rate but never the
    /// deadline rate, and a DataDome block keeps Phase 1's.
    func planRunReads(after outcome: CpReadOutcome, readAt now: Date) {
        switch outcome {
        case .ok: planRunReads(readAt: now)
        case .unreachable, .refused: planRunReads(readAt: now, tracking: true, deadline: nil)
        case .blocked, .unauthorized, .cancelled: return
        }
    }

    func planRunReads(readAt now: Date) {
        let identity = auto.lastIdentity
        planRunReads(readAt: now, tracking: identity.map(Self.hasWaitlist) ?? true,
                     snoozed: identity?.phase == "PASS",
                     deadline: identity.flatMap(QueueReadPolicy.fastReadDeadline))
    }

    /// A run reads at the option's `active` (30 s), in line as at a charger, as 0.3.20 did for weeks
    /// (0.3.25, F-58); `snoozed` (PASS) at the in-line floor (60 s). A read that failed keeps `active`.
    private func planRunReads(readAt now: Date, tracking: Bool, snoozed: Bool = false, deadline: Date?) {
        guard runRecord != nil, freshSessionRefusals == 0, let schedule else { return }
        let next = runCadence.nextMapRead(after: now, tracking: tracking, snoozed: snoozed, deadline: deadline)
        self.schedule = schedule.withNextMap(min(schedule.nextMap, next))
    }

    // MARK: - Shared rules

    /// In line or charging.
    static func hasWaitlist(_ identity: CpObservedIdentity) -> Bool {
        identity.phase != "NOT_QUEUED" || identity.sessionID != nil
    }

    /// The iPhone's stricter rule for anything done unattended (`CpStateStore.withinSavedLocation`):
    /// the queue is the saved location's own.
    static func withinLocation(_ identity: CpObservedIdentity, _ location: CpLocation) -> Bool {
        if identity.phase == "NOT_QUEUED" { return identity.stationIDs.isEmpty }
        let selected = Set(location.deviceIds)
        guard !identity.stationIDs.isEmpty, Set(identity.stationIDs).isSubset(of: selected) else { return false }
        if let device = identity.deviceID { return selected.contains(device) && identity.stationIDs.contains(device) }
        return true
    }

    func epochMs(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded(.down))
    }
}
