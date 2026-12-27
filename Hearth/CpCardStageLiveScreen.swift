#if DEBUG
import SwiftUI
import ActivityKit
import HearthKit

/// QA-73 PR 4's harness (DEBUG only): `-cpCardStage <stage id>` (e.g. `04-offer`,
/// `02-in-line-5levels`) starts a LOCAL ChargePoint Live Activity in that card stage, from the
/// stage catalog's content (masked data: Harbor Garage, HBR7-14, alex), and ends any other. No
/// push type, no Hearth Brain, no ChargePoint: the keys draw but send nothing (`origin` empty), or
/// with `-cpCardStageOrigin` act on a placeholder origin no command path decodes.
struct CpCardStageLiveScreen: View {
    let stageID: String
    @State private var status = "starting"

    static func launch() -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-cpCardStage"), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    /// `-cpCardStageOrigin` (QA-109's tap proof): the keys keep the catalog's placeholder origin, so
    /// they are live controls (a step opens in the row; a command is refused: no path decodes it).
    private static var liveKeys: Bool { ProcessInfo.processInfo.arguments.contains("-cpCardStageOrigin") }

    var body: some View {
        Text(status).font(.caption.monospaced()).padding().accessibilityIdentifier("cp-card-stage")
            .task { status = await start() }
    }

    private func start() async -> String {
        let now = Date()
        let all = CpCardStageCatalog.stages(now: now) + CpCardStageCatalog.levelStages(now: now)
            + CpCardStageCatalog.extraStages(now: now)
        guard let stage = all.first(where: { $0.id == stageID }) else { return "cp-card-stage unknown \(stageID)" }
        for activity in Activity<CpLiveActivityAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        var content = stage.content
        if content.pendingStep != nil {
            // A step draws only with an origin: the catalog's placeholder, which no command path can
            // decode (its keys refuse). It holds 20 s in the catalog; here while the shots are taken.
            content.stepUntil = now.addingTimeInterval(600)
        } else if !Self.liveKeys {
            content.origin = ""   // as when it was dropped: one Open app for the keys that need it (QA-543)
        }
        do {
            _ = try Activity.request(attributes: CpLiveActivityAttributes(accountName: CpCardStageCatalog.account),
                                     content: ActivityContent(state: content, staleDate: nil), pushType: nil)
        } catch {
            return "cp-card-stage refused \(error.localizedDescription)"
        }
        return "cp-card-stage started \(stageID)"
    }
}
#endif
