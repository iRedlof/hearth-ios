import Foundation
import HearthCore

/// Hearth Brain's time for the state the Live Activity shows (`CpLiveContent.updatedAt`), one per
/// account: the brain is the one source of truth, so every update of the activity, pushed by the
/// brain or made by the phone from a snapshot answer, carries the time the brain gave that state,
/// and ActivityKit's `timestamp` rule (an update older than the last is ignored) keeps the newest.
///
/// - It moves only when what the activity draws changes (`key`), so a push and a snapshot answer of
///   one state carry the same time, and a phone that synced from the answer never out-dates the push.
/// - Whole seconds (APNs' `timestamp` is whole seconds), and strictly later than the last time: two
///   states within one second are still ordered.
/// - Not kept across a restart: the first time after one is the clock's, later than any before.
struct LiveRevision: Sendable, Equatable {
    private(set) var key: CpLiveContent?
    private(set) var at: Date?

    /// The time of `content` (nil: nothing to show, an ended run) as read at `now`.
    mutating func stamp(_ content: CpLiveContent?, at now: Date) -> Date {
        let key = content.map(Self.key)
        if let at, key == self.key { return at }
        let whole = Date(timeIntervalSince1970: (now.timeIntervalSince1970).rounded(.down))
        let next = at.map { max(whole, $0.addingTimeInterval(1)) } ?? whole
        self.key = key
        self.at = next
        return next
    }

    /// How far ahead of the brain's clock a bump stamps: a phone's start in the same second, or a
    /// Home Assistant clock up to a second or so behind the phone's, is still earlier.
    static let bumpLead: TimeInterval = 2

    /// How far after the phone's start (`ceil`) the first push to an activity the phone started is
    /// stamped: two seconds, so it is strictly later than every confirm step the phone stamped on that
    /// activity (`cpLiveLocalWrite`: a band from `start + 1` to `start + 1.49`).
    static let startLead: TimeInterval = 2

    /// A new time for the state shown now, as if it had changed: a new activity (its token just
    /// arrived) was stamped by ActivityKit with the phone's clock when it started, and a push with an
    /// alert must never be equal to the phone's update of the same state, so the state is sent with
    /// a time no earlier than `ceil(now) + bumpLead` and `ceil(startedAt) + startLead` (the phone's
    /// start, by its clock, `PushDevice.activityStartedAt`), and later than the last time.
    @discardableResult
    mutating func bump(at now: Date, after startedAt: Date? = nil) -> Date {
        var next = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.up) + Self.bumpLead)
        if let at { next = max(next, at.addingTimeInterval(1)) }
        if let startedAt {
            next = max(next, Date(timeIntervalSince1970: startedAt.timeIntervalSince1970.rounded(.up) + Self.startLead))
        }
        at = next
        return next
    }

    /// After a restart: the last time kept in run.json (`RunRecord.liveStampedAt`), so the next
    /// time is later than every one the phone may have, even one stamped ahead of the clock.
    mutating func restore(_ saved: Date?) {
        guard let saved, at.map({ saved > $0 }) ?? true else { return }
        at = saved
        key = nil
    }

    /// What the activity draws, without the per-phone keys' origin and the time itself.
    private static func key(_ content: CpLiveContent) -> CpLiveContent {
        var key = content
        key.origin = ""
        key.updatedAt = nil
        return key
    }
}
