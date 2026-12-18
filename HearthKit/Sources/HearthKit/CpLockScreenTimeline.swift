import Foundation

/// A reading in a run (in line, an offer, charging) is old after this long with no word: the brain
/// pushes at least every 10 minutes during one (`CP_LIVE_BRAIN_STALE_SECONDS`).
public let CP_LOCK_ACTIVE_STALE_SECONDS: TimeInterval = CP_LIVE_BRAIN_STALE_SECONDS
/// Any other reading is old after this long (the idle widget's pace is far shorter).
public let CP_LOCK_IDLE_STALE_SECONDS: TimeInterval = 2 * 60 * 60
/// At most this many later entries in one Lock Screen timeline (a 30-minute offer by the minute).
public let CP_LOCK_MAX_ENTRIES = 40

/// How old the reading is when it is no longer kept current: the last read failed, or nothing
/// new has come for longer than its state allows. nil: current (or nothing was read).
public func cpLockStaleAge(_ input: CpLockInput, phase: CpLockPhase, now: Date) -> TimeInterval? {
    guard input.state != nil, let observedAt = input.observedAt else { return nil }
    let age = max(0, now.timeIntervalSince(observedAt))
    if input.readFailed || input.display.stale { return age }
    let allowed = phase.isActive ? CP_LOCK_ACTIVE_STALE_SECONDS : CP_LOCK_IDLE_STALE_SECONDS
    return age > allowed ? age : nil
}

/// The later moments the same reading reads differently, soonest first, so the widget moves with
/// no reload: each minute of a countdown (offer, hold, snooze) and its end, every 5 minutes of a
/// charge's ring until its move-by, the moment the reading turns old, and its age while old.
public func cpLockEntryDates(_ input: CpLockInput, phase: CpLockPhase, now: Date) -> [Date] {
    var dates: [Date] = []
    switch phase {
    case let .offer(timed), let .held(timed):
        if let deadline = timed.deadline, !timed.excluded { dates += cpLockMinuteMarks(until: deadline, after: now) }
    case let .snoozed(back, _, _):
        if let back { dates += cpLockMinuteMarks(until: back, after: now) }
    case let .charging(charging):
        if let moveBy = charging.moveBy, moveBy > now {
            dates += stride(from: 5 * 60.0, to: moveBy.timeIntervalSince(now), by: 5 * 60).map { now.addingTimeInterval($0) }
            dates.append(moveBy)
        }
    default: break
    }
    dates += cpLockStaleMarks(input, phase: phase, now: now)
    return Array(Set(dates.filter { $0 > now })).sorted().prefix(CP_LOCK_MAX_ENTRIES).map { $0 }
}

/// The moments the whole minutes left change ("19 min" becomes "18 min"), and the deadline.
func cpLockMinuteMarks(until deadline: Date, after now: Date) -> [Date] {
    let left = cpLockMinutesLeft(deadline, now: now)
    guard left > 0 else { return [] }
    return (0..<left).map { deadline.addingTimeInterval(-Double($0) * 60) }.filter { $0 > now }
}

/// When a current reading turns old, then its age every 5 minutes for an hour and hourly after.
private func cpLockStaleMarks(_ input: CpLockInput, phase: CpLockPhase, now: Date) -> [Date] {
    guard input.state != nil, let observedAt = input.observedAt else { return [] }
    let failed = input.readFailed || input.display.stale
    let allowed = phase.isActive ? CP_LOCK_ACTIVE_STALE_SECONDS : CP_LOCK_IDLE_STALE_SECONDS
    let start = failed ? observedAt : observedAt.addingTimeInterval(allowed)
    let ages = stride(from: 5 * 60.0, through: 60 * 60, by: 5 * 60).map { $0 } + stride(from: 2 * 3600.0, through: 12 * 3600, by: 3600).map { $0 }
    let marks = [start] + ages.map { observedAt.addingTimeInterval($0) }.filter { $0 > start }
    return marks.filter { $0 > now }.prefix(6).map { $0 }
}
