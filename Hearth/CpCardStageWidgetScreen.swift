#if DEBUG
import SwiftUI
import WidgetKit
import HearthKit

/// QA-73 PR 5's harness (DEBUG only): `-cpCardWidgetStage <stage id>` (e.g. `04-offer`,
/// `02-in-line-5levels`) seeds the ChargePoint widget with that card stage from the stage catalog
/// (masked data: Harbor Garage, HBR7-14, alex) and reloads it, so the real widget on the Home
/// Screen draws it through its own provider (`CpWidgetStageSeam`). `clear` removes the seed. The
/// keys draw but send nothing (no origin).
struct CpCardStageWidgetScreen: View {
    let stageID: String
    @State private var status = "seeding"

    static func launch() -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-cpCardWidgetStage"), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    var body: some View {
        Text(status).font(.caption.monospaced()).padding().accessibilityIdentifier("cp-card-widget-stage")
            .task { status = seed() }
    }

    private func seed() -> String {
        defer {
            CpPhoneLog.noteReload(.app)   // F-96: the seeded draw names the app as who asked
            WidgetCenter.shared.reloadTimelines(ofKind: HearthAppGroup.chargePointWidgetKind)
        }
        guard stageID != "clear" else {
            CpWidgetStageSeam.clear()
            return "cp-card-widget-stage cleared"
        }
        let now = Date()
        let all = CpCardStageCatalog.stages(now: now) + CpCardStageCatalog.levelStages(now: now)
            + CpCardStageCatalog.extraStages(now: now)
        guard let stage = all.first(where: { $0.id == stageID }) else { return "cp-card-widget-stage unknown \(stageID)" }
        CpWidgetStageSeam(id: stage.id, snap: stage.card, state: stage.input.state, confirm: stage.confirm?.step,
                          phaseWire: CpWidgetStageSeam.phaseWire(stage.confirm?.phase),
                          until: now.addingTimeInterval(CpWidgetStageSeam.lifetime)).save()
        return "cp-card-widget-stage seeded \(stageID)"
    }
}
#endif
