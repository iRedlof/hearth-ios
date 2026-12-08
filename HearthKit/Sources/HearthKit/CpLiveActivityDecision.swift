import Foundation

// MARK: - ChargePoint Live Activity: when it starts, updates, ends and alerts
//
// Pure decisions; `CpLiveActivityController` (Shared) carries them out with ActivityKit after
// every ChargePoint refresh the app or the widget already runs.

/// What to do with the activity after a refresh.
public enum CpLiveAction: Equatable, Sendable {
    case none
    case start(CpLiveContent)
    /// `alert`: light the screen and sound (an offer that just arrived).
    case update(CpLiveContent, alert: Bool)
    /// `final`: the content left on the Lock Screen for a while; nil removes it at once.
    case end(final: CpLiveContent?)
}

/// Start an activity: in the waitlist with Auto on.
public func cpLiveShouldStart(_ state: CpState) -> Bool {
    guard state.autoOn, case .inLine = state.waitlist else { return false }
    return cpLiveContent(state) != nil
}

/// End the activity: left the line, charged and gone, or signed out.
public func cpLiveShouldEnd(_ state: CpState) -> Bool { cpLiveContent(state) == nil }

/// The activity's next step.
/// - `current`: the content of the activity that is showing now; nil when none is (never started,
///   ended, or ended by ActivityKit after 8 hours, so a refresh still in line starts a new one).
/// - `canStart`: this process may request one (the app, or a LiveActivityIntent run).
/// - `offerAlert`: the Auto run behind this refresh routed its offer alert to the activity
///   (`cpOfferAlertRoute`).
public func cpLiveDecide(_ state: CpState, origin: String, current: CpLiveContent?,
                         canStart: Bool, offerAlert: Bool) -> CpLiveAction {
    guard let content = cpLiveContent(state, origin: origin) else {
        guard let current else { return .none }
        // Done and gone: the Complete card stays a while. Leaving or signing out removes it now.
        let keepsFinal = !state.signedOut && current.phase == .done
        return .end(final: keepsFinal ? current : nil)
    }
    guard let current else {
        return canStart && cpLiveShouldStart(state) ? .start(content) : .none
    }
    let alert = offerAlert && content.phase == .offer
    if content == current && !alert { return .none }
    return .update(content, alert: alert)
}

// MARK: - One alert for an offer

/// Where an alert from the Auto run goes. An offer is announced once: by the Live Activity when
/// one is showing and this process can update it, else by Hearth's own notification.
public enum CpAlertRoute: Equatable, Sendable { case none, notification, activity }

public func cpOfferAlertRoute(_ alert: CpAlert, allowed: Bool, activityCanAlert: Bool) -> CpAlertRoute {
    guard allowed else { return .none }
    switch alert {
    case .offer, .secondOffer: return activityCanAlert ? .activity : .notification
    default: return .notification
    }
}

/// An offer routed to the activity whose update could not carry it (the activity had ended, or
/// nothing changed on it) falls back to the notification, so it is never lost.
public func cpOfferAlertFallsBack(_ action: CpLiveAction) -> Bool {
    if case .update(_, alert: true) = action { return false }
    return true
}
