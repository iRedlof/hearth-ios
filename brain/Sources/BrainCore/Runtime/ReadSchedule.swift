import Foundation

/// Fixed values of the reader loop (plan "Global Constraints", spec §5.3: no run is active in
/// phase 1).
public enum ReadPolicy {
    /// Map host `user_status`: every 5 min.
    public static let mapEvery: TimeInterval = 300
    /// Account host `profile`: every 30 min.
    public static let accountEvery: TimeInterval = 1800
    /// Local hour of the daily prune (in the HA time zone).
    public static let pruneHour = 3
    public static let defaultRetentionDays = 90
    /// Requests the snapshot carries, newest first.
    public static let snapshotRequests = 50
    /// The loop never wakes again sooner than this, so nothing can make it spin.
    public static let shortestNap: TimeInterval = 1
}

/// When each periodic job is next due. A value type: every step returns a new schedule.
///
/// A read slot is used only when the read actually happens, so a read skipped for want of a
/// session happens as soon as there is one. Every step also pulls each time in to at most one
/// period ahead, so a clock stepped backwards never stalls the reads or the prune.
struct ReadSchedule: Equatable, Sendable {
    let nextMap: Date
    let nextAccount: Date
    let nextPrune: Date

    /// At boot: both reads are due at once; the prune waits for the next 03:00.
    static func boot(at now: Date, days: LocalDays) -> ReadSchedule {
        ReadSchedule(nextMap: now, nextAccount: now,
                     nextPrune: days.next(hour: ReadPolicy.pruneHour, after: now))
    }

    func normalized(at now: Date, days: LocalDays) -> ReadSchedule {
        ReadSchedule(nextMap: min(nextMap, now + ReadPolicy.mapEvery),
                     nextAccount: min(nextAccount, now + ReadPolicy.accountEvery),
                     nextPrune: min(nextPrune, days.next(hour: ReadPolicy.pruneHour, after: now)))
    }

    func mapDue(at now: Date) -> Bool { now >= nextMap }
    func accountDue(at now: Date) -> Bool { now >= nextAccount }
    func pruneDue(at now: Date) -> Bool { now >= nextPrune }

    func afterMap(at now: Date) -> ReadSchedule {
        ReadSchedule(nextMap: now + ReadPolicy.mapEvery, nextAccount: nextAccount, nextPrune: nextPrune)
    }

    func afterAccount(at now: Date) -> ReadSchedule {
        ReadSchedule(nextMap: nextMap, nextAccount: now + ReadPolicy.accountEvery, nextPrune: nextPrune)
    }

    func afterPrune(at now: Date, days: LocalDays) -> ReadSchedule {
        ReadSchedule(nextMap: nextMap, nextAccount: nextAccount,
                     nextPrune: days.next(hour: ReadPolicy.pruneHour, after: now))
    }
}
