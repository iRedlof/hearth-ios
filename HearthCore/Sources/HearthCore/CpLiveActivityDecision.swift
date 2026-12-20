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

/// Start an activity: in a ChargePoint waitlist (waiting, an offer, a hold, snoozed), however
/// the person got there (Join, Join + Auto, Morning commute, or ChargePoint's own app), Auto on or
/// off. With Auto off the content says so (the Auto pill reads off) and an offer's keys are the
/// person's to tap.
public func cpLiveShouldStart(_ state: CpState) -> Bool {
    guard case .inLine = state.waitlist else { return false }
    // A lapsed sign-in keeps a showing activity (F-98a), but never starts one on old numbers.
    return cpLiveContent(state).map { $0.signInLapsed != true } ?? false
}

/// End the activity: left the line, charged and gone, or signed out (but a live session stays,
/// marked `signInLapsed`, F-98a).
public func cpLiveShouldEnd(_ state: CpState) -> Bool { cpLiveContent(state) == nil }

/// The activity's next step.
/// - `current`: the content of the activity that is showing now; nil when none is (never started,
///   ended, or ended by ActivityKit after 8 hours, so a refresh still in line starts a new one).
/// - `canStart`: this process may request one (the app, or a LiveActivityIntent run).
/// - `offerAlert`: the Auto run behind this refresh routed its offer alert to the activity
///   (`cpOfferAlertRoute`).
/// - `checkedAt`: when the state was read (the stored reading's time). A read older than the one
///   the activity shows changes nothing, so the app and the widget extension, which both update
///   it, never put an older state back over a newer one. A nil `checkedAt` (no reading), or an
///   activity showing content without one, is not older: the update proceeds.
/// - `updatedAt`: Hearth Brain's state time for `state` (brain mode). Older than the state the
///   activity shows (a push may have landed since this answer was read): nothing changes. The same
///   state again changes nothing either, whatever its `checkedAt`.
public func cpLiveDecide(_ state: CpState, origin: String, current: CpLiveContent?,
                         canStart: Bool, offerAlert: Bool, checkedAt: Date? = nil,
                         updatedAt: Date? = nil, offerExcluded: Bool = false,
                         portNote: CpPortNote? = nil, sessionKw: Double? = nil,
                         signInLapsed: Bool = false, autoSnoozeFailed: Bool = false,
                         now: Date? = nil) -> CpLiveAction {
    if cpLiveReadIsOlder(checkedAt, updatedAt: updatedAt, than: current) { return .none }
    guard let content = cpLiveContent(state, origin: origin, checkedAt: checkedAt, updatedAt: updatedAt,
                                      offerExcluded: offerExcluded, portNote: portNote, sessionKw: sessionKw,
                                      signInLapsed: signInLapsed, autoSnoozeFailed: autoSnoozeFailed, now: now) else {
        guard let current else { return .none }
        // Done and gone: the Complete card stays a while. Leaving or signing out removes it now.
        let keepsFinal = !state.signedOut && current.phase == .done
        return .end(final: keepsFinal ? current : nil)
    }
    guard let current else {
        return canStart && cpLiveShouldStart(state) ? .start(content) : .none
    }
    let alert = offerAlert && content.phase == .offer
    if content.showsSame(as: current) && !alert { return .none }
    return .update(content, alert: alert)
}

/// The widget extension's share of `cpLiveDecide`: it may only update the activity the app
/// started, and never alerts (an offer it finds is Hearth's notification). Starting and ending
/// stay with the app.
public func cpLiveUpdateOnly(_ action: CpLiveAction) -> CpLiveAction {
    guard case .update(let content, _) = action else { return .none }
    return .update(content, alert: false)
}

/// The app and the extension can both decide to update at once, and whichever `update` lands last
/// is what shows. So after writing `written`, the writer reads the store again: when that read is
/// newer than what it wrote, it sends one follow-up update from it (`cpLiveFollowUp`), at most once.
public func cpLiveNeedsFollowUp(written: CpLiveContent, freshCheckedAt: Date?, freshUpdatedAt: Date? = nil) -> Bool {
    if let freshUpdatedAt, let wrote = written.updatedAt { return freshUpdatedAt > wrote }
    guard let freshCheckedAt, let wrote = written.checkedAt else { return false }
    return freshCheckedAt > wrote
}

