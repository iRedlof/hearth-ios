#if DEBUG
import SwiftUI
import HearthKit

/// QA-73 PR 3: the one card's stages as the memory guard's fixtures (`-parityBudget
/// chargepoint-card-<stage> medium`, `WidgetBudgetRenderTests`): the stage's medium-widget card,
/// drawn by the widget's own body (`CpWidgetEntryBody`, QA-73 PR 5). App only (the widget
/// extension never links the stage catalog); the budget screen asks here before `ParityCatalog`.
enum CpCardStageFixtures {
    static let prefix = "chargepoint-card-"

    @MainActor static func view(_ id: String) -> AnyView? {
        guard id.hasPrefix(prefix) else { return nil }
        let stageId = String(id.dropFirst(prefix.count))
        let now = Date()
        let stage = (CpCardStageCatalog.stages(now: now) + CpCardStageCatalog.levelStages(now: now))
            .first { $0.id == stageId }
        guard let body = stage?.widgetBody(now: now), body.card != nil else { return nil }
        return AnyView(body)
    }
}
#endif
