import AppIntents
import HearthKit

/// Toggle a favourite from the widget (flip switch/light/fan/input_boolean, run a script), once
/// per tap (`TileRunRuntime`). Not gated.
struct FavToggleIntent: AppIntent {
    static var title: LocalizedStringResource { "Toggle favourite" }
    static var isDiscoverable: Bool { false }

    @Parameter(title: "Entity") var id: String
    @Parameter(title: "Turn on") var turnOn: Bool
    /// What the tapped tile was drawn after (`TileTapToken`): each drawing sends at most once.
    @Parameter(title: "Shown", default: "") var shown: String

    init() {}
    init(_ id: String, turnOn: Bool, shown: String) { self.id = id; self.turnOn = turnOn; self.shown = shown }

    func perform() async throws -> some IntentResult {
        try await WidgetChange.perform(kind: "com.rohit.hearth.favourites") { try await change() }
    }

    private func change() async throws -> some IntentResult {
        TileRunRuntime.perform(kind: TileRunRuntime.favouritesKind, id: id, turnOn: turnOn, shown: shown) { $0.favouriteIds }
        return .result()
    }
}
