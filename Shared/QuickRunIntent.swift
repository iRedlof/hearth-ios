import AppIntents
import HearthKit

/// Run a script from the Quick widget (`script.turn_on`), once per tap (`TileRunRuntime`). Not
/// gated (running a scene/routine is the "safe" set on Android's home screen).
struct QuickRunIntent: AppIntent {
    static var title: LocalizedStringResource { "Run script" }
    static var isDiscoverable: Bool { false }

    @Parameter(title: "Script") var id: String
    /// What the tapped tile was drawn after (`TileTapToken`): each drawing sends at most once.
    @Parameter(title: "Shown", default: "") var shown: String

    init() {}
    init(_ id: String, shown: String) { self.id = id; self.shown = shown }

    func perform() async throws -> some IntentResult {
        try await WidgetChange.perform(kind: "com.rohit.hearth.quick") { try await change() }
    }

    private func change() async throws -> some IntentResult {
        guard id.hasPrefix("script.") else { return .result() }
        TileRunRuntime.perform(kind: TileRunRuntime.quickKind, id: id, turnOn: true, shown: shown) { $0.scriptIds }
        return .result()
    }
}
