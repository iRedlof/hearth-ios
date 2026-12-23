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
    /// sign-in, so signing in again would only burn the hourly cap (ruling R15) and, as on
    /// 2026-12-10, trip DataDome. Reads back off and actions fail instead (`newSessionRefused`).
    public static let freshSession: TimeInterval = 300

    /// The map period after `refusals` new sessions in a row were refused: 10, 20, 40, then 60 min.
    /// The account-host reads back off on the same steps (final review MINOR 4).
    static func mapBackoff(refusals: Int) -> TimeInterval {
        min(mapEvery * pow(2, Double(max(1, refusals))), mapBackoffLimit)
    }
}

/// The reads the owner waits on during a run (0.3.15, the owner's day on production 0.3.14).
public enum LiveReadPolicy {
    /// A live session's numbers (kW, kWh, time) during a run: every 2.5 min. At the 5-min map pace
    /// the Live Activity moved only every 5 min, and every 10 min when the numbers stood still
    /// (`PushPolicy.refreshAfter`). With no run, the 5-min pace stays.
    public static let chargingDetailEvery: TimeInterval = 150
    /// An owner's refresh during a run pulls the run's next map read forward to now, at most this
    /// often per account: a map read this recent pulls nothing.
    public static let refreshGap: TimeInterval = 20
    /// A paced read that follows the map read is timed from that read's start while the reply took
    /// no longer than this (QA-54): the run's reads start evenly, ChargePoint's replies do not. A slower
    /// one is timed from its end, so no two paced reads are ever closer than the pace less this.
    static let paceSlack: TimeInterval = 5
    /// A refresh pulls the session's numbers forward at most this often.
    public static let refreshDetailGap: TimeInterval = 60
    /// The reads owner refreshes may pull forward per account in any rolling hour (status and
    /// numbers); past it, a refresh pulls nothing and the run keeps its own pace.
    public static let refreshCallsPerHour = 60
}

/// When each periodic job is next due. A value type: every step returns a new schedule.
///
/// A read slot is used only when the read actually happens, so a read skipped for want of a
/// session happens as soon as there is one. Every step also pulls each time in to at most one
/// period ahead, so a clock stepped backwards never stalls the reads or the prune.
/// `mapPeriod` is the current map period: `mapEvery`, or longer while backing off.
///
/// `idleReads` is false in the sandbox (`SandboxRules`): its reads are due only while a run is
/// active. The first reads after boot wait `stagger` (the account's slot, `ChargePointGate`), so
/// several accounts never read at the same moment.
struct ReadSchedule: Equatable, Sendable {
    private(set) var nextMap: Date
    private(set) var nextAccount: Date
    private(set) var nextPrune: Date
    var mapPeriod: TimeInterval = ReadPolicy.mapEvery
    private(set) var idleReads = true

    init(nextMap: Date, nextAccount: Date, nextPrune: Date, mapPeriod: TimeInterval = ReadPolicy.mapEvery,
         idleReads: Bool = true) {
        self.nextMap = nextMap
        self.nextAccount = nextAccount
        self.nextPrune = nextPrune
        self.mapPeriod = mapPeriod
        self.idleReads = idleReads
    }

    /// At boot: both reads are due at once (after `stagger`); the prune waits for the next 03:00.
    static func boot(at now: Date, days: LocalDays, idleReads: Bool = true, stagger: TimeInterval = 0) -> ReadSchedule {
        ReadSchedule(nextMap: now + stagger, nextAccount: now + stagger,
                     nextPrune: days.next(hour: ReadPolicy.pruneHour, after: now), idleReads: idleReads)
    }

    func normalized(at now: Date, days: LocalDays) -> ReadSchedule {
        changed {
            $0.nextMap = min(nextMap, now + mapPeriod)
            $0.nextAccount = min(nextAccount, now + ReadPolicy.accountEvery)
            $0.nextPrune = min(nextPrune, days.next(hour: ReadPolicy.pruneHour, after: now))
        }
    }

    /// Whether the map read is due; `running`: a run is active (the sandbox reads only then).
    func mapDue(at now: Date, running: Bool = true) -> Bool { now >= nextMap && (idleReads || running) }
    func accountDue(at now: Date, running: Bool = true) -> Bool { now >= nextAccount && (idleReads || running) }
    func pruneDue(at now: Date) -> Bool { now >= nextPrune }

