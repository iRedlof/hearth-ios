import Foundation

// QA-49: a Live Activity Hearth Brain push-started can outlive its run when its update token never
// reached the brain: the brain cannot end it without one. ActivityKit lets only the app's process
// end it (the widget extension cannot even see it), so every wake of that process reads the brain
// and ends an activity whose run is over, at once (F-68). The foreground already does
// (`CpBrainPlugRefresh.foreground`, #204); these are the other wakes.

/// A wake of the app's process that runs no foreground UI.
public enum CpLiveWakePath: String, CaseIterable, Sendable {
    /// iOS's BGAppRefresh, asked for in brain mode while an activity shows.
    case backgroundRefresh
    /// A `LiveActivityIntent` (a widget or Live Activity key, Shortcuts), run in the app's process.
    case intent
    /// One of the three confirm-step intents (a Live Activity key's step, its Cancel, a choice).
    case confirmIntent
    /// iOS handed the app an activity's update token (it does in the background).
    case activityToken
    /// iOS handed the app a new push-to-start token.
    case pushToStartToken
}

public enum CpLiveWakeStep: Equatable, Sendable {
    case nothing
    /// The brain answer this process read a moment ago drives the sync.
    case syncCached
    case readThenSync
}

/// A brain answer read this long ago or less is used as it is: a command's own follow-up read has
/// just synced from it, so a second read would only repeat it.
public let CP_LIVE_WAKE_FRESH_SECONDS: TimeInterval = 5

/// `lastReadAge`: seconds since this process last had a good brain answer (nil: none).
/// `cacheDrives`: whether the shared cached answer may drive the Live Activity now
/// (`CpBrainViewRecord.drivesLiveActivity`); the widget extension may have written a failed read
/// over this process's good one, so a fresh read here alone is not enough (review item 2).
/// `confirmStepOpen`: a confirm step is open; a confirm intent's wake then waits, so it never takes
/// the sync gate ahead of the step's next draw (review item 4).
/// Only the app's process, only in brain mode (the phone's own ChargePoint syncs on its own
/// refreshes) and only while an activity shows (no read otherwise).
public func cpLiveWakeStep(_ path: CpLiveWakePath, inApp: Bool, brainMode: Bool, activitiesShowing: Int,
                           lastReadAge: TimeInterval?, cacheDrives: Bool, confirmStepOpen: Bool = false) -> CpLiveWakeStep {
    guard inApp, brainMode, activitiesShowing > 0 else { return .nothing }
    if path == .confirmIntent, confirmStepOpen { return .nothing }
    if cacheDrives, let age = lastReadAge, age >= 0, age < CP_LIVE_WAKE_FRESH_SECONDS { return .syncCached }
    return .readThenSync
}

public enum CpLiveWakeOutcome: String, Equatable, Sendable { case skipped, synced, readFailed }

/// Carries out `step`. `read` returns whether the brain answered; a failed read changes nothing,
/// so a wake never marks a live card stale over a lost connection (the foreground still does).
public func cpLiveWakeRun(_ step: CpLiveWakeStep, read: () async -> Bool,
                          sync: () async -> Void) async -> CpLiveWakeOutcome {
    switch step {
    case .nothing:
        return .skipped
    case .syncCached:
        await sync()
        return .synced
    case .readThenSync:
        guard await read() else { return .readFailed }
        await sync()
        return .synced
    }
}

/// Whether the app asks iOS for a background refresh. In brain mode only while an activity shows:
/// the brain runs Auto and watches the waitlist, and a wake can end an activity the brain cannot
/// (QA-49). Otherwise `cpBackgroundRefreshWanted(armed:activityShowing:watchingWaitlist:)`.
public func cpBackgroundRefreshWanted(brainMode: Bool, armed: Bool, activityShowing: Bool,
                                      watchingWaitlist: Bool) -> Bool {
    brainMode ? activityShowing
        : cpBackgroundRefreshWanted(armed: armed, activityShowing: activityShowing, watchingWaitlist: watchingWaitlist)
}

