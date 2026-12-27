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
    /// The state shown is drawn as old while a read runs (`alarmAwaitingRead`).
    public private(set) var awaiting = false

    public init() {}

    /// After a return or Goodnight, no answer begun before this read counts any more.
    public mutating func begin(_ reason: Reason, now: Date) -> Int {
        begun += 1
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
    public mutating func takes(_ read: Int, checkedAt: Date?) -> Bool {
        guard read >= oldest else { return false }
        oldest = read + 1
        self.checkedAt = checkedAt
        awaiting = false
        return true
    }

    /// A time in the future (a clock set back) counts as old.
    private func isOld(now: Date) -> Bool {
        guard let checkedAt else { return true }
        return !(0...Self.staysCurrent).contains(now.timeIntervalSince(checkedAt))
    }
}

/// The last known alarm in the card's old-reading look, for while a new read runs: greyed, with
/// when it was last checked and nothing to arm.
public func alarmAwaitingRead(_ context: HaStoreSnapshot, now: Date = .now, zone: TimeZone = .current,
                              locale: Locale = .current) -> AlarmSnapshot {
    alarmStoredSnapshot(context, now: now, transientError: alarmOldDataError, zone: zone, locale: locale)
}
