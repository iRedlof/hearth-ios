import AppIntents
import WidgetKit
import HearthKit

/// Manual keys use the same tested runtime, preserving Auto mode and recording command feedback.
/// A LiveActivityIntent, as `CpJoinIntent` and `CpControlIntent` are, so it runs in the app's
/// process (launched in the background when needed), where a Hearth Brain command may wait for
/// its outcome; the widget extension may be suspended first.
/// It asks for the unlocked iPhone, as every other key that sends does; unlocked, the tap runs at once.
struct CpCommandIntent: LiveActivityIntent {
    static var title: LocalizedStringResource { "ChargePoint command" }
    static var isDiscoverable: Bool { false }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    @Parameter(title: "Command") var command: String
    @Parameter(title: "Rendered origin", default: "") var origin: String

    init() {}
    init(_ command: String, origin: String) { self.command = command; self.origin = origin }

    @MainActor
    func perform() async throws -> some IntentResult {
        // QA-49: after this run's own work, the app's process ends an activity whose run is over.
        defer { CpLiveWake.start(.intent) }
        // Drawn only on the widget's keys (`CpBeaconView`).
        guard cpDrawnCommandSends(command) else {
            // Nothing is sent and no question opens: one opened from the app's process would show
            // seconds later, under a finger tapping again.
            CpPendingConfirmStore.reloadWidget(.intent)
            return .result()
        }
        await CpWidgetOperation.perform(command, origin: origin, via: .widget)
        return .result()
    }
}
