import Foundation

/// How the front door stands after a Lock or Unlock that a Disarm took the card over from.
public enum LockAfterDisarm: Sendable, Equatable {
    case locked, notLocked
    /// No answer, no state, or the lock still locks.
    case unknown
}

/// A Disarm took the card over from `operation`, a Lock or Unlock whose request had left: its step says nothing more and isn't repeated.
/// When the door's rest is over (`LockRetryLeft`) the lock is read once, and what it says is kept (`keep`), so the card can show it. Never a
/// command. nil: not such a step, or the card has sent the door another command since.
public func lockAfterDisarm(_ operation: AlarmOperation, left: @Sendable () throws -> LockRetryLeft?,
                            read: @Sendable () async throws -> HaStateReading, keep: @Sendable (HaStateReading) throws -> Void,
                            sleep: @Sendable (TimeInterval) async throws -> Void,
                            now: @Sendable () -> Date = { .now }) async throws -> LockAfterDisarm? {
    guard operation.stepAction != nil, let mark = try left(), mark.operationID == operation.id else { return nil }
    try await sleep(min(max(0, mark.doorUntil.timeIntervalSince(now())), lockRetryOver))
    guard try left() == mark else { return nil }
    let reading: HaStateReading?
    do { reading = try await read() } catch {
        try Task.checkCancellation()
        reading = nil       // told as unknown
    }
    guard try left() == mark else { return nil }
    guard let reading, let state = alarmObservation(reading, entityID: operation.entityID)?.state else { return .unknown }
    try keep(reading)
    switch state {
    case "locked": return .locked
    case "unlocked", "open", "jammed", "unlocking", "opening": return .notLocked
    default: return .unknown
    }
}
