#if DEBUG
import SwiftUI
import WidgetKit
import HearthKit

/// QA-73 PR 5's harness (DEBUG only): `-cpCardWidgetStage <stage id>` (e.g. `04-offer`,
/// `02-in-line-5levels`) seeds the ChargePoint widget with that card stage from the stage catalog
/// (masked data: Harbor Garage, HBR7-14, alex) and reloads it, so the real widget on the Home
/// Screen draws it through its own provider (`CpWidgetStageSeam`). `clear` removes the seed. The
/// keys draw but send nothing (no origin); with `-cpCardWidgetStageOrigin` they are live controls
/// carrying a stand-in origin that no store holds (a step opens, nothing is sent).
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

    /// `-cpCardWidgetStageOrigin`: the seeded card's keys carry a stand-in target, so they are live.
    private static var liveKeys: Bool { ProcessInfo.processInfo.arguments.contains("-cpCardWidgetStageOrigin") }

    private func seed() -> String {
        defer {
            CpPhoneLog.noteReload(.app)   // F-96: the seeded draw names the app as who asked
            WidgetCenter.shared.reloadTimelines(ofKind: HearthAppGroup.chargePointWidgetKind)
        }
        // `turns`: how many ↻ refreshes have run (`RefreshTurnsStore`, bumped in the intent's own
        // run): the tap proof's evidence that a ↻ ran its refresh, not just woke the app.
        guard stageID != "turns" else {
            // And what else a tap could have done: the blank taps, an open step, the last command.
            let step = CpPendingConfirmStore.load(.widget)?.kind.rawValue ?? "none"
            // Signed out there is no brain feedback to read: a key that acts leaves the phone's last action instead.
            let brain = CpBrainCommands.latestFeedback()?.requestId ?? "none"
            let command = (try? CpSessionStore.repository().store.snapshot()).map { store in
                brain + "/" + (store.lastAction.map { "\($0.action.replacingOccurrences(of: " ", with: "-"))@\($0.at.timeIntervalSince1970)" } ?? "none")
            } ?? "?"
            let liveStep = CpPendingConfirmStore.load(.liveActivity)?.kind.rawValue ?? "none"
            return "cp-card-widget-stage turns \(RefreshTurnsStore.turns(kind: CpWidgetRefreshIntent.kind)) "
                + "blank \(CpWidgetBlankTapStore.count) step \(step) command \(command) "
                + "liveBlank \(CpWidgetBlankTapStore.liveCount) liveStep \(liveStep)"
        }
        guard stageID != "clear" else {
            CpWidgetStageSeam.clear()
            return "cp-card-widget-stage cleared"
        }
        let now = Date()
        let all = CpCardStageCatalog.stages(now: now) + CpCardStageCatalog.levelStages(now: now)
            + CpCardStageCatalog.extraStages(now: now)
        if let beacon = beaconSeam(all, now: now) {
            beacon.save()
            return "cp-card-widget-stage seeded \(stageID)"
        }
        guard let stage = all.first(where: { $0.id == stageID }) else { return "cp-card-widget-stage unknown \(stageID)" }
        CpWidgetStageSeam(id: stage.id, snap: stage.card, state: stage.input.state, confirm: stage.confirm?.step,
                          phaseWire: CpWidgetStageSeam.phaseWire(stage.confirm?.phase),
                          until: now.addingTimeInterval(CpWidgetStageSeam.lifetime),
                          keyOrigin: Self.liveKeys ? CpWidgetStageSeam.standInOrigin : nil).save()
        return "cp-card-widget-stage seeded \(stageID)"
    }

    /// `beacon:<parity id>` (e.g. `beacon:available`): the Beacon card the widget draws for a state
    /// the one card doesn't show (idle, sign-in, setup), from the parity fixture, with no state (so
    /// no stage). `beacon-step:<parity id>` adds the accept step's question over it
    /// (`CpConfirmStepView`). Its keys carry the fixture's own origin, which no store holds.
    private func beaconSeam(_ stages: [CpCardStage], now: Date) -> CpWidgetStageSeam? {
        let parts = stageID.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, ["beacon", "beacon-step"].contains(parts[0]),
              let card = ParityCatalog.chargePointCards(now: now).first(where: { $0.id == parts[1] })?.card
        else { return nil }
        let step = parts[0] == "beacon-step" ? stages.first(where: { $0.id == "11-accept-asks" })?.confirm?.step : nil
        return CpWidgetStageSeam(id: stageID, snap: card, state: nil, confirm: step, phaseWire: nil,
                                 until: now.addingTimeInterval(CpWidgetStageSeam.lifetime))
    }
}
#endif
