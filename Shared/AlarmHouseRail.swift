import SwiftUI
import HearthKit

/// The Alarm rail with the house's doors (the owner's layout B): the small state glyph at the
/// top-left, the answer, its detail line, a hairline, then a status-only table of the doors that
/// have no row in the body ("Main · Shut", "Deck · Open 3m" heavier and underlined).
///
/// It always fits its height: the glyph, the answer and the rows step down together
/// (`AlarmHouseRailFit`), then the glyph goes; last, with no room for any table, the open doors
/// join the detail as one line ("Deck open").
struct AlarmHouseRail: View {
    let icon: String
    let word: String
    let longWord: Bool
    let detail: String
    let detailAccessibilityLabel: String
    let detailEmphasized: Bool
    /// The plain time line ("at 8:36 AM") sits right, on the table's value edge.
    let detailTrailing: Bool
    let house: AlarmHouseTable
    let fillARGB: UInt32
    let inkARGB: UInt32
    @Environment(\.cardTextScale) private var textScale

    private var ink: Color { Color(argb: inkARGB) }
    private var detailLines: [String] {
        detail.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }

    var body: some View {
        ViewThatFits(in: .vertical) {
            ForEach(AlarmHouseRailFit.choices, id: \.self) { column($0) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(BeaconRailBackground(fillARGB: fillARGB, fade: PanelMetrics.railFade))
    }

    private func column(_ fit: AlarmHouseRailFit) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let glyph = fit.glyphSize {
                Image(systemName: icon).font(.system(size: glyph, weight: .semibold)).foregroundStyle(ink)
                    .accessibilityHidden(true)
            }
            Spacer(minLength: fit.glyphSize == nil ? 0 : PanelMetrics.railGlyphGap)
            Text(word)
                .font(.system(size: (longWord ? fit.longWordSize : fit.wordSize) * textScale, weight: .heavy))
                .tracking(PanelMetrics.railWordTracking)
                .foregroundStyle(ink)
                .lineLimit(fit.wordLines).minimumScaleFactor(PanelMetrics.railWordShrink)
                .fixedSize(horizontal: false, vertical: true)
            details(fit)
            if fit.rowHeight != nil {
                Rectangle().fill(ink.opacity(PanelMetrics.railRuleOpacity)).frame(height: 1)
                    .padding(.vertical, Self.rulePadding)
                rows(fit)
            }
        }
        .padding(.horizontal, PanelMetrics.railHorizontalPadding)
        .padding(.vertical, fit.verticalPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The detail's first lines; with no room for the table the open doors are said here instead.
    @ViewBuilder private func details(_ fit: AlarmHouseRailFit) -> some View {
        let lines = Array(detailLines.prefix(fit.detailLines))
        let extra = fit.rowHeight == nil ? house.openLine.map { [$0] }?.filter { !lines.contains($0) } ?? [] : []
        let shown = lines + extra
        if !shown.isEmpty {
            VStack(alignment: detailTrailing ? .trailing : .leading, spacing: 0) {
                ForEach(Array(shown.enumerated()), id: \.offset) { _, line in
                    BeaconRailDetailLine(line: line, wrapLines: 1, ink: ink, emphasized: detailEmphasized,
                                         shrinksBeforeWrapping: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: detailTrailing ? .trailing : .leading)
            .padding(.top, PanelMetrics.railDetailGap)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(([detailAccessibilityLabel] + extra).joined(separator: ", "))
        }
    }

    /// Every row in one type: the fit's, or a smaller one where a name and its state would not
    /// both fit the rail's width ("Garage  Open 3m" in a narrow card), so no name is cut alone.
    private func rows(_ fit: AlarmHouseRailFit) -> some View {
        ViewThatFits(in: .horizontal) {
            ForEach(fit.rowType.andSmaller, id: \.self) { type in
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(house.rows.enumerated()), id: \.offset) { _, row in
                        AlarmHouseRowView(row: row, dimmed: house.stale, ink: ink, font: type.font,
                                          height: fit.rowHeight ?? 0)
                    }
                }
            }
        }
    }

    private static let rulePadding: CGFloat = 4
}

/// One door of the table: its name in the rail's quieter ink, its state in bold at the right.
/// An open door's state is heavier and underlined; last-known rows dim with their names.
private struct AlarmHouseRowView: View {
    let row: AlarmHouseRow
    let dimmed: Bool
    let ink: Color
    let font: HearthFont
    let height: CGFloat
    @Environment(\.cardTextScale) private var textScale

    var body: some View {
        HStack(spacing: PanelMetrics.railRowGap) {
            Text(row.name).font(font.font(scale: textScale))
                .foregroundStyle(ink.opacity(PanelMetrics.railDetailOpacity))
                .lineLimit(1).minimumScaleFactor(Self.shrink)
            Spacer(minLength: 0)
            Text(row.value).font(font.font(scale: textScale).weight(row.open ? .heavy : .bold))
                .underline(row.open)
                .foregroundStyle(dimmed ? ink.opacity(PanelMetrics.railDetailOpacity) : ink)
                .lineLimit(1).minimumScaleFactor(Self.shrink)
                .layoutPriority(1)
        }
        .frame(height: height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.spoken + (dimmed ? ", last known" : ""))
    }

    private static let shrink: CGFloat = 0.8
}

/// The sizes the house rail tries, largest first. The first is the approved picture's; each
/// next one is smaller; the last has no table.
struct AlarmHouseRailFit: Hashable, Sendable {
    /// nil: no glyph.
    let glyphSize: CGFloat?
    let wordSize: CGFloat
    let longWordSize: CGFloat
    let wordLines: Int
    let detailLines: Int
    let rowType: RowType
    /// nil: no table (the open doors join the detail).
    let rowHeight: CGFloat?
    let verticalPadding: CGFloat

    /// The rows' type, one of the card's own text tokens.
    enum RowType: Sendable, Hashable {
        case callout, footnote, caption
        /// This type, then the smaller ones.
        var andSmaller: [RowType] {
            let all: [RowType] = [.callout, .footnote, .caption]
            return Array(all.drop { $0 != self })
        }
        var font: HearthFont {
            switch self {
            case .callout: .callout
            case .footnote: .footnote
            case .caption: .caption
            }
        }
    }

    static let choices: [AlarmHouseRailFit] = [
        AlarmHouseRailFit(glyphSize: 22, wordSize: 25, longWordSize: 20, wordLines: 2, detailLines: 2,
                          rowType: .callout, rowHeight: 18, verticalPadding: PanelMetrics.railVerticalPadding),
        AlarmHouseRailFit(glyphSize: 18, wordSize: 21, longWordSize: 17, wordLines: 2, detailLines: 2,
                          rowType: .footnote, rowHeight: 16, verticalPadding: PanelMetrics.railVerticalPadding),
        AlarmHouseRailFit(glyphSize: 15, wordSize: 18, longWordSize: 15, wordLines: 1, detailLines: 2,
                          rowType: .caption, rowHeight: 14, verticalPadding: PanelMetrics.railVerticalPadding),
        AlarmHouseRailFit(glyphSize: 15, wordSize: 16, longWordSize: 14, wordLines: 1, detailLines: 2,
                          rowType: .caption, rowHeight: 13, verticalPadding: PanelMetrics.railCompactVerticalPadding),
        AlarmHouseRailFit(glyphSize: nil, wordSize: 16, longWordSize: 14, wordLines: 1, detailLines: 2,
                          rowType: .caption, rowHeight: 13, verticalPadding: PanelMetrics.railCompactVerticalPadding),
        AlarmHouseRailFit(glyphSize: 15, wordSize: 16, longWordSize: 14, wordLines: 1, detailLines: 2,
                          rowType: .caption, rowHeight: nil, verticalPadding: PanelMetrics.railCompactVerticalPadding),
    ]
}
