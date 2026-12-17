import Foundation

/// The command part of the store's record, for one locked progress transaction.
struct HaCommandState {
    let scope: String
    let config: HaConfig?
    var readings: [String: HaStateReading]
    var failures: [String: HaStateFailure]
    var doorOperation: DoorOperation?
    var doorActionRevision: String
    var alarmOperation: AlarmOperation?
    var alarmRevision: String
    var collectionReads: [String: String]

    /// Keeps a validated reply as the entity's reading, unless a newer one is already kept.
    mutating func keep(_ reading: HaStateReading) {
        let id = reading.entityID
        if readings[id].map({ $0.checkedAt <= reading.checkedAt }) ?? true { readings[id] = reading }
        if failures[id].map({ $0.checkedAt <= reading.checkedAt }) ?? false { failures.removeValue(forKey: id) }
    }
}

/// A step's deadline passes; past it by this much with the step still pending, nothing is
/// running it any more (its own wait ends at the deadline, or the extension's time ran out), so the
/// store ends it with what the newest reading says. Short, so a Try again just after the
/// deadline is not taken for a duplicate tap.
public let widgetStepExpiryGrace: TimeInterval = 1

// The widget progress steps' store transactions (progress transparency, roadmap Train 2). Every
// one checks the account scope and the operation's id, so an old step never changes a newer one.
extension HaStateStore {
    // MARK: Garage

    /// Ends this garage step: confirmed (`outcome` nil), or held in place with HA's own
    /// last_changed for the door then (`heldSince`).
    public func finishGarageStep(expectedScope: String, operationID: String, outcome: WidgetHeldOutcome?,
                                 heldSince: Date?, now: Date = .now) throws -> HaStoreSnapshot? {
        try progressResult(transactCommands { state -> (changed: Bool, value: Bool) in
            guard state.scope == expectedScope, var operation = state.doorOperation,
                  operation.id == operationID, operation.pending else { return (false, false) }
            operation.endedAt = now
            operation.outcome = outcome
            operation.heldSince = heldSince
            operation.error = outcome.flatMap { outcome in
                operation.stepAction.map { widgetHeldLine($0, outcome).forms[0] }
            }
            // A Close's no answer defers its safety follow-up, bounded (`garageCloseFollowUp`).
            if operation.stepAction == .garageClose && outcome == .noAnswer {
                operation.followUpUntil = now.addingTimeInterval(garageCloseFollowUpFor)
            }
            state.doorOperation = operation
            return (true, true)
        })
    }

    /// Applies a Close's deferred safety follow-up once (`garageCloseFollowUp`): "Garage didn't
    /// close" holds the row with Try again; closed or unconfirmed just ends it. Returns the
    /// snapshot only to the one caller that applied it, so the notification is posted once.
    public func settleGarageCloseFollowUp(expectedScope: String, operationID: String, result: GarageCloseFollowUp,
                                          reading: HaStateReading?, now: Date = .now) throws -> HaStoreSnapshot? {
        guard result != .waiting else { return nil }
        return try progressResult(transactCommands { state -> (changed: Bool, value: Bool) in
            guard state.scope == expectedScope, var operation = state.doorOperation, operation.id == operationID,
                  !operation.pending, operation.followUpDone != true,
                  garageCloseFollowUp(operation, reading: reading, now: now) == result else { return (false, false) }
            operation.followUpDone = true
            if result == .didntClose, let step = operation.stepAction {
                operation.outcome = .wrongEnd
                operation.error = widgetHeldLine(step, .wrongEnd).forms[0]
                operation.heldSince = reading.flatMap { doorFromState($0.json)?.since } ?? now
                operation.endedAt = reading?.checkedAt ?? now
            }
            if let reading { state.keep(reading) }
            state.doorOperation = operation
            return (true, true)
        })
    }

    /// A tap that arrived while this garage's own command runs: it sends nothing, and the row
    /// says so ("Still moving · wait") for `garageDuplicateTapShownFor`.
    public func noteDoorDuplicateTap(expectedScope: String, entityID: String, now: Date = .now) throws -> HaStoreSnapshot? {
        try progressResult(transactCommands { state -> (changed: Bool, value: Bool) in
            guard state.scope == expectedScope, var operation = state.doorOperation, operation.pending,
                  operation.entityID == entityID else { return (false, false) }
            operation.duplicateTapAt = now
            state.doorOperation = operation
            return (true, true)
        })
    }

    /// Check again on a held garage line: the next reading after `now` ends the hold. A step
    /// still pending past its deadline is ended as no answer first. Never a send.
    public func recheckDoorOperation(expectedScope: String, operationID: String, now: Date = .now) throws -> HaStoreSnapshot? {
        try progressResult(transactCommands { state -> (changed: Bool, value: Bool) in
            guard state.scope == expectedScope, var operation = state.doorOperation, operation.id == operationID,
                  let step = operation.stepAction else { return (false, false) }
            if operation.pending {
                guard now >= operation.startedAt.addingTimeInterval(step.timing.deadline) else { return (false, false) }
                operation.endedAt = now
                operation.outcome = .noAnswer
                operation.error = widgetHeldLine(step, .noAnswer).forms[0]
            }
            operation.recheckAt = now
            state.doorOperation = operation
            state.collectionReads.removeValue(forKey: "doors")
            return (true, true)
        })
    }

