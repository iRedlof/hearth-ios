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
    /// The longest map period while the map host refuses even a new session (the backoff
    /// doubles from `mapEvery` up to this).
    public static let mapBackoffLimit: TimeInterval = 3600

    /// A session younger than this is "new": a 401 on it means the host refuses even a fresh
    /// sign-in, so signing in again would only burn the hourly cap (ruling R15).
    public static let freshSession: TimeInterval = 120

    /// The map period after `refusals` new sessions in a row were refused: 10, 20, 40, then 60 min.
    /// The account-host reads back off on the same steps (final review MINOR 4).
    static func mapBackoff(refusals: Int) -> TimeInterval {
        min(mapEvery * pow(2, Double(max(1, refusals))), mapBackoffLimit)
    }
}

/// When each periodic job is next due. A value type: every step returns a new schedule.
///
/// A read slot is used only when the read actually happens, so a read skipped for want of a
/// session happens as soon as there is one. Every step also pulls each time in to at most one
/// period ahead, so a clock stepped backwards never stalls the reads or the prune.
/// `mapPeriod` is the current map period: `mapEvery`, or longer while backing off.
struct ReadSchedule: Equatable, Sendable {
    let nextMap: Date
    let nextAccount: Date
    let nextPrune: Date
    var mapPeriod: TimeInterval = ReadPolicy.mapEvery

    /// At boot: both reads are due at once; the prune waits for the next 03:00.
    static func boot(at now: Date, days: LocalDays) -> ReadSchedule {
        ReadSchedule(nextMap: now, nextAccount: now,
                     nextPrune: days.next(hour: ReadPolicy.pruneHour, after: now))
    }

    func normalized(at now: Date, days: LocalDays) -> ReadSchedule {
        ReadSchedule(nextMap: min(nextMap, now + mapPeriod),
                     nextAccount: min(nextAccount, now + ReadPolicy.accountEvery),
                     nextPrune: min(nextPrune, days.next(hour: ReadPolicy.pruneHour, after: now)),
                     mapPeriod: mapPeriod)
    }

    func mapDue(at now: Date) -> Bool { now >= nextMap }
    func accountDue(at now: Date) -> Bool { now >= nextAccount }
    func pruneDue(at now: Date) -> Bool { now >= nextPrune }

    func afterMap(at now: Date, period: TimeInterval = ReadPolicy.mapEvery) -> ReadSchedule {
        ReadSchedule(nextMap: now + period, nextAccount: nextAccount, nextPrune: nextPrune, mapPeriod: period)
    }

    func afterAccount(at now: Date) -> ReadSchedule {
        ReadSchedule(nextMap: nextMap, nextAccount: now + ReadPolicy.accountEvery, nextPrune: nextPrune,
                     mapPeriod: mapPeriod)
    }

    func afterPrune(at now: Date, days: LocalDays) -> ReadSchedule {
        ReadSchedule(nextMap: nextMap, nextAccount: nextAccount,
                     nextPrune: days.next(hour: ReadPolicy.pruneHour, after: now), mapPeriod: mapPeriod)
    }
}
