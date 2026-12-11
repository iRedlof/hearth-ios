import ActivityKit
import Foundation
import HearthKit

/// The ChargePoint Live Activity (mock for approval; see harmony/analysis/cp-live-activity-plan.md).
/// What does not change while it runs is here; the rest is `CpLiveContent`, sent on each update.
///
/// Wire contract with Hearth Brain (Phase 3b): its push-to-start names this type
/// (`attributes-type`, `CpLiveWire.attributesType`) and sends `{"accountName": …}` as
/// `attributes`; its pushed `content-state` is `CpLiveContent` (the brain's golden decodes in
/// `CpLivePushTests`). Renaming the type or the field breaks every activity the brain starts.
struct CpLiveActivityAttributes: ActivityAttributes {
    typealias ContentState = CpLiveContent
    /// The account's name as the widget shows it (the part before the "@"). nil: no name is shown.
    /// A different account ends the activity rather than changing this.
    let accountName: String?
}

// MARK: - Keys

/// The keys run in the app's process (`LiveActivityIntent`): Accept, Snooze and Leave first open
/// their step in the key row (`CpLiveConfirmOpenIntent`), and only its answer
/// (`CpConfirmAnswerIntent`) goes through the widget's command path (`CpWidgetOperation`), which
/// checks the shown origin before anything is sent.
