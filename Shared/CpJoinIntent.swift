import AppIntents
import WidgetKit
import HearthKit

/// Join the ChargePoint waitlist **in place** (no app launch) at the saved location — joining every
/// charger there, as the ChargePoint app does. The widget's Join key asks first, in Hearth's
/// "Auto-run / Join" sheet (`CpConfirmSheet`); this intent is the ownership harness's.
/// A LiveActivityIntent, as `CpControlIntent` is, so it runs in the app's process
/// (launched in the background when it is not running), which starts the Live Activity at once;
/// the widget extension may not. `CpWidgetOperation.perform` still reloads the widget's timeline.
struct CpJoinIntent: LiveActivityIntent {
    static var title: LocalizedStringResource { "Join ChargePoint waitlist" }
    static var isDiscoverable: Bool { false }
    @Parameter(title: "Rendered origin", default: "") var origin: String

    init() {}
    init(origin: String) { self.origin = origin }

    @MainActor
    func perform() async throws -> some IntentResult {
        // QA-49: after this run's own work, the app's process ends an activity whose run is over.
        defer { CpLiveWake.start(.intent) }
        // On no surface of its own (the ownership harness's): an App Intent run as such.
        await CpWidgetOperation.perform("join", origin: origin, via: .intent)
        return .result()
    }
}
