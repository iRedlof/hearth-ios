import Foundation
import HearthCore

/// Fixed values of the brain's run (spec §5.3).
enum RunPolicy {
    /// A run with no waitlist this long ends.
    static let idleLimit: TimeInterval = 12 * 3600
    /// Auto steps for one offer that ended with nothing sent before Auto stops trying it.
    static let unsentLimit = 3
}

/// The words of Auto's commands and of its own requests (dashboard copy).
enum AutoNotes {
    static let on = "Auto is on"
    static let onWatchOnly = "Auto is on; watch-only is on, so Auto won't act until it's off"
    static let off = "Auto is off"
    static let alreadyOff = "Auto is already off"
    static let offEnded = "Auto is off; the run ended"
    static let offNotSaved = "Auto is off now, but a restart may turn it back on; check the add-on log"
    static let notSaved = "Auto couldn't be saved; nothing changed"
    static let notRead = "The brain hasn't read ChargePoint yet; try again shortly"
    static let notInLine = "Not in line at the saved location: join first"
    /// The park reasons (`cpRecordAutoFailure`) Auto leaves on the run for one offer.
    static let inFlight = "Auto step in flight · the next reading decides"
    static let acted = "Auto acted on this offer"
    /// The iPhone's (`CpStateStore.parkAutomaticFailure`).
    static let noRetry = "No automatic retry · Use a current manual action"
}

/// What Auto and the run keep in memory between readings. A restart loses it on purpose: what
/// must survive is in run.json (the engine's `CpRun`), and a restored run is checked against its
/// first reading (`verifiedRun`).
struct AutoState: Sendable {
    /// One offer (its `sameTargetKey`) and a count or value kept for it.
    struct ForTarget<Value: Sendable & Equatable>: Sendable, Equatable {
        let target: CpObservedIdentity
        var value: Value
    }

    /// The newest map reading Auto has not seen yet.
    var pending: CpObservation?
    /// The identity in the last map reading (the cadence, autoOn and autoOff use it).
    var lastIdentity: CpObservedIdentity?
    /// When the place in line was last read during a run.
    var placeInLineReadAt: Date?
    /// The run (by its start) that a reading in this process showed is still ChargePoint's.
    var verifiedRun: Date?
    /// Since when the run has had no waitlist.
    var idleSince: Date?
    /// Whether the run was seen charging (it ends when charging has finished).
    var sawCharging = false
    /// The offer the run is parked on (the iPhone's `autoFailureTarget`), when known.
    var parkedTarget: CpObservedIdentity?
    /// Auto steps for one offer that ended with nothing sent.
    var unsent: ForTarget<Int>?
    /// The snoozes left for one held offer, read once per offer.
    var snoozes: ForTarget<Int?>?
    /// Owner commands received and not yet run: Auto takes no step while any waits.
    var ownerPending: Set<UUID> = []
    /// Why Auto last took no step (logged when it changes, not at every reading).
    var lastSkip: String?

    /// A new or ended run starts from nothing.
    mutating func resetRun(verified: Date?) {
        verifiedRun = verified
        idleSince = nil
        sawCharging = false
        parkedTarget = nil
        unsent = nil
        snoozes = nil
        lastSkip = nil
    }
}

// The run the brain owns (spec §5.3): it starts on `join`, or on `autoOn` while in line, and ends
// on Leave, Done, Auto off with no place in line, charging finished, or 12 h with no waitlist.
// A run restored at boot that the first reading does not bear out is ended (it may come from an
// old backup). Everything here runs under the gate (`exclusively`).
extension BrainRuntime {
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

    /// What an owner's finished command means for the run: Join starts it, Leave and Done end it,
    /// and the others fold into it as on the iPhone (`cpAfterManual`: a snooze spends Auto's).
    func followCommand(_ command: BrainCommand, _ outcome: RequestOutcome) async {
        guard command.kind.action != nil, case .finished = outcome else { return }
        switch command.kind {
        case .join: await startRun(source: command.source)
        case .leave: await finishRun("left the waitlist")
        case .done: await finishRun("told ChargePoint you're done")
        case .snooze: await foldManual(.snooze((command.minutes ?? CP_AUTO_SNOOZE_SECONDS / 60) * 60))
        case .accept: await foldManual(.accept)
        case .rejoin: await foldManual(.unsnooze)
        case .still: await foldManual(.still)
        default: break
        }
    }

    /// After a confirmed manual accept or snooze, a re-read that still shows the phase it answered
    /// parks the run on that offer, so Auto never answers the same offer a second time.
    private func foldManual(_ command: CpCommand) async {
        guard let record = runRecord else { return }
        auto.parkedTarget = nil
        auto.unsent = nil
        let answered: Set<String> = switch command {
        case .accept: ["ACCEPT_PENDING"]
        case .snooze: CP_HELD.union(["ACCEPT_PENDING"])
        default: []
        }
        let still = auto.lastIdentity.flatMap { answered.contains($0.phase) ? $0 : nil }
        if let still { auto.parkedTarget = still.sameTargetKey }
        _ = await keepRun(started: record.startedAt) { current in
            let folded = cpAfterManual(current, command, true)
            guard let still else { return folded }
            return cpRecordAutoFailure(folded, still.phase, still.deadlineMs, AutoNotes.acted)
        }
    }

    // MARK: - Auto on / off