    /// A widget reload's read-only check of a pending garage step whose own wait may have ended
    /// with the extension: HA at the target confirms it; past the deadline it is no answer.
    public func settleGarageStep(expectedScope: String, operationID: String, reading: HaStateReading,
                                 now: Date = .now) throws -> HaStoreSnapshot? {
        try progressResult(transactCommands { state -> (changed: Bool, value: Bool) in
            guard state.scope == expectedScope, var operation = state.doorOperation, operation.id == operationID,
                  operation.pending, let step = operation.stepAction, let action = DoorAction(rawValue: operation.action),
                  reading.checkedAt >= operation.startedAt,
                  let door = doorCommandObservation(reading, entityID: operation.entityID, now: now) else { return (false, false) }
            state.keep(reading)
            if action.done(door.state) {
                operation.endedAt = now
            } else if now >= operation.startedAt.addingTimeInterval(step.timing.deadline) {
                let outcome = garageWindowOutcome(step, reading: reading, entityID: operation.entityID,
                                                  startedAt: operation.startedAt)
                operation.endedAt = now
                operation.outcome = outcome
                operation.heldSince = door.since
                operation.error = widgetHeldLine(step, outcome).forms[0]
                if step == .garageClose && outcome == .noAnswer {
                    operation.followUpUntil = now.addingTimeInterval(garageCloseFollowUpFor)
                }
            }
            state.doorOperation = operation
            return (true, true)
        })
    }

    // MARK: Lock

    /// Ends this lock step: confirmed (`outcome` nil, the operation goes), or held in place.
    public func finishLockStep(expectedScope: String, operationID: String, outcome: WidgetHeldOutcome?,
                               heldSince: Date?, now: Date = .now) throws -> HaStoreSnapshot? {
        try progressResult(transactCommands { state -> (changed: Bool, value: Bool) in
            guard state.scope == expectedScope, var operation = state.alarmOperation,
                  operation.id == operationID, operation.pending, let step = operation.stepAction else { return (false, false) }
            if let outcome {
                operation.outcome = outcome
                operation.endedAt = now
                operation.heldSince = heldSince
                operation.error = widgetHeldLine(step, outcome).forms[0]
                state.alarmOperation = operation
            } else {
                state.alarmOperation = nil
            }
            state.alarmRevision = UUID().uuidString
            return (true, true)
        })
    }

    /// Check again on a held lock line: the next reading after `now` decides it
    /// (`lockHeldDecision`). A step still pending past its deadline is ended as no answer first.
    public func recheckLockOperation(expectedScope: String, operationID: String, now: Date = .now) throws -> HaStoreSnapshot? {
        try progressResult(transactCommands { state -> (changed: Bool, value: Bool) in
            guard state.scope == expectedScope, var operation = state.alarmOperation, operation.id == operationID,
                  let step = operation.stepAction else { return (false, false) }
            if operation.pending {
                guard now >= operation.startedAt.addingTimeInterval(step.timing.deadline) else { return (false, false) }
                operation.outcome = .noAnswer
                operation.endedAt = now
                operation.error = widgetHeldLine(step, .noAnswer).forms[0]
            }
            operation.recheckAt = now
            state.alarmOperation = operation
            state.alarmRevision = UUID().uuidString
            return (true, true)
        })
    }

    /// A widget reload's read-only check of a pending lock step (see `settleGarageStep`).
    public func settleLockStep(expectedScope: String, operationID: String, reading: HaStateReading,
                               now: Date = .now) throws -> HaStoreSnapshot? {
        try progressResult(transactCommands { state -> (changed: Bool, value: Bool) in
            guard state.scope == expectedScope, var operation = state.alarmOperation, operation.id == operationID,
                  operation.pending, let step = operation.stepAction, reading.checkedAt >= operation.startedAt,
                  let observed = alarmObservation(reading, entityID: operation.entityID) else { return (false, false) }
            state.keep(reading)
            if observed.state == (step == .lock ? "locked" : "unlocked") {
                state.alarmOperation = nil
                state.alarmRevision = UUID().uuidString
            } else if now >= operation.startedAt.addingTimeInterval(step.timing.deadline) {
                let outcome = lockWindowOutcome(step, reading: reading, entityID: operation.entityID,
                                                startedAt: operation.startedAt)
                operation.outcome = outcome
                operation.endedAt = now
                operation.heldSince = observed.lastChanged
                operation.error = widgetHeldLine(step, outcome).forms[0]
                state.alarmOperation = operation
                state.alarmRevision = UUID().uuidString
            }
            return (true, true)
        })
    }
}

/// Whether `previous` lets an Unlock go to a jammed lock now: this door's own Unlock, held as
/// jammed, within `unlockRetryWindow` (security review of Android #61). The store checks it at
/// send time under its lock; the card draws "Try again" on the key only when it holds.
public func lockJammedUnlockRetryAllowed(_ previous: AlarmOperation?, entityID: String, now: Date) -> Bool {
    guard let previous, previous.entityID == entityID, !previous.pending,
          previous.outcome == .jammed else { return false }
    return previous.unlockRetryOpen(now: now)
}

/// The snapshot after a transaction that applied, nil after one that was refused.
private func progressResult(_ result: (snapshot: HaStoreSnapshot, value: Bool)) -> HaStoreSnapshot? {
    result.value ? result.snapshot : nil
}
