import AppIntents
import os.log
import HearthKit

/// ▲/▼ on the Lights widget: store the page and redraw, inside the widget process (the app stays
/// closed, no Home Assistant call). It carries the drawing it belongs to with its lit-set signature, so a turn
/// keeps its page until the lit set changes; `resolveLightsPage` then resets it on the next draw.
struct LightsPageIntent: AppIntent {
    static var title: LocalizedStringResource { "Turn Lights page" }
    static var isDiscoverable: Bool { false }
    static var openAppWhenRun: Bool { false }
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "LightsPage")

    @Parameter(title: "Page") var page: Int
    @Parameter(title: "Drawn", default: "") var drawn: String

    init() { page = 0; drawn = "" }
    init(page: Int, drawn: String) { self.page = page; self.drawn = drawn }

    func perform() async throws -> some IntentResult {
        try await WidgetChange.perform(kind: LightsPageStore.widgetKind) { try await change() }
    }

    private func change() async throws -> some IntentResult {
        guard let drawn = LightsDrawn(encoded: self.drawn), let size = drawn.size else {
            // A key from before the update: the redraw after this gives it one.
            Self.logger.error("Ignoring Lights page turn without its drawing")
            return .result()
        }
        guard page >= 0 else {
            Self.logger.error("Ignoring Lights page turn to negative page \(page, privacy: .public)")
            return .result()
        }
        LightsPageStore.turn(to: page, drawn: drawn, size: size, now: .now)
        LightsPageStore.reloadWidget()
        return .result()
    }
}
