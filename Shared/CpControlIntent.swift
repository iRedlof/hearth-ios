import AppIntents
import WidgetKit
import HearthKit

/// Explicit Auto control: idle joins and arms; queued resumes; turning off preserves run history.
/// A LiveActivityIntent, so it runs in the app's process, which may start the Live Activity on
/// Join + Auto (the widget extension may not).
struct CpControlIntent: LiveActivityIntent {
    static var title: LocalizedStringResource { "ChargePoint" }
    static var isDiscoverable: Bool { false }

    @Parameter(title: "Desired mode") var action: String
    @Parameter(title: "Rendered origin", default: "") var origin: String

    init() {}
    init(_ action: String, origin: String) { self.action = action; self.origin = origin }

    @MainActor func perform() async throws -> some IntentResult {
        // QA-49: after this run's own work, the app's process ends an activity whose run is over.
        defer { CpLiveWake.start(.intent) }
        // On no surface of its own (the ownership harness's): an App Intent run as such.
        await CpWidgetOperation.setAuto(action, origin: origin, via: .intent)
        return .result()
    }
}
