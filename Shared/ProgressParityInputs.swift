import Foundation
import HearthKit

/// The Alarm card's garage and front-door steps (progress transparency), for renders: each id is
/// a real card (`AlarmParityInputs`) with a step applied through the same rules the live card
/// uses, timed from the moment it is drawn so the ring and the time so far read true. Inert:
/// no scope, so no key is a control.
enum ProgressParityInputs {
    /// `progress-<id>`: garage steps on the two-row card, lock steps on it and on the single row.
    static let states = [
        "garage_named", "garage_waiting", "garage_timed", "garage_timed_50", "garage_nostop_waiting", "garage_nostop_timed",
        "garage_nostop_timed_50", "garage_still_moving", "garage_no_answer", "garage_didnt_open",
        "lock_named", "lock_waiting", "lock_timed", "lock_timed_20", "lock_no_answer", "lock_still_locking", "lock_didnt_lock", "lock_jammed",
        "unlock_named", "unlock_jammed_retry", "lock_single_named", "lock_single_no_answer",
    ]

    private static let garageID = "cover.garage"
    private static let lockID = "lock.front"

    static func snapshot(_ id: String, now: Date = .now) -> AlarmSnapshot {
        let single = id.hasPrefix("lock_single")
        let lockState = id.hasPrefix("unlock") ? "locked" : id == "lock_jammed" || id == "unlock_jammed_retry" ? "jammed"
            : id == "lock_still_locking" ? "locking" : "unlocked"
        var base = AlarmParityInputs.snapshot(single ? "disarmed" : "garage_closed")
        base = applyingLockState(base, lockState)
        if id.hasPrefix("garage") { return garage(id, base: base, now: now) }
        return lock(id, base: base, state: lockState, now: now)
    }

    private static func garage(_ id: String, base: AlarmSnapshot, now: Date) -> AlarmSnapshot {
        var base = base
        if id.hasPrefix("garage_nostop") { base.garage?.supportsStop = false }
        let ages: [String: TimeInterval] = ["garage_named": 1, "garage_waiting": 5, "garage_timed": 14, "garage_timed_50": 52,
            "garage_nostop_waiting": 5, "garage_nostop_timed": 14, "garage_nostop_timed_50": 52, "garage_still_moving": 6]
        let age = ages[id] ?? 61
        var operation = DoorOperation(entityID: garageID, action: "open", startedAt: now.addingTimeInterval(-age))
        if id == "garage_still_moving" { operation.duplicateTapAt = now.addingTimeInterval(-1) }
        if let outcome: WidgetHeldOutcome = ["garage_no_answer": .noAnswer, "garage_didnt_open": .refused][id] {
            operation.endedAt = now.addingTimeInterval(-1)
            operation.outcome = outcome
            operation.heldSince = now.addingTimeInterval(-3_600)
        }
        return alarmApplyingDoorOperation(base, operation, actionRevision: "", reading: nil, now: now)
    }

    private static func lock(_ id: String, base: AlarmSnapshot, state: String, now: Date) -> AlarmSnapshot {
        let action = id.hasPrefix("unlock") ? "unlock" : "lock"
        let age: TimeInterval = ["lock_named": 1, "lock_waiting": 5, "lock_timed": 12, "lock_timed_20": 22, "unlock_named": 1, "lock_single_named": 1][id] ?? 31
        var operation = AlarmOperation(entityID: lockID, action: action, startedAt: now.addingTimeInterval(-age))
        let outcomes: [String: WidgetHeldOutcome] = ["lock_no_answer": .noAnswer, "lock_single_no_answer": .noAnswer,
            "lock_still_locking": .noAnswer, "lock_didnt_lock": .wrongEnd, "lock_jammed": .jammed, "unlock_jammed_retry": .jammed]
        if let outcome = outcomes[id], let step = WidgetProgressAction(lock: action) {
            operation.outcome = outcome
            operation.endedAt = now.addingTimeInterval(-1)
            operation.heldSince = now.addingTimeInterval(-3_600)
            operation.error = widgetHeldLine(step, outcome).forms[0]
            if id == "lock_still_locking" { operation.recheckAt = now.addingTimeInterval(-0.5) }
        }
        let reading = HaStateReading(entityID: lockID,
            json: #"{"entity_id":"lock.front","state":"\#(state)","last_changed":"\#(ISO8601DateFormatter().string(from: now.addingTimeInterval(-3_600)))","attributes":{"friendly_name":"Front Door"}}"#,
            checkedAt: now)
        return alarmApplyingOperation(base, operation, lockReading: reading, now: now)
    }

    /// The fixture card with the front door in `state` (its row, its key).
    private static func applyingLockState(_ snapshot: AlarmSnapshot, _ state: String) -> AlarmSnapshot {
        var result = snapshot
        let view = lockStatusFor(state)
        result.doorState = view.title
        result.doorLocked = view.secure
        result.doorSince = nil
        result.doorAction = lockActionFor(state)
        return result
    }
}
