import ActivityKit
import AppIntents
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

/// The keys run in the app's process (`LiveActivityIntent`), through the same command path as the
/// widget's keys (`CpWidgetOperation`), which checks the shown origin before anything is sent.

/// Accept asks for Face ID / the passcode first: it commits the person to a charger.
struct CpLiveAcceptIntent: LiveActivityIntent {
    static var title: LocalizedStringResource { "Accept ChargePoint offer" }
    static var isDiscoverable: Bool { false }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
    @Parameter(title: "Rendered origin", default: "") var origin: String

    init() {}
    init(origin: String) { self.origin = origin }

    @MainActor
    func perform() async throws -> some IntentResult {
        await CpWidgetOperation.perform("accept", origin: origin, via: .liveActivity)
        return .result()
    }
}

/// Snooze for the standard hour, in place, as the widget's Snooze does.
struct CpLiveSnoozeIntent: LiveActivityIntent {
    static var title: LocalizedStringResource { "Snooze ChargePoint offer" }
    static var isDiscoverable: Bool { false }
    @Parameter(title: "Rendered origin", default: "") var origin: String

    init() {}
    init(origin: String) { self.origin = origin }

    @MainActor
    func perform() async throws -> some IntentResult {
        await CpWidgetOperation.perform("snooze", origin: origin, via: .liveActivity)
        return .result()
    }
}

/// Leave the line: offered only when no snooze is left, as on the widget. It gives up the place,
/// so it asks for an unlock too.
struct CpLiveLeaveIntent: LiveActivityIntent {
    static var title: LocalizedStringResource { "Leave ChargePoint waitlist" }
    static var isDiscoverable: Bool { false }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
    @Parameter(title: "Rendered origin", default: "") var origin: String

    init() {}
    init(origin: String) { self.origin = origin }

    @MainActor
    func perform() async throws -> some IntentResult {
        await CpWidgetOperation.perform("leave", origin: origin, via: .liveActivity)
        return .result()
    }
}
