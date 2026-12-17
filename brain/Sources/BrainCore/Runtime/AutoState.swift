import Foundation
import HearthCore

/// Fixed values of the brain's run (spec §5.3).
enum RunPolicy {
    /// A run with no waitlist this long ends.
    static let idleLimit: TimeInterval = 12 * 3600
    /// Auto steps for one offer that ended with nothing sent before Auto stops trying it.
    static let unsentLimit = 3
    /// How long the owner's answer with no run is kept when the offer named no deadline.
    static let ownerAnswerWithoutDeadline: TimeInterval = 2 * 3600
}

/// Full speed only's time box (rulings F-41, F-42), counted in real ChargePoint requests. The
/// whole snooze episode must end by `deadline − acceptWorst`, so the accept always fits after it,
/// even when every request runs to its time-out.
enum FullSpeedPolicy {
    /// Ruling F-44: "Full speed only" ships disabled in 0.3.9 (it returns with one design shared
    /// with Android). While false the snapshot has no `settings.fullSpeedOnly`, a settings change
    /// naming it is a 400 `unsupported-setting`, and Auto never takes the Full-speed path. Tests
    /// turn it on per runtime (`AccountRuntime.setFullSpeedEnabled`).
    static let fullSpeedEnabled = false

    /// A snooze attempt: its preflight `user_status`, the notification detail re-read, the snooze.
    static let snoozeRequests = 3
    /// An accept: its preflight `user_status` and the accept.
    static let acceptRequests = 2
    /// The longest one request may take: the brain's transport (AsyncHTTPClient) bounds the WHOLE
    /// call, connect, TLS, send, wait and read, by this one deadline (`CpNoRedirect`).
    static let requestTimeout = CpNoRedirect.resourceTimeout
    /// The slowest gate pace before a request (the sandbox's: one call per 3 s).
    static let slowestPace: TimeInterval = 3
    static let margin: TimeInterval = 15
    /// 2 × (30 + 3) + 15 = 81 s: the most an accept can take.
    static let acceptWorst = Double(acceptRequests) * (requestTimeout + slowestPace) + margin
    /// 3 × (30 + 3) = 99 s: the most one snooze attempt can take.
    static let snoozeAttemptWorst = Double(snoozeRequests) * (requestTimeout + slowestPace)

    /// Whether another snooze attempt still fits in the box at `now` (a known deadline only).
    static func attemptFits(deadline: Date, now: Date) -> Bool {
        deadline.timeIntervalSince(now) - acceptWorst >= snoozeAttemptWorst
    }
}

/// The words of Auto's commands and of its own requests (dashboard copy).
enum AutoNotes {
    static let on = "Auto is on"
    static let onWatchOnly = "Auto is on; watch-only is on, so Auto won't act until it's off"
    static let off = "Auto is off"
    static let alreadyOff = "Auto is already off"
    static let offEnded = "Auto is off; the run ended"
    static let offNotSaved = "Auto is off now, but a restart may turn it back on; check the add-on log"
    static let notSaved = "Auto couldn't be saved; nothing changed"
    static let notRead = "The brain hasn't read ChargePoint yet; try again shortly"
    static let notInLine = "Not in line at the saved location: join first"
    static let staleReading = "The last reading is too old; try again shortly"
    /// An offer Auto may not answer again: the owner's turn.
    static let ownersTurn = "Your turn — accept in the app"
    /// The park reasons (`cpRecordAutoFailure`) Auto leaves on the run for one offer.
    static let inFlight = "Auto step in flight · the next reading decides"
    static let acted = "Auto acted on this offer"
    /// Sent, but ChargePoint did not confirm: kept across Auto on, like `acted`.
    static let uncertain = "Not confirmed · No automatic retry"
    /// The iPhone's (`CpStateStore.parkAutomaticFailure`): Auto on clears it.
    static let noRetry = "No automatic retry · Use a current manual action"
    /// The parks Auto on keeps: the offer was, or may have been, answered.
    static let keptByResume: Set<String> = [inFlight, acted, uncertain]
}

