import SwiftUI
import os
import HearthKit

/// The ChargePoint card as it stands when a widget link opens Hearth: the brain's in brain mode,
/// else the phone's own store. Read once, when the sheet opens.
@MainActor enum CpCardSource {
    struct Card {
        let display: CpSnapshot
        let state: CpState?
        let location: CpLocation?
        let autoArmed: Bool
        let acceptMode: CpAcceptMode?
    }

    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "CpWidgetSheets")

    static func current(now: Date = .now) -> Card? {
        if CpBrainModeCache.runsChargePoint {
            guard let record = CpBrainViewCache.current() else { return nil }
            return Card(display: record.display, state: record.state, location: record.state?.location,
                        autoArmed: record.state?.autoOn ?? record.display.autoOn, acceptMode: record.acceptMode)
        }
        do {
            let stored = try CpSessionStore.context()
            return Card(display: try stored.displaySnapshot(now: now), state: try stored.viewState,
                        location: stored.location, autoArmed: stored.run.armed, acceptMode: nil)
        } catch {
            logger.error("ChargePoint card not read for a sheet: \(error.localizedDescription, privacy: .private)")
            return nil
        }
    }

    /// The sheet's words about the site and the run; a card that can't be read says "ChargePoint".
    static func confirmContext(_ card: Card?) -> CpConfirmContext {
        CpConfirmContext(site: card?.location?.title ?? card?.display.site ?? "ChargePoint",
                         address: card?.location?.fullAddress ?? "",
                         chargers: card?.location?.deviceIds.count ?? 0,
                         snoozesLeft: card?.state?.snoozesLeft, autoArmed: card?.autoArmed ?? false,
                         charger: card?.display.goTo, acceptMode: card?.acceptMode)
    }

    /// Sends the sheet's answer with the origin the key was drawn with; the runtime (or the
    /// brain) refuses it when the card has changed since. Every sheet opens from a widget key.
    static func send(_ step: CpConfirmStep, origin: String) async {
        switch step {
        case .perform(let name, let minutes):
            await CpWidgetOperation.perform(name, origin: origin, snoozeMinutes: minutes, via: .widget)
        case .setAuto(let mode):
            await CpWidgetOperation.setAuto(mode.rawValue, origin: origin, via: .widget)
        }
    }
}

/// Android's ChargePoint confirm and picker sheet (`ChargePointConfirmActivity`), opened from a
/// widget key: the question, what it means, and its answers. Nothing is sent until one is chosen.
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

/// The ChargePoint details sheet the card's own tap opens (Android "ChargePoint details"): what
/// the card is drawn from, its summary, and the way to ChargePoint's settings.
struct CpDetailsSheet: View {
    let card: CpCardSource.Card?
    let onSettings: () -> Void

    var body: some View {
        HearthPage("ChargePoint details", subtitle: card?.display.site) {
            if let card {
                HearthGroup(dividerInset: HearthMetrics.rowSidePadding) {
                    ForEach(cpDetailRows(card.display, state: card.state)) { row in
                        HearthValueRow(row.name, value: row.value)
                    }
                }
                HearthGroup("Summary", dividerInset: HearthMetrics.rowSidePadding) {
                    HearthTextRow(cpDetailSummary(card.display))
                }
            } else {
                HearthFootnote("ChargePoint isn't set up on this iPhone yet.")
            }
            Button { onSettings() } label: { Text("ChargePoint settings").frame(maxWidth: .infinity) }
                .hearthInk()
                .padding(.horizontal, HearthMetrics.groupInset)
        }
    }
}
