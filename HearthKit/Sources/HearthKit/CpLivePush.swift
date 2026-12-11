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

        public init(id: String, hasPushToken: Bool, checkedAt: Date?) {
            self.id = id; self.hasPushToken = hasPushToken; self.checkedAt = checkedAt
        }

        /// One showing `content`, ordered by the brain's time for its state when it has one.
        public static func order(id: String, hasPushToken: Bool, content: CpLiveContent) -> Shown {
            Shown(id: id, hasPushToken: hasPushToken, checkedAt: content.updatedAt ?? content.checkedAt)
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
        else { return showing.first?.id }
        return newest.id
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

    /// A tap on a pushed ChargePoint alert opens the ChargePoint page. A local notification keeps
    /// today's tap.
    public static func opensChargePoint(threadId: String, identifier: String, pushed: Bool) -> Bool {
        pushed && (threadId == thread || identifier.hasPrefix(idPrefix))
    }
}
