import Foundation

/// The Alarm card's timeline while one of its own steps runs or is held (progress transparency).
/// WidgetKit redraws nothing while an intent runs and budgets reloads, so the step's look changes
/// as entries of one timeline: the line at 3 s, no answer at the deadline (drawn even if
/// the extension's own wait was ended first), a duplicate tap's note going after 4 s, and a failed
/// Unlock's Try again giving way to the row's own key when its window closes. Stop's ring
/// moves by itself between entries.
public struct AlarmProgressTimeline: Equatable, Sendable {
    /// When the card is drawn again, after `now`, in order.
    public let redraws: [Date]
    /// When the provider should read again; nil: the ordinary refresh. Just after a pending step's
    /// expected time (a phone may not keep the extension's own wait running after the intent
    /// returns, so this read is what closes the step there), then just after its deadline plus
    /// the store's grace, so a step nothing settled is ended once. At most two reads per step.
    /// An Arm or Disarm that still runs: one read 96 s after its tap (QA-258). An Arm that was sent: one more at 6 s and one 20 s
    /// after the send (QA-462).
    public let reloadAt: Date?
}

/// When a pending step's provider read comes (`AlarmProgressTimeline.reloadAt`).
func widgetStepReloadAt(_ progress: WidgetProgress, now: Date) -> Date {
    let expected = progress.startedAt.addingTimeInterval(progress.action.timing.expected + 1)
    return now < expected ? expected : progress.deadline.addingTimeInterval(widgetStepExpiryGrace + 1)
}

/// An Arm or Disarm has no step. If iOS ends the process that runs it, this read, after the store's 90 s limit, ends
/// the command and reads every door again (QA-258). It never sends anything. 96: a Disarm's "still on" counts from
/// 95 s (QA-224), so one read does for both.
private let alarmBackupReadAfter: TimeInterval = 96
/// The Arm key's action ends before the alarm has answered (`ArmHandoff`), so iOS may stop Hearth's own looks. This
/// read ends the Arm if the panel is armed or arming (`settleArm`), so Disarm doesn't wait for the one at 96 s.
private let armEarlyReadAfter: TimeInterval = 6
/// After the send: this one ends it on any state with a Disarm, such as a siren. iOS may do both later than asked.
private let armLateReadAfter: TimeInterval = 20

public func alarmProgressTimeline(_ context: HaStoreSnapshot, now: Date) -> AlarmProgressTimeline {
    var dates: [Date] = []
    var reload: Date?
    if let door = context.doorOperation, let step = door.stepAction, door.pending {
        let progress = WidgetProgress(action: step, startedAt: door.startedAt, name: "")
        dates += progress.redrawDates(now: now)
        if let tap = door.duplicateTapAt { dates.append(tap.addingTimeInterval(garageDuplicateTapShownFor)) }
        reload = widgetStepReloadAt(progress, now: now)
    }
    // A Close's deferred safety follow-up: one read at its bound, so the owner hears either way.
    if let door = context.doorOperation, !door.pending, door.followUpDone != true, let until = door.followUpUntil, until > now {
        let bound = until.addingTimeInterval(1)
        reload = min(reload ?? bound, bound)
    }
    if let lock = context.alarmOperation, let step = lock.stepAction {
        if lock.pending {
            let progress = WidgetProgress(action: step, startedAt: lock.startedAt, name: "")
            dates += progress.redrawDates(now: now)
            let lockReload = widgetStepReloadAt(progress, now: now)
            reload = min(reload ?? lockReload, lockReload)
        } else if lock.unlockRetryOpen(now: now), let ended = lock.endedAt {
            dates.append(ended.addingTimeInterval(unlockRetryWindow + 0.5))
        }
        // A Safety retry holds the card at most so long: redraw when it lets go (N1).
        if alarmRetryActive(lock, now: now), let alive = lock.retryAliveAt {
            dates.append(alive.addingTimeInterval(widgetSafetyRetryStaleAfter))
        }
    }
    // A failed Arm that still arms: one read once its exit delay must be over says how it ended.
    if let arm = context.alarmOperation, let until = armArmingUntil(arm, reading: context.readings[arm.entityID]), until > now {
        reload = min(reload ?? until, until)
    }
    if let alarm = context.alarmOperation, alarm.pending, alarm.stepAction == nil {
        let backup = alarm.startedAt.addingTimeInterval(alarmBackupReadAfter)
        if backup > now { reload = min(reload ?? backup, backup) }
        if AlarmAction(rawValue: alarm.action)?.isArm == true, let sent = alarm.dispatchedAt {
            for at in [alarm.startedAt.addingTimeInterval(armEarlyReadAfter), sent.addingTimeInterval(armLateReadAfter)] where at > now {
                reload = min(reload ?? at, at)
            }
        }
    }
    // An Arm's or a Lock's owed alert: one read shortly before it is due may settle it first.
    for at in [context.armCheck?.readAt, context.lockCheck?.readAt].compactMap({ $0 }) where at > now { reload = min(reload ?? at, at) }
    let redraws = Array(Set(dates.filter { $0 > now })).sorted()
    return AlarmProgressTimeline(redraws: redraws, reloadAt: reload.map { max($0, now.addingTimeInterval(1)) })
}