/// The one follow-up update after `written`, from the fresh read; `.none` when the fresh read is no
/// newer or changes nothing. Update only: never starts, ends or alerts.
public func cpLiveFollowUp(written: CpLiveContent, fresh state: CpState, origin: String,
                           freshCheckedAt: Date?, freshUpdatedAt: Date? = nil,
                           freshOfferExcluded: Bool = false, freshPortNote: CpPortNote? = nil,
                           freshSessionKw: Double? = nil, freshSignInLapsed: Bool = false,
                           freshAutoSnoozeFailed: Bool = false, now: Date? = nil) -> CpLiveAction {
    guard cpLiveNeedsFollowUp(written: written, freshCheckedAt: freshCheckedAt, freshUpdatedAt: freshUpdatedAt)
    else { return .none }
    return cpLiveUpdateOnly(cpLiveDecide(state, origin: origin, current: written, canStart: false,
                                         offerAlert: false, checkedAt: freshCheckedAt, updatedAt: freshUpdatedAt,
                                         offerExcluded: freshOfferExcluded, portNote: freshPortNote,
                                         sessionKw: freshSessionKw, signInLapsed: freshSignInLapsed,
                                         autoSnoozeFailed: freshAutoSnoozeFailed, now: now))
}

// MARK: - Asking iOS to run the app again

/// How soon a background refresh is asked for while an activity is showing: as soon as iOS allows.
public let CP_LIVE_BACKGROUND_REFRESH_SECONDS: TimeInterval = 60

/// Whether the app asks iOS for a background refresh at all: while Auto is armed, while an
/// activity shows, or while signed in with a saved site, so a join made in ChargePoint's own app
/// is found (and its activity started) without opening Hearth.
public func cpBackgroundRefreshWanted(armed: Bool, activityShowing: Bool, watchingWaitlist: Bool) -> Bool {
    armed || activityShowing || watchingWaitlist
}

public extension CpStoreSnapshot {
    /// Signed in with a saved site: a waitlist can appear at any refresh.
    var watchesWaitlist: Bool { session.isSignedIn && location != nil }
}

