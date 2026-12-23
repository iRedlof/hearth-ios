import Foundation

// "Can't confirm" notices (roadmap, all platforms, from Android's P1 review): a Lock whose send's
// delivery was unknown and that no read after the send answered gets its safety notification
// deferred, like the garage Close. Two minutes past the window it says "Can't confirm Front Door
// locked · Check again": a re-read only, never "didn't lock", never Try again. A later definite
// reading gives the normal "Front Door didn't lock · Try again". It posts with Hearth in the
// foreground too (`houseSafetyAlertPresentsInForeground`).

/// What a later reading makes of a Lock's deferred notice.
public enum LockConfirmFollowUp: Equatable, Sendable {
    /// Nothing yet: keep waiting (the scheduled "Can't confirm" fires at the bound by itself).
    case waiting
    /// A reading after the send found it locked: the deferred notice goes, nothing to say.
    case locked
    /// A reading after the send found it unlocked, open or jammed: "<name> didn't lock · Try again".
    case didntLock
}

/// The bound: the Lock's window plus 2 min from its tap, when "Can't confirm" posts.
public func lockConfirmFollowUpAt(_ operation: AlarmOperation) -> Date? {
    guard operation.stepAction == .lock else { return nil }
    return operation.startedAt.addingTimeInterval(WidgetProgressAction.lock.timing.deadline + garageCloseFollowUpFor)
}

/// The deferred notice of a Lock of unknown delivery, given the newest reading of the lock. Nil:
/// none is owed (another action, a known delivery, or it was already decided).
public func lockConfirmFollowUp(_ operation: AlarmOperation, reading: HaStateReading?) -> LockConfirmFollowUp? {
    guard operation.stepAction == .lock, operation.sendUncertain == true, operation.confirmFollowUpDone != true,
          operation.confirmFollowUpUntil != nil else { return nil }
    guard let reading, let sent = operation.dispatchedAt, reading.checkedAt > sent,
          let observed = alarmObservation(reading, entityID: operation.entityID) else { return .waiting }
    switch observed.state {
    case "locked": return .locked
    case "unlocked", "open", "jammed": return .didntLock
    default: return .waiting
    }
}

/// The notices' words, with the lock's own name.
public enum LockSafetyText {
    public static func cantConfirm(_ name: String) -> String { "Can't confirm \(name) locked" }
    public static let cantConfirmBody = "Check again"
    public static func didntLock(_ name: String) -> String { "\(name) didn't lock" }
    public static let didntLockBody = "Try again"
    /// The pending "Can't confirm" notice for this step.
    public static func cantConfirmID(_ operationID: String) -> String { cantConfirmPrefix + operationID }
    static let cantConfirmPrefix = "safety-lock-unconfirmed-"
    public static let didntLockID = "safety-lock-didnt-lock"
}

/// What Safety alerts have scheduled, by id: it goes when they are switched off. Not Goodnight's own notice, which
/// doesn't depend on them.
public func goesWithSafetyAlerts(_ identifier: String) -> Bool {
    identifier == ArmSafetyText.alertID || identifier.hasPrefix(LockSafetyText.cantConfirmPrefix) || identifier.hasPrefix(GarageSafetyText.unconfirmedPrefix)
}

/// Safety alerts show while Hearth is in the foreground too (their ids start "safety-").
public func houseSafetyAlertPresentsInForeground(_ identifier: String) -> Bool { identifier.hasPrefix("safety-") }
