import Foundation

// The Live Activity and the alerts once Hearth Brain pushes them (Phase 3b, I5–I6). Outside brain
// mode none of this applies: the app starts, updates and alerts exactly as before.

/// The Live Activity's wire contract with Hearth Brain. The brain's push-to-start names the
/// attributes type and its one field; renaming either breaks every push-started activity.
public enum CpLiveWire {
    /// `attributes-type`: the app's `CpLiveActivityAttributes`, by name.
    public static let attributesType = "CpLiveActivityAttributes"
    /// `attributes`: `{"accountName": …}`, left out when nil.
    public static let accountNameKey = "accountName"
}

/// An activity the brain started by push is the one showing: the app adopts it, updates it in the
/// foreground (the same content; the newer `checkedAt` wins, `cpLiveDecide`) and never starts a
/// second one beside it.
public enum CpLiveAdoption {
    /// One activity showing, as the duplicate check sees it.
    public struct Shown: Sendable, Equatable {
        public let id: String
        /// ActivityKit gave it an update token: the brain can update and end it.
        public let hasPushToken: Bool
        /// The reading its content shows (`CpLiveContent.checkedAt`).
        public let checkedAt: Date?
        /// This phone started it (`Activity.request`), not the brain's push.
        public let startedHere: Bool

        public init(id: String, hasPushToken: Bool, checkedAt: Date?, startedHere: Bool = false) {
            self.id = id; self.hasPushToken = hasPushToken; self.checkedAt = checkedAt; self.startedHere = startedHere
        }

        /// One showing `content`, ordered by the brain's time for its state when it has one.
        public static func order(id: String, hasPushToken: Bool, content: CpLiveContent,
                                 startedHere: Bool = false) -> Shown {
            Shown(id: id, hasPushToken: hasPushToken, checkedAt: content.updatedAt ?? content.checkedAt,
                  startedHere: startedHere)
        }
    }

    /// The ids to end so that one shows. Two show only when the brain started one by push at the
    /// moment the app requested its own. Kept: the newest (by its reading) that the brain can
    /// update; with none that it can, the first.
    public static func duplicates(showing: [Shown]) -> [String] {
        // `checkedAt` is the content's order: the brain's time when it has one (`Shown.order`).
        guard let kept = keep(showing) else { return [] }
        return showing.map(\.id).filter { $0 != kept }
    }

    static func keep(_ showing: [Shown]) -> String? {
        let updatable = showing.filter(\.hasPushToken)
        guard let newest = updatable.max(by: { ($0.checkedAt ?? .distantPast) < ($1.checkedAt ?? .distantPast) })
        else {
            // None the brain can update yet: the app's own, whose token is coming (QA-03), else the first.
            return (showing.first(where: \.startedHere) ?? showing.first)?.id
        }
        return newest.id
    }

    /// QA-03: iOS does not hand the app the update token of an activity the brain started by
    /// push (seen on the iOS 27 Simulator in the background and the foreground alike), so the
    /// brain can neither update nor end it. In brain mode, wherever the app may start one (the
    /// foreground), it starts its own, with a token, and the duplicate check keeps that one.
    public static func replacesTokenless(hasPushToken: Bool, startedHere: Bool, canStart: Bool,
                                         brainMode: Bool) -> Bool {
        brainMode && canStart && !hasPushToken && !startedHere
    }

    /// What becomes of the brain's tokenless activity (`replacesTokenless`) once the app has
    /// decided its next step with it showing (`cpLiveDecide`, whose older-read guard orders the
    /// pushed content against the cached answer by the brain's state time).
    public enum Replacement: Equatable, Sendable {
        /// The app's own activity, with a token, starts with this content, and the tokenless one ends.
        case replace(CpLiveContent)
        /// The run is over: the tokenless one ends (with the Complete card when done), and nothing starts.
        case end(final: CpLiveContent?)

        /// An offer alert behind this refresh is Hearth's notification only for a replacement (a
        /// start can't carry it); a run that is over has nothing to announce.
        public var postsPendingAlert: Bool {
            if case .replace = self { return true }
            return false
        }
    }

    /// After the replacement's start: the tokenless one is left for the duplicate check only when
    /// the app's own started; otherwise it ends now, never frozen nor retried at every foreground.
    public static func keepsTokenless(afterStart outcome: CpLiveStartRecord.Outcome) -> Bool {
        outcome == .started
    }

    /// How long an activity is given, from when this phone first saw it, for its update token before
    /// it counts as tokenless: a device's foreground push-start reaches the app before its token.
    public static let tokenlessGrace: TimeInterval = 3
    static let tokenPoll: TimeInterval = 0.25