/// The earliest date for the next BGAppRefresh: auto-run's own time, or, while an activity is on
/// screen, no later than a minute from now, so the app runs and brings it up to date as soon as
/// iOS permits.
public func cpBackgroundRefreshEarliest(nextReload: Date, activityShowing: Bool, now: Date) -> Date {
    guard activityShowing else { return nextReload }
    return min(nextReload, now.addingTimeInterval(CP_LIVE_BACKGROUND_REFRESH_SECONDS))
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

// MARK: - What the widget extension did (Diagnostics)

/// The widget extension's last attempt to bring the activity in line with its read, kept for the
/// ChargePoint Diagnostics block so a real iPhone shows whether the extension can update it (the
/// Simulator's extension saw no activities). Secret-free: an outcome, a phase, a count, a time.
public struct CpLiveExtensionRecord: Codable, Sendable, Equatable {
    public enum Outcome: String, Codable, Sendable {
        /// It sent an update.
        case updated
        /// It saw the activity, and it already showed this read (or a newer one).
        case unchanged
        /// `Activity.activities` had no active Hearth activity.
        case noActivity
        /// The stored state could not be read, so nothing was compared.
        case noState
        /// Brain mode: the last answer had no view, was old or a read failed since; the activity
        /// showing was marked stale instead of updated.
        case markedStale
        /// Brain mode: as `markedStale`, but no activity was showing, so nothing was done.
        case staleSkipped
    }
    public let outcome: Outcome
    public let at: Date
    /// How many Hearth activities the extension could see (any state).
    public let activitiesSeen: Int
    /// The phase it sent, and the phase the activity reported straight after (`updated` only).
    public let sentPhase: CpLivePhase?
    public let shownPhase: CpLivePhase?

    public init(outcome: Outcome, at: Date, activitiesSeen: Int,
                sentPhase: CpLivePhase? = nil, shownPhase: CpLivePhase? = nil) {
        self.outcome = outcome; self.at = at; self.activitiesSeen = activitiesSeen
        self.sentPhase = sentPhase; self.shownPhase = shownPhase
    }

    /// One line for Diagnostics ("updated to held at 9:41 AM (sees 1)").
    public var text: String {
        let time = HearthTimeFormatter.shortTime(at)
        let seen = "sees \(activitiesSeen)"
        switch outcome {
        case .updated:
            let sent = sentPhase?.rawValue ?? "?"
            let shown = shownPhase.map { $0 == sentPhase ? "" : ", shows \($0.rawValue)" } ?? ""
            return "updated to \(sent) at \(time) (\(seen)\(shown))"
        case .unchanged: return "up to date at \(time) (\(seen))"
        case .noActivity: return "no activity at \(time) (\(seen))"
        case .noState: return "no ChargePoint state at \(time)"
        case .markedStale: return "marked stale at \(time), old Hearth Brain answer (\(seen))"
        case .staleSkipped: return "old Hearth Brain answer at \(time), nothing showing (\(seen))"
        }
    }
}

// MARK: - The app's start attempts (Diagnostics)

/// The app's last attempt to start the activity, kept for the ChargePoint Diagnostics block so a
/// device shows why none is on the Lock Screen. Secret-free: an outcome, a phase, a time, and
/// ActivityKit's error text (`cpLiveStartErrorText`), never a token, origin or account.
public struct CpLiveStartRecord: Codable, Sendable, Equatable {
    public enum Outcome: String, Codable, Sendable {
        /// ActivityKit accepted the request.
        case started
        /// In line, and an activity already shows: it is updated, not doubled.
        case alreadyShowing
        /// Live Activities are turned off for Hearth (`areActivitiesEnabled` is false).
        case activitiesOff
        /// ActivityKit refused the request (`error` says why).
        case failed
    }
    public let outcome: Outcome
    public let at: Date
    public let phase: CpLivePhase?
    public let autoOn: Bool?
    public let error: String?

    public init(outcome: Outcome, at: Date, phase: CpLivePhase? = nil, autoOn: Bool? = nil, error: String? = nil) {
        self.outcome = outcome; self.at = at; self.phase = phase; self.autoOn = autoOn
        self.error = error.map(cpLiveStartErrorText)
    }

    /// One line for Diagnostics ("started (in_line, Auto off) at 9:41 AM").
    public var text: String {
        let time = HearthTimeFormatter.shortTime(at)
        let what = phase.map { p in " (\(p.rawValue)\(autoOn.map { $0 ? ", Auto on" : ", Auto off" } ?? ""))" } ?? ""
        switch outcome {
        case .started: return "started\(what) at \(time)"
        case .alreadyShowing: return "already showing\(what) at \(time)"
        case .activitiesOff: return "Live Activities off for Hearth at \(time)"
        case .failed: return "failed\(what) at \(time): \(error ?? "unknown error")"
        }
    }
}

/// The longest error text Diagnostics keeps.
public let CP_LIVE_START_ERROR_MAX_CHARACTERS = 160

/// ActivityKit's error as one short line: whitespace folded, cut to
/// `CP_LIVE_START_ERROR_MAX_CHARACTERS`. ActivityKit's errors name a reason, never Hearth's data.
public func cpLiveStartErrorText(_ description: String) -> String {
    let line = description.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    guard line.count > CP_LIVE_START_ERROR_MAX_CHARACTERS else { return line.isEmpty ? "unknown error" : line }
    return String(line.prefix(CP_LIVE_START_ERROR_MAX_CHARACTERS - 1)) + "…"
}

/// The record for a sync that found the person in line with an activity already showing; nil when
/// the sync is not a start attempt (not in line, or a process that may not start one).
public func cpLiveAlreadyShowingRecord(_ state: CpState, current: CpLiveContent?, canStart: Bool,
                                       at: Date) -> CpLiveStartRecord? {
    guard canStart, let current, cpLiveShouldStart(state) else { return nil }
    return CpLiveStartRecord(outcome: .alreadyShowing, at: at, phase: current.phase, autoOn: state.autoOn)
}

// MARK: - Live Activities turned off (the ChargePoint page)

/// The ChargePoint page's note under Waitlist when Live Activities are off for Hearth.
public let cpLiveActivitiesOffNote = "Live Activities are off for Hearth · Settings → Hearth → Live Activities"
