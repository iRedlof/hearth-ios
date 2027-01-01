import Foundation

/// How the front door stands after a Lock that a Disarm took the card over from.
public enum LockAfterDisarm: Sendable, Equatable {
    case locked, notLocked
    /// No answer, no state, or the lock still moves.
    case unknown
}

/// A Disarm took the card over from `operation`, a Lock whose request had left: its step says nothing more and isn't repeated. With
/// Safety alerts on (`enabled`) the lock is read once when the door's rest is over (`LockRetryLeft`), so a door that stayed open is still
/// told. Never a command, and nothing is written. nil: not such a Lock, or the door has had another command since.
public func lockAfterDisarm(_ operation: AlarmOperation, enabled: Bool, left: @Sendable () throws -> LockRetryLeft?,
                            read: @Sendable () async throws -> HaStateReading, sleep: @Sendable (TimeInterval) async throws -> Void,
                            now: @Sendable () -> Date = { .now }) async throws -> LockAfterDisarm? {
    guard enabled, operation.action == LockAction.lock.rawValue, let mark = try left(), mark.operationID == operation.id else { return nil }
    try await sleep(min(max(0, mark.doorUntil.timeIntervalSince(now())), lockRetryOver))
    guard try left() == mark else { return nil }
    let reading: HaStateReading?
    do { reading = try await read() } catch {
        try Task.checkCancellation()
        reading = nil       // told as unknown
    }
    guard try left() == mark else { return nil }
    switch reading.flatMap({ alarmObservation($0, entityID: operation.entityID)?.state }) {
    case "locked": return .locked
    case "unlocked", "open", "jammed", "unlocking", "opening": return .notLocked
    default: return .unknown
    }
}
