import SwiftUI
import HearthKit

/// QA-73 PR 5: the ChargePoint medium widget's body for one timeline entry, the one place that
/// decides what it draws (the widget, the app's gallery and the render and audit harnesses all
/// draw this). Every run state is the one card (`CpCardView`, the Live Activity's), an open step
/// asking in its key row; a state the card doesn't show (idle, sign-in, setup) is still
/// `CpBeaconView`'s, and an open step over it `CpConfirmStepView`'s, until PR 6.
///
/// Everything it draws from is carried by the entry (the stage was read when the entry was made),
/// so nothing is read while it draws.
struct CpWidgetEntryBody: View {
    let snap: CpSnapshot
    /// The state and facts the snapshot was drawn from; nil: none (the Beacon card).
    let stage: CpWidgetCardStage?
    var confirm: CpPendingConfirm? = nil
    var confirmPhase: CpConfirmSendPhase? = nil
    /// What ran out, and the command running, for the Beacon card (the card reads its own).
    var elapsed: CpElapsedKind? = nil
    var running: String? = nil
    /// The entry's date: each one's countdown and deadlines are drawn for it.
    let date: Date

    /// The one card for this entry, or nil when it is the Beacon card's.
    nonisolated var card: CpCardModel? {
        CpCardModel.widget(snap, stage: stage, confirm: confirm, confirmPhase: confirmPhase, now: date)
    }

    var body: some View {
        if let card {
            CpCardView(card: card, drawnFor: date)
        } else if let confirm {
            CpConfirmStepView(step: confirm, phase: confirmPhase, now: date)
        } else {
            CpBeaconView(snap, drawnFor: date, elapsed: elapsed, runningCommand: running)
        }
    }
}
