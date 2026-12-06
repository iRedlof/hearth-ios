import SwiftUI
import HearthKit

/// One battery: its name, and its level in the colour of its state (amber low, red nearly empty).
struct BatteryPanelRowView: View {
    let row: BatteryPanelRow
    let look: BeaconLook
    @Environment(\.cardTextScale) private var textScale

    private var ink: Color { Color(argb: look.ink) }
    private var readingColor: Color {
        switch row.tone {
        case .normal: ink
        case .low: Color(argb: look.heat)
        case .empty: Color(argb: look.alert)
        case .unavailable: ink.opacity(PanelMetrics.secondaryOpacity)
        }
    }

    /// A level is bold; "Unavailable" is a quieter, smaller word, which leaves the name its room.
    private var readingFont: Font {
        row.tone == .unavailable
            ? HearthFont.caption.font(scale: textScale)
            : HearthFont.groupLabel.font(scale: textScale).weight(.bold)
    }

    var body: some View {
        HStack(spacing: PanelMetrics.rowColumnGap) {
            HStack(spacing: 0) {
                // A tie-breaker ("Fixture battery 1 · ") stays whole; the name gives way first.
                if let prefix = tileRowPrefix(row.tieBreaker) {
                    Text(prefix).font(HearthFont.groupLabel.font(scale: textScale))
                        .foregroundStyle(ink.opacity(PanelMetrics.secondaryOpacity)).lineLimit(1).fixedSize()
                }
                TightTruncatedText(text: row.name, token: .groupLabel, weight: row.emphasised ? .semibold : .medium)
                    .foregroundStyle(ink)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(row.reading).font(readingFont)
                .foregroundStyle(readingColor).lineLimit(1).fixedSize()
        }
        .padding(.vertical, PanelMetrics.rowVerticalPadding)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([row.tieBreaker, row.name, row.reading].compactMap { $0 }.joined(separator: ", "))
    }
}
