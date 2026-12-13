import SwiftUI
import HearthKit

/// Horizontal scrolling strip of widget mini-cards for the Home dashboard: each card is the widget
/// itself, drawn small with the person's own data, over its name and state (Android's live
/// thumbnails). Problems sort first, then a trailing "+ Add" card.
struct YourWidgetsStrip: View {
    @Environment(\.colorScheme) private var colorScheme

    let items: [HomeWidgetItem]
    /// The data each widget's picture draws; a kind without any is drawn as a placeholder.
    var previews: [HomeWidgetKind: CardStylePreviewData] = [:]
    var thermostat: ThermostatEntryPayload?
    var onTap: (HomeRoute) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 12) {
                // Already ordered: the placed widgets first (`yourWidgetItems`).
                ForEach(items) { item in
                    widgetCard(item)
                }

                addWidgetCard
            }
            // Every card as tall as the tallest, the Add card included.
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, HearthMetrics.groupInset)
        }
    }

    // MARK: - Widget Card

    private func widgetCard(_ item: HomeWidgetItem) -> some View {
        Button {
            onTap(item.route)
        } label: {
            VStack(alignment: .leading, spacing: StripMetrics.previewGap) {
                livePreview(item.kind)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(item.kind.displayName)
                            .font(HearthFont.rowTitle.font)
                            .foregroundStyle(HearthColor.ink(colorScheme))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right")
                            .font(HearthFont.footnote.font.weight(.semibold))
                            .foregroundStyle(HearthColor.mute(colorScheme))
                    }

                    Text(item.stateLine)
                        .font(HearthFont.subtitle.font)
                        .foregroundStyle(item.health.sortsFirst ? HearthColor.amber(colorScheme) : HearthColor.sub(colorScheme))
                        .lineLimit(1)
                }
                .padding(.horizontal, StripMetrics.textInset)
            }
            .padding(StripMetrics.cardPadding)
            .padding(.bottom, StripMetrics.textInset)
            .frame(width: HearthMetrics.miniCardW, alignment: .topLeading)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(
                RoundedRectangle(cornerRadius: HearthMetrics.miniCardRadius)
                    .fill(HearthColor.card(colorScheme))
            )
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.kind.displayName), \(item.stateLine)")
    }

    /// The widget itself, small: the same drawing the Card style page and the widget's own page use.
    private func livePreview(_ kind: HomeWidgetKind) -> some View {
        let data = previews[kind]
        let loading = kind == .thermostat ? thermostat == nil : data == nil
        return CardStylePreviewCard(kind: kind, data: data, thermostat: thermostat,
                                    style: CardStyleStore.effectiveStyle(for: kind))
            .redacted(reason: loading ? .placeholder : [])
            .clipShape(RoundedRectangle(cornerRadius: StripMetrics.previewRadius, style: .continuous))
            .accessibilityHidden(true)
    }

    // MARK: - Add Widget Card

    private var addWidgetCard: some View {
        Button {
            onTap(.addWidget)
        } label: {
            VStack(spacing: 8) {
                Spacer()

                Image(systemName: "plus")
                    .font(HearthFont.title3.font.weight(.medium))
                    .foregroundStyle(HearthColor.mute(colorScheme))

                Text("Add")
                    .font(HearthFont.rowTitle.font)
                    .foregroundStyle(HearthColor.sub(colorScheme))

                Spacer()
            }
            .padding(16)
            .frame(width: HearthMetrics.miniCardW, alignment: .topLeading)
            .frame(minHeight: StripMetrics.addMinHeight, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: HearthMetrics.miniCardRadius)
                    .fill(HearthColor.card(colorScheme))
            )
        }
        .buttonStyle(.plain)
    }
}

/// The mini card's insets: the picture nearly fills the card, the words sit under it.
private enum StripMetrics {
    static let cardPadding: CGFloat = 8
    static let textInset: CGFloat = 6
    static let previewGap: CGFloat = 8
    static let previewRadius: CGFloat = 14
    static let addMinHeight: CGFloat = 112
}

// MARK: - Preview

#Preview("Light Mode") {
    YourWidgetsStrip(
        items: [
            HomeWidgetItem(
                id: "car",
                kind: .car,
                stateLine: "Ready to go",
                health: .ok,
                route: .widget(.car)
            ),
            HomeWidgetItem(
                id: "alarm",
                kind: .alarm,
                stateLine: "Stale data from 2h ago",
                health: .stale,
                route: .widget(.alarm)
            ),
            HomeWidgetItem(
                id: "lights",
                kind: .lights,
                stateLine: "3 on",
                health: .ok,
                route: .widget(.lights)
            ),
            HomeWidgetItem(
                id: "chargePoint",
                kind: .chargePoint,
                stateLine: "Sign in to view status",
                health: .needsSignIn,
                route: .widget(.chargePoint)
            ),
        ],
        onTap: { _ in }
    )
    .frame(height: 200)
    .background(HearthColor.page(.light))
    .preferredColorScheme(.light)
}

#Preview("Dark Mode") {
    YourWidgetsStrip(
        items: [
            HomeWidgetItem(
                id: "car",
                kind: .car,
                stateLine: "Ready to go",
                health: .ok,
                route: .widget(.car)
            ),
            HomeWidgetItem(
                id: "alarm",
                kind: .alarm,
                stateLine: "Stale data from 2h ago",
                health: .stale,
                route: .widget(.alarm)
            ),
            HomeWidgetItem(
                id: "lights",
                kind: .lights,
                stateLine: "3 on",
                health: .ok,
                route: .widget(.lights)
            ),
            HomeWidgetItem(
                id: "chargePoint",
                kind: .chargePoint,
                stateLine: "Sign in to view status",
                health: .needsSignIn,
                route: .widget(.chargePoint)
            ),
        ],
        onTap: { _ in }
    )
    .frame(height: 200)
    .background(HearthColor.page(.dark))
    .preferredColorScheme(.dark)
}
