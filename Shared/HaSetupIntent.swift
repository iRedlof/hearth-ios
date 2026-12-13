import AppIntents
import SwiftUI

@MainActor final class HaSetupGate: ObservableObject {
    static let shared = HaSetupGate()
    @Published var request: UUID?
    var reconnect = false
    /// The widget whose key asked (its WidgetKit kind), so Hearth opens that widget's page.
    var kind: String?
}

/// A widget's setup key: opens Hearth on the page that fixes the widget, its own page once Home
/// Assistant is connected (`widgetSetupDestination`), else connection settings.
struct HaSetupIntent: AppIntent {
    static var title: LocalizedStringResource { "Open Home Assistant settings" }
    static var isDiscoverable: Bool { false }
    static var openAppWhenRun: Bool { true }
    @Parameter(title: "Reconnect") var reconnect: Bool
    /// The asking widget's WidgetKit kind; empty for none.
    /// Defaults to empty, so a key a widget drew before this parameter existed still runs.
    @Parameter(title: "Widget", default: "") var kind: String
    init() { reconnect = false; kind = "" }
    init(reconnect: Bool, kind: String = "") { self.reconnect = reconnect; self.kind = kind }
    @MainActor func perform() async throws -> some IntentResult {
        HaSetupGate.shared.reconnect = reconnect
        HaSetupGate.shared.kind = kind.isEmpty ? nil : kind
        HaSetupGate.shared.request = UUID()
        return .result()
    }
}