    /// `autoOn` arms the run (`cpResumeRun`), starting one when the last reading shows a place in
    /// line at the saved location; `autoOff` disarms it (`cpPauseRun`) and ends it when there is
    /// no place in line. Neither calls ChargePoint. Watch-only does not stop either: while it is
    /// on, Auto takes no step.
    func setAuto(_ command: BrainCommand) async -> RequestOutcome {
        guard keptFilesLoaded else { return .failed(WatchOnlyNotes.starting) }
        let outcome = command.kind == .autoOn ? await autoOn(source: command.source) : await autoOff()
        await log.info("\(command.kind.rawValue) \(command.requestId.uuidString.lowercased()) "
            + "from \(command.source.rawValue): \(outcome.note)")
        return outcome
    }

    private func autoOn(source: BrainRequestSource) async -> RequestOutcome {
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
        guard let identity = auto.lastIdentity else { return .failed(AutoNotes.notRead) }
        guard identity.queued, Self.withinLocation(identity, location) else { return .failed(AutoNotes.notInLine) }
        guard await saveNewRun(cpResumeRun(CpRun(), nil, epochMs(now)), source: source, at: now) else {
            return .failed(AutoNotes.notSaved)
        }
        return .finished(note)
    }

    /// `cpResumeRun`, which clears a parked failure (the owner recovers it by turning Auto on), but
    /// keeps a park on an offer that was answered or may have been (`acted`, `inFlight`): turning
    /// Auto on never makes it answer that offer again.
    static func resumed(_ run: CpRun, at nowMs: Int64) -> CpRun {
        let armed = cpResumeRun(run, nil, nowMs)
        guard [AutoNotes.acted, AutoNotes.inFlight].contains(run.failedReason) else { return armed }
        return cpRecordAutoFailure(armed, run.failedState, run.failedUntil, run.failedReason)
    }

    private func autoOff() async -> RequestOutcome {
        guard let record = runRecord else { return .finished(AutoNotes.alreadyOff) }
        if let identity = auto.lastIdentity, !Self.hasWaitlist(identity) {
            await finishRun("Auto off with no place in line")
            return .finished(AutoNotes.offEnded)
        }
        guard await keepRun(started: record.startedAt, cpPauseRun) else {
            // Off holds in memory even so (for this run only): nothing acts for it until a restart.
            if let current = runRecord, current.startedAt == record.startedAt {
                runRecord = RunRecord(run: cpPauseRun(current.run), startedAt: current.startedAt,
                                      source: current.source, device: current.device)
            }
            return .finished(AutoNotes.offNotSaved)
        }
        return .finished(AutoNotes.off)
    }

    // MARK: - Start and end

    /// A finished Join starts a run (Auto off until `autoOn`). A run already kept goes on.
    private func startRun(source: BrainRequestSource) async {
        let now = clock.now()
        guard runRecord == nil else {
            auto.idleSince = nil
            return
        }
        _ = await saveNewRun(CpRun(startedAt: epochMs(now)), source: source, at: now)
    }

    /// Starts a run, only when there is none at its turn in the write order.
    private func saveNewRun(_ run: CpRun, source: BrainRequestSource, at now: Date) async -> Bool {
        let record = RunRecord(run: run, startedAt: now, source: source.rawValue, device: nil)
        do {
            guard try await updateRun({ $0 == nil ? record : nil }) != nil else {
                await log.info("A run was already kept; it goes on")
                return false
            }
        } catch {
            await log.error("The run could not be started (\(error)); there is no run")
            return false
        }
        auto.resetRun(verified: now)
        await log.info("Run started from \(source.rawValue); Auto \(run.armed ? "on" : "off")")
        planRunReads(readAt: now)
        return true
    }

    /// Ends the run (`endRun`: it is over in memory at once, whatever the file removal does).
    func finishRun(_ why: String) async {
        guard runRecord != nil else { return }
        do {
            try await endRun()
        } catch {
            // `endRun` logged and recorded the failure, and set the file aside if it could.
            await log.warning("The run ended (\(why)), but its file could not be removed cleanly")
        }
        auto.resetRun(verified: nil)
        await log.info("Run ended: \(why)")
    }

    /// Saves `change` applied to the run in force at its turn in the write order, and only while
    /// that is still the run that started at `started`: a change built before a suspension never
    /// brings back a run that ended (or was replaced) meanwhile. Returns false when that run is
    /// gone or the save failed; true when saved or nothing changed.
    func keepRun(started: Date, _ change: (CpRun) -> CpRun) async -> Bool {
        var unchanged = false
        var gone = false
        do {
            let saved = try await updateRun { current in
                guard let current, current.startedAt == started else {
                    gone = true
                    return nil
                }
                let next = change(current.run)
                guard next != current.run else {
                    unchanged = true
                    return nil
                }
                return RunRecord(run: next, startedAt: current.startedAt, source: current.source, device: current.device)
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
    /// waitlist at the saved location, or charging.
    func runOver(_ record: RunRecord, _ identity: CpObservedIdentity, at now: Date) -> String? {
        let charging = Self.charging(identity)
        let waitlist = Self.hasWaitlist(identity)
        if auto.verifiedRun != record.startedAt {
            let bornOut = charging || identity.phase == "UNKNOWN"
                || (waitlist && settings.location.map { Self.withinLocation(identity, $0) } == true)
            guard bornOut else { return "the restored run no longer matches ChargePoint" }
            auto.resetRun(verified: record.startedAt)
        }
        if charging {
            auto.sawCharging = true
            auto.idleSince = nil
            return nil
        }
        if auto.sawCharging { return "charging finished" }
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
                     deadline: identity?.deadlineMs.map { Date(timeIntervalSince1970: TimeInterval($0) / 1000) })
    }

    private func planRunReads(readAt now: Date, tracking: Bool, deadline: Date?) {
        guard runRecord != nil, freshSessionRefusals == 0, let schedule else { return }
        let next = config.runCadence.nextMapRead(after: now, tracking: tracking, deadline: deadline)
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
