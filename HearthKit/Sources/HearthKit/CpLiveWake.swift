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

/// `lastReadAge`: seconds since this process last finished a brain read (nil: none).
/// Only the app's process, only in brain mode (the phone's own ChargePoint syncs on its own
/// refreshes) and only while an activity shows (no read otherwise).
public func cpLiveWakeStep(inApp: Bool, brainMode: Bool, activitiesShowing: Int,
                           lastReadAge: TimeInterval?) -> CpLiveWakeStep {
    guard inApp, brainMode, activitiesShowing > 0 else { return .nothing }
    if let age = lastReadAge, age >= 0, age < CP_LIVE_WAKE_FRESH_SECONDS { return .syncCached }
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

// MARK: - Owed end (F-69)

/// Whether a state has a live run: in line (an offer, a hold and a snooze too) or charging. Done
/// ("PENDING_PLUG_OUT", "OVER_STAYED"), not queued or signed out is not.
public func cpLiveStateIsLive(_ state: CpState) -> Bool {
    guard let content = cpLiveContent(state) else { return false }
    return content.phase != .done
}

/// F-69 ("Owed Live Activity end"): a late end must never kill a new, wanted activity. An end is
/// owed only when the state read has nothing live and the activity shown is from before that
/// state: its content's state time, Hearth Brain's on both sides when both have one, else the
/// readings' (the phone's own ChargePoint), is no later than the state's; and this phone did not
/// start it after that state (`startedHereAt`). Brain content whose time can't be compared is kept.
public func cpLiveEndIsOwed(stateLive: Bool, stateUpdatedAt: Date?, stateCheckedAt: Date?,
                            shown: CpLiveContent, startedHereAt: Date?) -> Bool {
    guard !stateLive else { return false }
    let stateAt: Date?
    if let state = stateUpdatedAt, let seen = shown.updatedAt {
        guard seen <= state else { return false }
        stateAt = state
    } else if let state = stateCheckedAt, let seen = shown.checkedAt {
        guard seen <= state else { return false }
        stateAt = state
    } else {
        // Nothing to compare: the phone's own content keeps today's end; the brain's is kept.
        guard shown.updatedAt == nil else { return false }
        stateAt = stateUpdatedAt ?? stateCheckedAt
    }
    if let stateAt, let startedHereAt, startedHereAt > stateAt { return false }
    return true
}

/// `action` with F-69 applied: an end that isn't owed (`cpLiveEndIsOwed`) is nothing.
public func cpLiveOwedEnd(_ action: CpLiveAction, state: CpState, stateUpdatedAt: Date?, stateCheckedAt: Date?,
                          shown: CpLiveContent?, startedHereAt: Date?) -> CpLiveAction {
    guard case .end = action, let shown else { return action }
    return cpLiveEndIsOwed(stateLive: cpLiveStateIsLive(state), stateUpdatedAt: stateUpdatedAt,
                           stateCheckedAt: stateCheckedAt, shown: shown, startedHereAt: startedHereAt)
        ? action : .none
}
