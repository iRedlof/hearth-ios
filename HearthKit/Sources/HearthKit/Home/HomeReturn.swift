import Foundation

/// Coming back to Hearth: the Alarm tile's reading is from before, so the alarm is read again,
/// once for each return (QA-674).
public struct HomeReturn: Sendable {
    private var left = false

    public init() {}

    /// True on a return. A launch whose first read is still under way is none. `hasReading`: the
    /// tile shows a reading, so an older one (Home may have read while launched in the background).
    public mutating func phaseChanged(active: Bool, hasReading: Bool) -> Bool {
        guard active else { left = true; return false }
        defer { left = false }
        return left || hasReading
    }
}

/// Which alarm answer Home's tile takes. Not "the newest read's only": a newer read may be cancelled
/// and never answer, and the tile must not wait for it.
public struct HomeAlarmReads: Sendable {
    public enum Reason: Sendable { case refresh, comingBack, goodnightEnded }

    /// On a return, a state checked longer ago than this is shown as old until the new read answers;
    /// a newer one stays as it is, so Control Center and quick app switches don't flash.
    public static let staysCurrent: TimeInterval = 60

    private var begun = 0
    /// The oldest read whose answer is still taken.
    private var oldest = 1
    /// When the state shown was checked.
    private var checkedAt: Date?
    /// When each read still under way began: only a state checked since then is its answer.
    private var starts: [Int: Date] = [:]
    /// The state shown is drawn as old while a read runs (`alarmAwaitingRead`). Still so after an
    /// answer was taken: a card's running step held the read back, and the alarm is read once more
    /// when that step is over (QA-679).
    public private(set) var awaiting = false
    /// The card's commands as they were at the last read that followed a step.
    private var followed: String?

    public init() {}

    /// After a return or Goodnight, no answer begun before this read counts any more.
    public mutating func begin(_ reason: Reason, now: Date) -> Int {
        begun += 1
        starts[begun] = now
        switch reason {
        case .refresh: break
        case .comingBack:
            oldest = begun
            // Never ends Goodnight's own wait.
            awaiting = awaiting || isOld(now: now)
        case .goodnightEnded:
            oldest = begun
            awaiting = true
        }
        return begun
    }

    /// True when the tile takes this read's answer; none from an older read is taken after it.
    /// `checkedAt`: when the state it shows was checked (an earlier time after a failed read).
    /// `failed`: it says itself that it failed (`alarmAnswerFailed`). Any other state from before the read
    /// began was not asked for by it, so it is shown as old, on a launch or a pull too.
    public mutating func takes(_ read: Int, checkedAt: Date?, failed: Bool) -> Bool {
        guard read >= oldest, let start = starts[read] else { return false }
        oldest = read + 1
        starts = starts.filter { $0.key > read }
        self.checkedAt = checkedAt
        let asked = checkedAt.map { $0 >= start } ?? false
        awaiting = !asked && !failed
        return true
    }

    /// Asked when no step runs any more: true for one read of a state still shown as old. Another one
    /// only after a newer command, so it is never a loop; without it the state stays shown as old.
    public mutating func readsAgain(after context: HaStoreSnapshot?) -> Bool {
        let commands = context.map { "\($0.alarmRevision) \($0.doorActionRevision)" } ?? "unreadable"
        guard awaiting, commands != followed else { return false }
        followed = commands
        return true
    }

    /// A step still running at the wait's limit is followed by no read: the state stays shown as old.
    public mutating func readsAgain(after look: AlarmStepLook) -> Bool {
        switch look {
        case .running: false
        case .unreadable: readsAgain(after: HaStoreSnapshot?.none)
        case .ended(let context): readsAgain(after: context)
        }
    }

    /// A time in the future (a clock set back) counts as old.
    private func isOld(now: Date) -> Bool {
        guard let checkedAt else { return true }
        return !(0...Self.staysCurrent).contains(now.timeIntervalSince(checkedAt))
    }
}

/// One look at the shared store for a card's running step.
public enum AlarmStepLook: Sendable { case running, unreadable, ended(HaStoreSnapshot) }

/// How many looks, one a second, wait for a card's step: two minutes, longer than any step's own
/// limit. Counted, not timed: with the clock set back, the store's limit can be hours away (QA-685).
public let alarmStepLooks = 120

/// Looks until no step runs any more. `.running`: one still does after the last look, or the wait
/// was cancelled.
public func alarmStepsEnded(look: () -> AlarmStepLook, sleep: () async throws -> Void) async -> AlarmStepLook {
    for _ in 0..<alarmStepLooks {
        do { try await sleep() } catch { return .running } // Cancelled.
        let seen = look()
        guard case .running = seen else { return seen }
    }
    return .running
}

/// Whether the alarm's answer says itself that it failed: none, no setup, or an error. A state that
/// is only old by its age has not failed: a card's running step held its read back, and it is read
/// once more when that step is over (QA-684).
public func alarmAnswerFailed(_ snapshot: AlarmSnapshot?) -> Bool {
    guard let snapshot, !snapshot.setup else { return true }
    guard let error = snapshot.error else { return snapshot.stale }
    return error != alarmOldDataError
}

/// The last known alarm in the card's old-reading look, for while a new read runs: greyed, with
/// when it was last checked and nothing to arm.
public func alarmAwaitingRead(_ context: HaStoreSnapshot, now: Date = .now, zone: TimeZone = .current,
                              locale: Locale = .current) -> AlarmSnapshot {
    alarmStoredSnapshot(context, now: now, transientError: alarmOldDataError, zone: zone, locale: locale)
}
