import AppIntents
import WidgetKit
import HearthKit

/// Manual keys use the same tested runtime, preserving Auto mode and recording command feedback.
/// A LiveActivityIntent, as `CpJoinIntent` and `CpControlIntent` are, so it runs in the app's
/// process (launched in the background when needed), where a Hearth Brain command may wait for
/// its outcome; the widget extension may be suspended first.
struct CpCommandIntent: LiveActivityIntent {
    static var title: LocalizedStringResource { "ChargePoint command" }
    static var isDiscoverable: Bool { false }

    @Parameter(title: "Command") var command: String
    @Parameter(title: "Rendered origin", default: "") var origin: String
    /// The surface the key is on: the widget's keys (`CpBeaconView`, the one card), or the Live
    /// Activity's Keep charging (QA-109, F-105 Q6). Older widget entries carry none: the widget.
    @Parameter(title: "Surface", default: "widget") var surface: String

    init() {}
    init(_ command: String, origin: String, surface: CpConfirmSurface = .widget) {
        self.command = command; self.origin = origin; self.surface = surface.rawValue
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        // QA-49: after this run's own work, the app's process ends an activity whose run is over.
        defer { CpLiveWake.start(.intent) }
        if surface == CpConfirmSurface.liveActivity.rawValue, await cpLiveSendAtOnce(command, origin: origin) { return .result() }
        let via: HaBrainCommandVia = surface == CpConfirmSurface.liveActivity.rawValue ? .liveActivity : .widget
        await CpWidgetOperation.perform(command, origin: origin, via: via)
        return .result()
    }
}
