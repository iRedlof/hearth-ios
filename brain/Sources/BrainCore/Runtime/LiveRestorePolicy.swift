import Foundation

/// The phone's activity tokens gone (QA-08): an app update ends the app's Live Activities, and the
/// relaunched app registers without them. Kept by `PushCenter` per phone, in memory only (after a
/// restart the phone must register the loss again). Any registration naming an activity ends it.
struct ActivityLoss: Sendable, Equatable {
    /// The first registration with no activity token since the last that named one.
    let since: Date

    /// The loss after `device` registered at `now`: nil when it named an activity; else the one
    /// already running (another empty registration keeps its start), or a new one from `now`.
    static func after(_ loss: ActivityLoss?, registering device: PushDevice, at now: Date) -> ActivityLoss? {
        guard device.activityTokens.isEmpty else { return nil }
        return loss ?? ActivityLoss(since: now)
    }
}

/// When the run's lost Live Activity is started again by push (QA-08; review rulings on PR #203,
/// F-57):
/// - after a registration with no activity token that stands `grace` or more with no newer one
///   naming an activity. The app sends the same body again only on a change or once a day, so one
///   empty registration is all a real loss shows. #204's replace (the app ends the brain's activity,
///   registers with none, then the new activity's token moments later) ends the loss within the
///   grace, so it never starts a duplicate;
/// - once a run (`RunRecord.liveRestored`, kept across a restart), so an activity the owner swipes
///   away is not brought back.
enum LiveRestorePolicy {
    /// How long the loss must stand: as long as a phone run waits for its own token.
    static let grace: TimeInterval = LivePushStartPolicy.tokenGrace

    static func restores(_ loss: ActivityLoss?, now: Date) -> Bool {
        guard let loss else { return false }
        return now.timeIntervalSince(loss.since) >= grace
    }
}
