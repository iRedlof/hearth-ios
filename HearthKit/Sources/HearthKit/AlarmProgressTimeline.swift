import Foundation

/// The Alarm card's timeline while one of its own steps runs or is held (progress transparency).
/// WidgetKit redraws nothing while an intent runs and budgets reloads, so the step's look changes
/// as entries of one timeline: the line at 3 s and every 10 s, no answer at the deadline (drawn even if
/// the extension's own wait was ended first), a duplicate tap's note going after 4 s, and a failed
/// Unlock's Try again giving way to the row's own key when its window closes. A key's ring
/// moves by itself between entries. The card is also drawn again shortly after a door's tap, after the front door's
/// end and after Check again on the garage, so it doesn't depend on the end of the key's action alone.
public struct AlarmProgressTimeline: Equatable, Sendable {
    /// When the card is drawn again, after `now`, in order.
    public let redraws: [Date]
    /// When the provider should read again; nil: the ordinary refresh. Just after a pending step's
    /// expected time (a phone may not keep the extension's own wait running after the intent
    /// returns, so this read is what closes the step there), then just after its deadline plus
    /// the store's grace, so a step nothing settled is ended once. At most two reads per step.
    public let reloadAt: Date?
}

/// When a pending step's provider read comes (`AlarmProgressTimeline.reloadAt`).
func widgetStepReloadAt(_ progress: WidgetProgress, now: Date) -> Date {
    let expected = progress.startedAt.addingTimeInterval(progress.action.timing.expected + 1)
    return now < expected ? expected : progress.deadline.addingTimeInterval(widgetStepExpiryGrace + 1)
}

/// A door's step: its card is drawn once more shortly after its start, and the front door's again after the step's end (`lockEndRedraws`).
/// They are entries of the timeline handed over anyway: no command, no reading and no reload of their own.
/// The first leaves iOS time to have the card itself: one already past would draw nothing.
let doorStepRunningRedraw: TimeInterval = 0.75
let doorStepRedraws: [TimeInterval] = [0.75, 1, 2, 4]

/// The times after the front door's end. None while a command runs, and none from an end more than a minute ahead (a clock set back).
private func doorStepEndRedraws(_ context: HaStoreSnapshot, now: Date) -> [Date] {
    guard context.alarmOperation?.pending != true, let ended = context.lockEndedAt,
          ended.timeIntervalSince(now) <= 60 else { return [] }
    return lockEndRedraws.map(ended.addingTimeInterval)
}

/// The same times after Check again on the garage: that step is over, so the answer's card would come only once. None while the
/// alarm's or the front door's command runs, and none from a tap more than a minute ahead (a clock set back).
private func garageCheckAgainRedraws(_ context: HaStoreSnapshot, now: Date) -> [Date] {
    guard context.alarmOperation?.pending != true, let asked = context.doorOperation?.recheckAt,
          asked.timeIntervalSince(now) <= 60 else { return [] }
    return doorStepRedraws.map(asked.addingTimeInterval)
}

public func alarmProgressTimeline(_ context: HaStoreSnapshot, now: Date) -> AlarmProgressTimeline {
    var dates: [Date] = []
    var reload: Date?
    if let door = context.doorOperation, let step = door.stepAction, door.pending {
        let progress = WidgetProgress(action: step, startedAt: door.startedAt, name: "")
        dates += progress.redrawDates(now: now)
        dates.append(door.startedAt.addingTimeInterval(doorStepRunningRedraw))
        if let sent = door.dispatchedAt { dates += garageWaitRedraws.map(sent.addingTimeInterval) }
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
            dates.append(lock.startedAt.addingTimeInterval(doorStepRunningRedraw))
            if let sent = lock.dispatchedAt { dates += lockWaitRedraws.map(sent.addingTimeInterval) }
            let lockReload = widgetStepReloadAt(progress, now: now)
            reload = min(reload ?? lockReload, lockReload)
        } else if lock.unlockRetryOpen(now: now), let ended = lock.endedAt {
            dates.append(ended.addingTimeInterval(unlockRetryWindow + 0.5))
        }
        // A Safety retry holds the card at most so long: redraw when it lets go (N1), never before.
        if alarmRetryActive(lock, now: now), let alive = lock.retryAliveAt { dates.append(LockRetryPicture.letsGo(alive)) }
    }
    // The front door's key comes back after a Disarm that ended a Safety retry, also if nothing else redraws the card.
    // With a reading: the retry's last Lock may have come through meanwhile. While the Disarm runs, its own end brings one.
    if let left = context.lockRetryLeft, left.holdsDoor(at: now) {
        dates.append(left.doorUntil)
        if context.alarmOperation?.pending != true { reload = min(reload ?? left.doorUntil, left.doorUntil) }
    }
    dates += doorStepEndRedraws(context, now: now)
    if let again = lockReadsAgainAt(context, now: now) { reload = min(reload ?? again, again) }
    dates += garageCheckAgainRedraws(context, now: now)
    if let stopped = context.goodnightStopped, stopped.isShown(at: now) { dates.append(stopped.at.addingTimeInterval(GoodnightStopMark.shownFor)) }
    if let read = armNoticeReadAt(context.armNotices, now: now) { reload = min(reload ?? read, read) }
    let redraws = Array(Set(dates.filter { $0 > now })).sorted()
    return AlarmProgressTimeline(redraws: redraws, reloadAt: reload.map { max($0, now.addingTimeInterval(1)) })
        .addingAlarmStep(context, now: now)
}
