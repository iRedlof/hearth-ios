import Foundation

/// When the brain starts a run's Live Activity by push (push-to-start) rather than waiting for the
/// phone's own (2026-12-11, final live test of 0.3.2: a Join from the in-widget step, the app in the
/// background, started none; ActivityKit lets the app start one only in the foreground):
/// - a run the phone did not start (the dashboard, Auto), or one given to another phone (retied);
/// - a Join from a widget or a Live Activity key: the app is not in the foreground;
/// - any other phone run whose activity token has not arrived `tokenGrace` after it started.
/// Only while the phone has no activity token, and once per run (`PushTrack.startSent`). Should
/// the phone's own start land too, the app keeps one of the two (`CpLiveAdoption.duplicates`).
enum LivePushStartPolicy {
    /// How long a phone run waits for the phone's own activity token.
    static let tokenGrace: TimeInterval = 10

    /// Where on the phone a Join can come from with the app in the background.
    static let backgroundOrigins: Set<BrainCommandVia> = [.widget, .liveActivity]

    static func startsByPush(source: String, retied: Bool, via: BrainCommandVia?, startedAt: Date, now: Date) -> Bool {
        if source != BrainRequestSource.iphone.rawValue || retied { return true }
        if let via, backgroundOrigins.contains(via) { return true }
        return now.timeIntervalSince(startedAt) >= tokenGrace
    }
}
