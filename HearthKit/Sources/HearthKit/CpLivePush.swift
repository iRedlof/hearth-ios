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
    /// The activities to end so that one shows: all but the first. Two can show only when the brain
    /// started one by push at the moment the app requested its own.
    public static func duplicates<ID: Equatable>(showing: [ID]) -> [ID] { Array(showing.dropFirst()) }

    /// In brain mode a local start asks ActivityKit for an update token (`pushType: .token`), so the
    /// brain can keep the activity current, and end it, with Hearth closed.
    public static func startsForPush(brainMode: Bool) -> Bool { brainMode }
}

/// Hearth Brain's alerts: thread `cp`, collapse ids `cp.offer`, `cp.done`, … (`cpAlertContent`).
public enum CpBrainPushAlerts {
    public static let thread = "cp"
    public static let idPrefix = "cp."

    /// In brain mode the brain sends every ChargePoint alert, so the phone posts no local copy
    /// (one alert, never two). The phone's own nudges (not `cp.*`) and every alert outside brain
    /// mode are posted as before.
    public static func postsLocally(id: String, brainMode: Bool) -> Bool {
        !(brainMode && id.hasPrefix(idPrefix))
    }

    /// A tap on a pushed ChargePoint alert opens the ChargePoint page. A local notification keeps
    /// today's tap.
    public static func opensChargePoint(threadId: String, identifier: String, pushed: Bool) -> Bool {
        pushed && (threadId == thread || identifier.hasPrefix(idPrefix))
    }
}
