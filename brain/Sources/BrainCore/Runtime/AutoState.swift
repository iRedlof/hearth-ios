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

/// Full speed only's time budget (ruling F-41): a snooze try is started only while it and the
/// accept after it can still finish before the deadline, even when every call runs to its time-out.
enum FullSpeedPolicy {
    /// A snooze try: its preflight `user_status`, the snooze detail re-read, the snooze itself.
    static let snoozeCalls = 3
    /// The accept after it: its preflight `user_status` and the accept.
    static let acceptCalls = 2
    /// The longest one call may take (the transport ends every call by then).
    static let callTimeout = CpNoRedirect.resourceTimeout
    /// The slowest gate pace between two calls (the sandbox's: one call per 3 s).
    static let slowestPace: TimeInterval = 3
    /// One reading at the default deadline cadence, before the next step can start.
    static let readingCadence = TimeInterval(RunCadence.defaultDeadlineSeconds)
    /// 5 calls × (30 s + 3 s) + 5 s = 170 s: with less left than this, accept now.
    static let snoozeBudget = Double(snoozeCalls + acceptCalls) * (callTimeout + slowestPace) + readingCadence
    /// An offer with no deadline: Full speed tries this long at most, then accepts.
    static let noDeadlineLimit: TimeInterval = 60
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
    /// When Full speed first saw an offer with no deadline (F-41's 60 s).
    var fullSpeedSeen: ForTarget<Date>?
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
        fullSpeedSeen = nil
        lastSkip = nil
        excludedLapsing = nil
    }
}