/// `joinAuto`'s notes (0.3.11): both halves done, or the join done and Auto not.
enum JoinAutoNotes {
    static let joinedAutoOn = "Joined; Auto is on"
    static let autoNotStartedPrefix = CP_JOIN_AUTO_NOT_STARTED
    static func autoNotStarted(_ why: String) -> String { "\(autoNotStartedPrefix): \(why)" }
}

/// What Auto and the run keep in memory between readings. A restart loses it on purpose: what
/// must survive is in run.json (the engine's `CpRun`), and a restored run is checked against its
/// first reading (`verifiedRun`).
struct AutoState: Sendable {
    /// One offer (its `sameTargetKey`) and a count or value kept for it.
    struct ForTarget<Value: Sendable & Equatable>: Sendable, Equatable {
        let target: CpObservedIdentity
        var value: Value
    }

    /// The newest map reading Auto has not seen yet.
    var pending: CpObservation?
    /// The identity in the last map reading (the cadence, autoOn and autoOff use it), and when.
    var lastIdentity: CpObservedIdentity?
    var lastIdentityAt: Date?
    /// When the place in line was last read during a run.
    var placeInLineReadAt: Date?
    /// The run (by its start) that a reading in this process showed is still ChargePoint's.
    var verifiedRun: Date?
    /// Since when the run has had no waitlist.
    var idleSince: Date?
    /// Whether the run was seen charging (it ends when charging has finished).
    var sawCharging = false
    /// The offer the run is parked on (the iPhone's `autoFailureTarget`), when known.
    var parkedTarget: CpObservedIdentity?
    /// Auto steps for one offer that ended with nothing sent.
    var unsent: ForTarget<Int>?
    /// The snoozes left for one held offer, read once per offer (nil: the read failed; it is not
    /// repeated for that offer).
    var snoozes: ForTarget<Int?>?
    /// The offer's notification detail beyond its count (0.3.9: the other port, the site's limit).
    var offerDetail: ForTarget<OfferDetail>?
    /// The offer whose Full-speed snooze did not land (0.3.9): it is accepted, never snoozed again.
    var fullSpeedGaveUp: CpObservedIdentity?
    /// The owner's answer with no run, as last kept (owner-answer.json): this process's newest,
    /// used before the file. And whether its last write failed.
    var ownerAnswer: OwnerAnswer?
    var ownerAnswerWriteFailed = false
    /// Owner commands received and not yet run: Auto takes no step while any waits.
    var ownerPending: Set<UUID> = []
    /// Why Auto last took no step (logged when it changes, not at every reading).
    var lastSkip: String?
    /// The hold the readings show, watched until it ends (`HoldWatch`).
    var watchedHold: WatchedHold?
    /// The excluded offer the owner was last told about (`ExcludedOfferKey`: the offer and its
    /// charger, never its deadline), so once per offer.
    var excludedTold: ExcludedOfferKey?
    /// The excluded offer Auto is letting lapse, until the next offer: its lapse into a pass is
    /// not also "Offer missed" (0.3.7, `trackLine`).
    var excludedLapsing: ExcludedOfferKey?
    /// The hold (its deadline) whose Drive now went with Auto's accept (QA-20): the engine's own
    /// Drive now for that hold is kept in the run but not told again.
    var driveToldFor: Int64?

    /// The account changed (new credentials applied, or Forget): nothing read for the old one is
    /// kept, so Auto, autoOn and the cadence wait for the new account's first reading.
    mutating func forgetAccount() {
        pending = nil
        lastIdentity = nil
        lastIdentityAt = nil
        placeInLineReadAt = nil
        watchedHold = nil
        resetRun(verified: nil)
    }

    /// A new or ended run starts from nothing.
    mutating func resetRun(verified: Date?) {
        verifiedRun = verified
        idleSince = nil
        sawCharging = false
        parkedTarget = nil
        unsent = nil
        snoozes = nil
        offerDetail = nil
        fullSpeedGaveUp = nil
        lastSkip = nil
        excludedLapsing = nil
        driveToldFor = nil
    }
}
