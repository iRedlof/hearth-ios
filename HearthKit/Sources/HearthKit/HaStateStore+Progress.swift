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
    var armCheck: ArmSafetyCheck?
    var lockCheck: LockSafetyCheck?
    var toldFailures: [String: ToldFailure]?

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
            // A Close's no answer defers its safety follow-up, bounded (`garageCloseFollowUp`); one
            // that definitely didn't close owes its notification (`takeGarageCloseAlert`).
            garageCloseEnding(&operation, outcome: outcome, now: now)
            state.doorOperation = operation
            return (true, true)
        })
    }

    /// Lets the garage step send its one command, at send time (`widgetDispatchDeadline`): only
    /// this card's own pending, not yet sent step, within 5 s of its start. Marks it dispatched.
    public func claimGarageStepDispatch(expectedScope: String, operationID: String, now: Date = .now,
                                        preflightEnded: Date? = nil,
                                        monotonicAge: TimeInterval? = nil) throws -> WidgetDispatchClaim {
        try transactCommands { state -> (changed: Bool, value: WidgetDispatchClaim) in
            guard state.scope == expectedScope, var operation = state.doorOperation, operation.id == operationID,
                  operation.pending, !operation.delivered,
                  operation.actionRevision == state.doorActionRevision else { return (false, .notCurrent) }
            if let expiry = widgetDispatchExpiry(tap: operation.startedAt, preflightEnded: preflightEnded, now: now,
                                                 monotonicAge: monotonicAge) { return (false, .late(expiry)) }
            operation.delivered = true
            operation.dispatchedAt = now
            state.doorOperation = operation
            return (true, .claimed)
        }.value
    }

    /// The garage step's send may have reached HA (timeout, lost connection, 5xx): it ends as no answer.
    public func markGarageSendUncertain(expectedScope: String, operationID: String) throws {
        _ = try transactCommands { state -> (changed: Bool, value: Bool) in
            guard state.scope == expectedScope, var operation = state.doorOperation, operation.id == operationID,
                  operation.pending else { return (false, false) }
            operation.sendUncertain = true
            state.doorOperation = operation
            return (true, true)
        }
    }

    /// Takes a Close's owed notification, once: whichever path ended it (the step's own wait, the
    /// widget's read, the store's expiry, the deferred follow-up) and whichever asks first posts it.
    /// Returns the id of the Close that owed it (the caller cancels that one's scheduled notice
    /// only, R2); nil: nothing owed.
    public func takeGarageCloseAlert(expectedScope: String) throws -> String? {
        try transactCommands { state -> (changed: Bool, value: String?) in
            guard state.scope == expectedScope, var operation = state.doorOperation else { return (false, nil) }
            if let owing = operation.carriedCloseAlertFrom {
                // The replaced operation's owed alert (N4).
                operation.carriedCloseAlertFrom = nil
                state.doorOperation = operation
                return (true, owing)
            }
            guard operation.closeAlertDue == true, operation.closeAlertDone != true else { return (false, nil) }
            operation.closeAlertDone = true
            state.doorOperation = operation
            return (true, operation.id)
        }.value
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
                operation.closeAlertDue = true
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
                                                  dispatchedAt: operation.dispatchedAt, sendUncertain: operation.sendUncertain == true)
                operation.endedAt = now
                operation.outcome = outcome
                operation.heldSince = door.since
                operation.error = widgetHeldLine(step, outcome).forms[0]
                garageCloseEnding(&operation, outcome: outcome, now: now)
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

    /// Lets the lock step send its one command, at send time: this card's own pending, not yet
    /// sent step, within the dispatch deadline; a jammed Unlock retry only within its window (#222 M3).
    public func claimLockStepDispatch(expectedScope: String, operationID: String, now: Date = .now,
                                      preflightEnded: Date? = nil,
                                      monotonicAge: TimeInterval? = nil) throws -> WidgetDispatchClaim {
        try transactCommands { state -> (changed: Bool, value: WidgetDispatchClaim) in
            guard state.scope == expectedScope, var operation = state.alarmOperation, operation.id == operationID,
                  operation.pending, operation.dispatchedAt == nil else { return (false, .notCurrent) }
            if let expiry = widgetDispatchExpiry(tap: operation.startedAt, preflightEnded: preflightEnded, now: now,
                                                 monotonicAge: monotonicAge) { return (false, .late(expiry)) }
            // The jammed Unlock's 30 s window, stamped when it began after device auth, at send time.
            guard operation.jammedRetry != true || operation.jammedRetryUntil.map({ now <= $0 }) == true
            else { return (false, .late(nil)) }
            operation.dispatchedAt = now
            state.alarmOperation = operation
            // With the claim itself: a command that may have left never owes an alert no reading can settle.
            if state.lockCheck?.operationID == operationID { state.lockCheck?.sends(now: now) }
            if state.armCheck?.operationID == operationID { state.armCheck?.leaves(now: now) }
            return (true, .claimed)
        }.value
    }

    /// The lock step's send may have reached HA: no Safety retry may follow it.
    public func markLockSendUncertain(expectedScope: String, operationID: String) throws {
        _ = try transactCommands { state -> (changed: Bool, value: Bool) in
            guard state.scope == expectedScope, var operation = state.alarmOperation, operation.id == operationID,
                  operation.pending else { return (false, false) }
            operation.sendUncertain = true
            state.alarmOperation = operation
            return (true, true)
        }
    }

    /// Safety alerts' Lock retry (F-59) begins on this held step: only a Lock held after a definite
    /// failure of a send whose delivery was known, with no newer command. While it runs the card
    /// reads "Still locking" and the store refuses taps.
    public func beginLockSafetyRetry(expectedScope: String, operationID: String, now: Date = .now) throws -> Bool {
        try transactCommands { state -> (changed: Bool, value: Bool) in
            guard state.scope == expectedScope, var operation = state.alarmOperation, operation.id == operationID,
                  !operation.pending, operation.stepAction == .lock, !alarmRetryActive(operation, now: now),
                  operation.sendUncertain != true,
                  operation.outcome?.isDefiniteFailure == true else { return (false, false) }
            operation.retrying = true
            operation.retryAliveAt = now
            state.alarmOperation = operation
            state.alarmRevision = UUID().uuidString
            return (true, true)
        }.value
    }

    /// Each of the retry's sends, claimed under the store's lock: still this step's retry.
    public func claimLockSafetyRetrySend(expectedScope: String, operationID: String, now: Date = .now) throws -> Bool {
        try transactCommands { state -> (changed: Bool, value: Bool) in
            guard state.scope == expectedScope, var operation = state.alarmOperation, operation.id == operationID,
                  alarmRetryActive(operation, now: now) else { return (false, false) }
            operation.retryAliveAt = now   // a sign of life: its call is about to be in flight
            // From here it may have been sent, even if this process dies: "wasn't sent" goes.
            if operation.outcome == .refusedNotSent || operation.outcome == .refusedUnconfirmed {
                operation.outcome = .refused
                operation.error = widgetHeldLine(.lock, .refused).forms[0]
            }
            state.alarmOperation = operation
            return (true, true)
        }.value
    }

    /// A Safety retry attempt starts: a sign of life, so the card stays the retry's while it runs.
    public func touchLockSafetyRetry(expectedScope: String, operationID: String, now: Date = .now) throws {
        _ = try transactCommands { state -> (changed: Bool, value: Bool) in
            guard state.scope == expectedScope, var operation = state.alarmOperation, operation.id == operationID,
                  alarmRetryActive(operation, now: now) else { return (false, false) }
            operation.retryAliveAt = now
            state.alarmOperation = operation
            return (true, true)
        }
    }

    /// An Alarm action its dispatch deadline stopped before it was sent (F-62): held as "Arm
    /// wasn't sent · Check again", whose key re-reads only.
    public func finishAlarmNotSent(expectedScope: String, operationID: String, now: Date = .now) throws -> HaStoreSnapshot? {
        try progressResult(transactCommands { state -> (changed: Bool, value: Bool) in
            guard state.scope == expectedScope, var operation = state.alarmOperation, operation.id == operationID,
                  operation.pending else { return (false, false) }
            operation.notSent = true
            if operation.action == AlarmAction.disarm.rawValue { operation.endedAt = now }
            operation.error = alarmNotSentTitle(operation.action) + " · " + widgetCheckAgain
            state.alarmOperation = operation
            state.alarmRevision = UUID().uuidString
            return (true, true)
        })
    }

    /// An Arm that changed nothing: the panel is in `state`, not by this tap (`armLeftWords`).
    public func finishArmLeft(expectedScope: String, operationID: String, state left: String, now: Date = .now) throws -> HaStoreSnapshot? {
        try progressResult(transactCommands { state -> (changed: Bool, value: Bool) in
            guard state.scope == expectedScope, var operation = state.alarmOperation, operation.id == operationID,
                  operation.pending else { return (false, false) }
            operation.left = left
            operation.endedAt = now
            operation.error = armLeftWords(left, action: operation.action)
            state.alarmOperation = operation
            state.alarmRevision = UUID().uuidString
            return (true, true)
        })
    }

    /// The retry ended: locked (the held line goes) or not (the held line stays, taps allowed again).
    public func endLockSafetyRetry(expectedScope: String, operationID: String, locked: Bool) throws {
        _ = try transactCommands { state -> (changed: Bool, value: Bool) in
            guard state.scope == expectedScope, var operation = state.alarmOperation, operation.id == operationID,
                  operation.retrying == true else { return (false, false) }
            if locked { state.alarmOperation = nil } else {
                operation.retrying = false
                state.alarmOperation = operation
            }
            state.alarmRevision = UUID().uuidString
            return (true, true)
        }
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
                                                dispatchedAt: operation.dispatchedAt)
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

    /// A card's reading of a running Arm, in case iOS stopped the look that waited for it (QA-462): ends it, so Disarm is
    /// there, if the panel, read after the Arm was sent, is armed as asked or arming: then it has arrived. Once the
    /// request can't be on its way any more, any state with a Disarm ends it. Only "armed as asked" counts as armed; the
    /// rest may have gone through, so nothing sends it again. A panel that reads off leaves it running.
    public func settleArm(expectedScope: String, operationID: String, reading: HaStateReading) throws -> HaStoreSnapshot? {
        try progressResult(transactCommands { state -> (changed: Bool, value: Bool) in
            guard state.scope == expectedScope, var operation = state.alarmOperation, operation.id == operationID,
                  operation.pending, let arm = AlarmAction(rawValue: operation.action), arm.isArm,
                  let sent = operation.dispatchedAt, reading.checkedAt > sent,
                  let panel = alarmObservation(reading, entityID: operation.entityID)?.state else { return (false, false) }
            let requestOver = reading.checkedAt >= sent.addingTimeInterval(armRequestOver)
            guard panel == arm.target || panel == "arming" || (requestOver && actionsFor(panel).contains(.disarm)) else { return (false, false) }
            state.keep(reading)
            if panel == arm.target {
                state.alarmOperation = nil
            } else {
                operation.sendUncertain = true   // as far as this reading can tell
                operation.error = "Couldn't confirm · Refresh to check"
                state.alarmOperation = operation
            }
            state.alarmRevision = UUID().uuidString
            return (true, true)
        })
    }
}

/// So long after its send an Arm's request is over: it gives up after 10 s without an answer.
let armRequestOver: TimeInterval = 15

/// How a garage step's ending arms the Close's safety: a no answer defers the follow-up (bounded);
/// a definite failure (the wrong end, a 4xx refusal) owes the notification at once.
func garageCloseEnding(_ operation: inout DoorOperation, outcome: WidgetHeldOutcome?, now: Date) {
    guard operation.stepAction == .garageClose, let outcome else { return }
    switch outcome {
    case .noAnswer, .refusedUnconfirmed: operation.followUpUntil = now.addingTimeInterval(garageCloseFollowUpFor)
    case .wrongEnd, .refused, .refusedNotSent: operation.closeAlertDue = true
    case .jammed, .stillMoving, .notSent: break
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