    func afterMap(at now: Date, period: TimeInterval = ReadPolicy.mapEvery) -> ReadSchedule {
        changed {
            $0.nextMap = now + period
            $0.mapPeriod = period
        }
    }

    /// The same schedule with the next map read at `next` (the run's cadence, `RunCadence`).
    func withNextMap(_ next: Date) -> ReadSchedule { changed { $0.nextMap = next } }

    func afterAccount(at now: Date) -> ReadSchedule { changed { $0.nextAccount = now + ReadPolicy.accountEvery } }

    func afterPrune(at now: Date, days: LocalDays) -> ReadSchedule {
        changed { $0.nextPrune = days.next(hour: ReadPolicy.pruneHour, after: now) }
    }

    private func changed(_ change: (inout ReadSchedule) -> Void) -> ReadSchedule {
        var next = self
        change(&next)
        return next
    }
}

/// The map read's cadence while the brain has a run (spec §5.3, Global Constraints): every
/// `active` seconds in line, held at a charger or charging (as 0.3.20, 0.3.25 F-58), at least
/// `inLineFloor` apart while snoozed and for a queue with no run (`inLine`, 0.3.23), and every
/// `nearDeadline` seconds from `deadlineLead` before an offer's or hold's deadline
/// until it passes. With no run, or a run with no waitlist, Phase 1's `ReadPolicy.mapEvery`
/// applies. Both rates are add-on options (`active_read_seconds`, `deadline_read_seconds`); the
/// floors are compiled in and on by default (`floored`), so an option can only ever make the
/// in-line and near-deadline reads slower, never faster (every extra call is DataDome risk on the
/// owner's real account). Only the engine's own tests turn them off, to drive Auto at 30 s / 5 s.
public struct RunCadence: Sendable, Equatable {
    public static let activeRange: ClosedRange<Int> = 5...300
    public static let deadlineRange: ClosedRange<Int> = 2...60
    public static let defaultActiveSeconds = 30
    public static let defaultDeadlineSeconds = 5
    /// The fast reads start this long before a known deadline (0.3.23: 2 min, was 3).
    public static let deadlineLead: TimeInterval = 120
    /// A queue with no run, and a run's snooze, are never read closer than this, whatever
    /// `active_read_seconds` says (0.3.23; a run in line reads at `active`, 0.3.25).
    public static let inLineFloor: TimeInterval = 60
    /// The near-deadline reads are never closer than this, whatever `deadline_read_seconds` says.
    public static let deadlineFloor: TimeInterval = 10

    public let active: TimeInterval
    public let deadline: TimeInterval
    /// Whether `inLineFloor` and `deadlineFloor` apply (0.3.23): always, except in the engine's
    /// own tests.
    public let floored: Bool

    /// Values outside the ranges are clamped into them; the deadline rate is never slower than
    /// the active one.
    public init(activeSeconds: Int = defaultActiveSeconds, deadlineSeconds: Int = defaultDeadlineSeconds,
                floored: Bool = true) {
        let active = min(max(activeSeconds, Self.activeRange.lowerBound), Self.activeRange.upperBound)
        let deadline = min(max(deadlineSeconds, Self.deadlineRange.lowerBound), Self.deadlineRange.upperBound)
        self.active = TimeInterval(active)
        self.deadline = TimeInterval(min(deadline, active))
        self.floored = floored
    }

    /// The period of a queue with no run and of a run's snooze: `active`, never under `inLineFloor`.
    var inLine: TimeInterval { floored ? max(active, Self.inLineFloor) : active }

    /// The period near a deadline: `deadline`, but never under `deadlineFloor` nor over `base`.
    func nearDeadline(base: TimeInterval) -> TimeInterval {
        min(floored ? max(deadline, Self.deadlineFloor) : deadline, base)
    }

    /// When the map read after one at `now` is due. `tracking`: a run is active and the account
    /// is in line or charging; `snoozed`: the run is snoozed (read at `inLine`), else at `active`;
    /// `deadline`: the offer's (or hold's) deadline, when one is known.
    func nextMapRead(after now: Date, tracking: Bool, snoozed: Bool = false, deadline due: Date?) -> Date {
        guard tracking else { return now + ReadPolicy.mapEvery }
        let base = snoozed ? inLine : active
        guard let due, now < due else { return now + base }
        let windowStart = due - Self.deadlineLead
        if now >= windowStart { return now + nearDeadline(base: base) }
        return min(now + base, windowStart)
    }
}
