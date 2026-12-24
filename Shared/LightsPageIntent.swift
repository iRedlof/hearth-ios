import AppIntents
import os.log
import HearthKit

/// ▲/▼ on the Lights widget: store the page and redraw, inside the widget process (the app stays
/// closed, no Home Assistant call). It carries the render's lit-set signature, so a turn keeps its
/// page until the lit set changes; `resolveLightsPage` then resets it on the next draw.
struct LightsPageIntent: AppIntent {
    static var title: LocalizedStringResource { "Turn Lights page" }
    static var isDiscoverable: Bool { false }
    static var openAppWhenRun: Bool { false }
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "LightsPage")

    @Parameter(title: "Family") var family: String
    @Parameter(title: "Page") var page: Int
    @Parameter(title: "Lit lights") var onSignature: String

    init() { family = ""; page = 0; onSignature = "" }
    init(size: PanelSize, page: Int, onSignature: String) {
        self.family = lightsPageFamily(size); self.page = page; self.onSignature = onSignature
    }

    func perform() async throws -> some IntentResult {
        try await WidgetChange.perform(kind: LightsPageStore.widgetKind) { try await change() }
    }

    private func change() async throws -> some IntentResult {
        guard let size = lightsPageFamilySize(family) else {
            Self.logger.error("Ignoring Lights page turn for unknown family \(family, privacy: .public)")
            return .result()
        }
        guard page >= 0 else {
            Self.logger.error("Ignoring Lights page turn to negative page \(page, privacy: .public)")
            return .result()
        }
        LightsPageStore.save(LightsPageState(page: page, onSignature: onSignature),
                             kind: LightsPageStore.widgetKind, size: size)
        LightsPageStore.reloadWidget()
        return .result()
    }
}