    /// Whether the activity is tokenless: false as soon as its token is there (`hasToken`), true
    /// once `tokenlessGrace` from `firstSeen` has passed without one. Waits at most the grace left.
    public static func confirmsTokenless(firstSeen: Date, hasToken: () -> Bool, now: () -> Date,
                                         sleep: (TimeInterval) async -> Void) async -> Bool {
        let deadline = firstSeen.addingTimeInterval(tokenlessGrace)
        while !hasToken() {
            // Cancelled: `Task.sleep` would return at once and spin out the grace. Not judged.
            guard !Task.isCancelled else { return false }
            let left = deadline.timeIntervalSince(now())
            guard left > 0 else { return true }
            await sleep(min(tokenPoll, left))
        }
        return false
    }

    /// Never leaves a tokenless activity behind: any state still shown (in line, an offer, a hold,
    /// snoozed, charging) is replaced, from the newer of the pushed content and the answer; out of
    /// line or done, it ends.
    public static func replacement(for action: CpLiveAction, shown: CpLiveContent) -> Replacement {
        let content: CpLiveContent
        switch action {
        case .end(let final): return .end(final: final)
        case .none: content = shown                     // the answer is older, or shows the same
        case .update(let next, _), .start(let next): content = next
        }
        return content.phase == .done ? .end(final: content) : .replace(content)
    }

    /// Brain mode, with a cached answer that cannot drive the activity: what it shows is marked
    /// stale, unless it was read after that answer (the brain pushed a newer reading since; its own
    /// stale date then says when it goes old). Content with no reading is always marked.
    public static func marksStale(shownCheckedAt: Date?, cachedCheckedAt: Date?) -> Bool {
        guard let shown = shownCheckedAt else { return true }
        guard let cached = cachedCheckedAt else { return false }
        return shown <= cached
    }

    /// `marksStale` by the brain's time when the activity's content carries one (a push of brain
    /// 0.3.2, or the phone's own update from an answer, `CpBrainViewRecord.liveStateTime`): a state
    /// the brain gave after the cached answer is left alone. Else by the reading's time, as before.
    public static func marksStale(shown: CpLiveContent, cached: CpBrainViewRecord?) -> Bool {
        if let shownTime = shown.updatedAt, let cached { return shownTime <= cached.liveStateTime }
        return marksStale(shownCheckedAt: shown.checkedAt, cachedCheckedAt: cached.map { $0.observedAt ?? $0.brainNow })
    }

    /// What an activity arriving (the app's start, or the brain's by push) runs.
    public enum Arrival: Sendable, Equatable {
        /// The usual sync from the cache.
        case sync
        /// Only the duplicate check: the cache is too old to start, update or mark anything.
        case endDuplicatesOnly
    }

    public static func onArrival(brainMode: Bool, cacheDrives: Bool) -> Arrival {
        brainMode && !cacheDrives ? .endDuplicatesOnly : .sync
    }

    /// In brain mode a local start asks ActivityKit for an update token (`pushType: .token`), so the
    /// brain can keep the activity current, and end it, with Hearth closed.
    public static func startsForPush(brainMode: Bool) -> Bool { brainMode }
}

/// Hearth Brain's alerts: thread `cp`, collapse ids `cp.offer`, `cp.done`, … (`cpAlertContent`).
public enum CpBrainPushAlerts {
    public static let thread = "cp"
    public static let idPrefix = "cp."

    /// Every collapse id the brain pushes: `cpAlertContent`'s, plus its sign-in alert and the run
    /// moving to another iPhone (brain `BrainRuntime.raise`, `BrainRuntime.runMoved`).
    public static let brainIds: Set<String> = Set(
        [CpAlert.offer, .secondOffer, .accepted, .snoozed, .driveNow, .failed, .signedOut, .done, .doneCharging,
         .pluggedIn].map { cpAlertContent($0, who: "", by: CP_ALERT_UNKNOWN_DEADLINE).id }
    ).union(["cp.signIn", "cp.runMoved"])

    /// In brain mode the brain sends these alerts, so the phone posts no local copy (one alert,
    /// never two). The phone's own nudges, and every alert outside brain mode, are posted as before.
    public static func postsLocally(id: String, brainMode: Bool) -> Bool {
        !(brainMode && brainIds.contains(id))
    }

    /// A Hearth Brain alert: a pushed ChargePoint notification. These show with Hearth in the
    /// foreground too; the phone's own local ones don't.
    public static func isBrainAlert(threadId: String, identifier: String, pushed: Bool) -> Bool {
        pushed && isChargePoint(threadId: threadId, identifier: identifier)
    }

    /// A tap on ANY ChargePoint notification opens the ChargePoint details sheet (F-104: every CP
    /// notification has a content target; F-107: on iOS that card is `CpDetailsSheet`). Hearth
    /// Brain's pushed alerts and the phone's own (phone mode, `CpNotify`, which posts in this
    /// thread) alike.
    public static func opensChargePoint(threadId: String, identifier: String) -> Bool {
        isChargePoint(threadId: threadId, identifier: identifier)
    }

    private static func isChargePoint(threadId: String, identifier: String) -> Bool {
        threadId == thread || identifier.hasPrefix(idPrefix)
    }
}
