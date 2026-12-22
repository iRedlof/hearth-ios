import SwiftUI
import HearthKit

/// Android's ChargePoint confirm and picker sheet (`ChargePointConfirmActivity`), opened by a
/// `hearth://chargepoint/<kind>` link (the widget's keys now ask in the widget itself,
/// `CpConfirmStepView`): the question, what it means, and its answers. Nothing is sent until one is
/// chosen.
struct CpConfirmSheet: View {
    let content: CpConfirmContent
    /// The chosen answer; nil when cancelled.
    let onAnswer: (CpConfirmStep?) -> Void
    @Environment(\.colorScheme) private var scheme

    private static let height: CGFloat = 400

    var body: some View {
        VStack(alignment: .leading, spacing: HearthMetrics.mediumPadding) {
            Text(content.eyebrow).font(HearthFont.groupLabel.font).foregroundStyle(HearthColor.sub(scheme))
            Text(content.title).font(HearthFont.pageTitle.font.weight(.bold)).foregroundStyle(HearthColor.ink(scheme))
                .accessibilityAddTraits(.isHeader)
            Text(content.message).font(HearthFont.callout.font).foregroundStyle(HearthColor.sub(scheme))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: HearthMetrics.smallPadding)
            if content.listsChoices { options } else { buttons }
        }
        .padding(HearthMetrics.pagePadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HearthColor.page(scheme))
        .presentationDetents([.height(Self.height)])
        .presentationDragIndicator(.visible)
    }

    /// Join's and Snooze's options, one row each (Android's `SheetOption`), then Cancel.
    private var options: some View {
        VStack(spacing: HearthMetrics.smallPadding) {
            HearthGroup(dividerInset: HearthMetrics.rowSidePadding) {
                ForEach(content.choices, id: \.title) { choice in
                    Button { onAnswer(choice.step) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(choice.title).font(HearthFont.rowTitle.font).foregroundStyle(HearthColor.ink(scheme))
                            if let detail = choice.detail {
                                Text(detail).font(HearthFont.caption.font).foregroundStyle(HearthColor.sub(scheme))
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: HearthMetrics.cardRowHeight, alignment: .leading)
                        .padding(.horizontal, HearthMetrics.rowSidePadding)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            Button(content.cancelTitle) { onAnswer(nil) }.hearthInline()
        }
    }

    /// Cancel / Not yet beside the confirm button (Android's `SheetButtons`; Leave and Stop in red).
    private var buttons: some View {
        HStack(spacing: HearthMetrics.mediumPadding) {
            Button { onAnswer(nil) } label: { Text(content.cancelTitle).frame(maxWidth: .infinity) }.hearthInline()
            ForEach(content.choices, id: \.title) { choice in
                if choice.destructive {
                    Button { onAnswer(choice.step) } label: { Text(choice.title).frame(maxWidth: .infinity) }
                        .hearthDestructive()
                } else {
                    Button { onAnswer(choice.step) } label: { Text(choice.title).frame(maxWidth: .infinity) }.hearthInk()
                }
            }
        }
    }
}

/// The details sheet while it is open: the card is read again on every `RefreshSignal`, so the brain's
/// answer that lands after a pushed alert opened the sheet replaces the saved card (#292 review).
struct CpLiveDetailsSheet: View {
    /// Hearth's inert tabs (previews and tests) read no card.
    let inert: Bool
    let onSettings: () -> Void
    @ObservedObject private var refresh = RefreshSignal.shared

    var body: some View {
        CpDetailsSheet(card: inert ? nil : CpCardSource.current(),
                       brainMode: !inert && CpBrainModeCache.runsChargePoint, onSettings: onSettings)
    }
}

/// The ChargePoint details sheet (Android "ChargePoint details", opened by
/// `hearth://chargepoint-details` and ChargePoint notifications): what the card is drawn from, its
/// "Details" section (F-107), its summary, and the way to ChargePoint's settings.
struct CpDetailsSheet: View {
    let card: CpCardSource.Card?
    /// Hearth Brain runs ChargePoint for this iPhone: with no card kept, the sheet says the brain
    /// hasn't read it yet, never that ChargePoint isn't set up here (QA-101 DL-DETAILS).
    let brainMode: Bool
    let onSettings: () -> Void

    var body: some View {
        HearthPage("ChargePoint details", subtitle: card?.display.site) {
            if let card {
                HearthGroup(dividerInset: HearthMetrics.rowSidePadding) {
                    ForEach(cpDetailRows(card.display, state: card.state)) { row in
                        HearthValueRow(row.name, value: row.value)
                    }
                }
                let details = cpDetailsSection(card.display, state: card.state, run: card.run)
                if !details.isEmpty {
                    HearthGroup("Details", dividerInset: HearthMetrics.rowSidePadding) {
                        ForEach(details) { row in
                            HearthValueRow(row.name, value: row.value)
                        }
                    }
                }
                HearthGroup("Summary", dividerInset: HearthMetrics.rowSidePadding) {
                    HearthTextRow(cpDetailSummary(card.display))
                }
            } else {
                HearthFootnote(cpDetailsEmptyMessage(brainMode: brainMode))
            }
            Button { onSettings() } label: { Text("ChargePoint settings").frame(maxWidth: .infinity) }
                .hearthInk()
                .padding(.horizontal, HearthMetrics.groupInset)
        }
    }
}
