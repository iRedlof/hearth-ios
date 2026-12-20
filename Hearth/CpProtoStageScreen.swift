#if DEBUG
import SwiftUI
import ActivityKit
import WidgetKit
import HearthKit

/// QA-73 prototype harness (DEBUG only): `-cpProtoStage <stage id>` (e.g. `04-offer`) starts a
/// LOCAL ChargePoint Live Activity in that card-unify stage with fake, masked data (Harbor Garage,
/// HBR7-14, alex), and points the ChargePoint Home Screen widget at the same stage's fixture
/// (`chargepoint-proto-<id>`). No push token, no Hearth Brain, no ChargePoint, no network: the app
/// skips its push setup on this launch (`HearthApp.init`) and the activity is requested without a
/// push type.
struct CpProtoStageScreen: View {
    let stageID: String
    @State private var status = "starting"

    static func launch() -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-cpProtoStage"), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    var body: some View {
        Text(status).font(.caption.monospaced()).padding().accessibilityIdentifier("cp-proto-stage")
            .task { status = await start() }
    }

    private func start() async -> String {
        let now = Date()
        guard let stage = (LAStageCatalog.stages(now: now) + LAStageCatalog.levelStages(now: now))
            .first(where: { $0.id == stageID }) else {
            return "cp-proto-stage unknown \(stageID)"
        }
        for activity in Activity<CpLiveActivityAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        var content = stage.content
        content.origin = ""   // the keys draw but send nothing
        do {
            _ = try Activity.request(attributes: CpLiveActivityAttributes(accountName: LAStageCatalog.account),
                                     content: ActivityContent(state: content, staleDate: nil), pushType: nil)
        } catch {
            return "cp-proto-stage activity refused: \(error.localizedDescription)"
        }
        ParityCatalog.activateWidget("chargepoint-proto-\(stageID)")
        WidgetCenter.shared.reloadTimelines(ofKind: "com.rohit.hearth.cp-lock-proto")
        return "cp-proto-stage started \(stageID)"
    }
}
#endif
