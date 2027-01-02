import SwiftUI
import HearthKit

/// The Alarm rail (the owner's layout B): the small state glyph at the top-left, the answer, its
/// detail lines set right on the rail's value edge, then, with house doors, a hairline and a
/// status-only table of the doors that have no row in the body ("Main · Shut", "Deck · Open 3m"
/// heavier and underlined). With no house doors it is the same rail without the table.
///
/// It always fits its height: the glyph, the answer and the rows step down together
/// (`AlarmHouseRailFit`), then the glyph goes; last, with no room for any table, the open doors
/// join the detail as one line ("Deck open"). Without a table the detail gives up lines last.
struct AlarmHouseRail: View {
    let icon: String
    let word: String
    let longWord: Bool
    let detail: String
    let detailAccessibilityLabel: String
    let detailEmphasized: Bool
    /// The detail's lines sit right, on the table's value edge.
    let detailTrailing: Bool
    /// The start of the first line drawn as the table's open value ("Deck" in "Deck · 8:36 AM").
    let detailHighlight: String?
    /// nil: no house doors, so no hairline and no table.
    let house: AlarmHouseTable?
    let fillARGB: UInt32
    let inkARGB: UInt32
    /// The strength of the ink in the detail lines and the door names.
    let detailOpacity: Double
    /// The card's own step (the front door's Lock / Unlock): its line in place of the detail,
    /// fitted whole on one line or two (progress transparency). Nil: the detail.
    var stepLine: WidgetLineForms? = nil
    /// A failed Arm or Disarm that must stand whole, with the door that set the alarm off: in place of the detail. The table goes first.
    var message: AlarmRailMessage? = nil
    @Environment(\.cardTextScale) private var textScale
    @Environment(\.widgetRailWidth) private var railWidth

    private var ink: Color { Color(argb: inkARGB) }
    private var detailLines: [String] {
        detail.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }
    private var detailAlignment: HorizontalAlignment { detailTrailing ? .trailing : .leading }

    var body: some View {
        ViewThatFits(in: .vertical) {
            ForEach(house == nil ? AlarmHouseRailFit.plainChoices : message == nil ? AlarmHouseRailFit.choices : AlarmHouseRailFit.messageChoices, id: \.self) {
                column($0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(BeaconRailBackground(fillARGB: fillARGB, fade: PanelMetrics.railFade))
    }

    private func column(_ fit: AlarmHouseRailFit) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let glyph = fit.glyphSize {
                Image(systemName: icon).font(.system(size: glyph, weight: .semibold)).foregroundStyle(ink)
                    .accessibilityHidden(true)
                if house == nil {
                    // Nothing below to push down: the state stays under the glyph.
                    Color.clear.frame(height: PanelMetrics.railGlyphGap)
                }
            }
            if house != nil {
                Spacer(minLength: fit.glyphSize == nil ? 0 : PanelMetrics.railGlyphGap)
            }
            Text(word)
                .font(.system(size: (longWord ? fit.longWordSize : fit.wordSize) * textScale, weight: .heavy))
                .tracking(PanelMetrics.railWordTracking)
                .foregroundStyle(ink)
                .lineLimit(fit.wordLines).minimumScaleFactor(PanelMetrics.railWordShrink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(wordAccessibilityLabel(fit))
            details(fit)
            if let house, fit.rowHeight != nil {
                Rectangle().fill(ink.opacity(PanelMetrics.railRuleOpacity)).frame(height: 1)
                    .padding(.vertical, Self.rulePadding)
                rows(fit, house: house)
            }
        }
        .padding(.horizontal, PanelMetrics.railHorizontalPadding)
        .padding(.vertical, fit.verticalPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// With no detail line drawn ("Entry delay" says only the answer, or no room is left),
    /// VoiceOver still reads the detail, with the answer.
    private func wordAccessibilityLabel(_ fit: AlarmHouseRailFit) -> String {
        let spoken = detailAccessibilityLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let shown = shownLines(fit)
        guard message == nil, shown.lines.isEmpty, shown.extra.isEmpty, !spoken.isEmpty, spoken != word else { return word }
        return word + ", " + spoken
    }

    private func shownLines(_ fit: AlarmHouseRailFit) -> (lines: [String], extra: [String]) {
        let lines = Array(detailLines.prefix(fit.detailLines))
        let extra = house.flatMap { fit.rowHeight == nil ? $0.openLine : nil }.map { [$0] }?
            .filter { !lines.contains($0) } ?? []
        return (lines, extra)
    }

    /// The detail's first lines; with no room for the table the open doors are said here instead.
    /// Beside a table each line keeps to one; without one a line may wrap into the lines left.
    @ViewBuilder private func details(_ fit: AlarmHouseRailFit) -> some View {
        if let stepLine {
            // Never dropped: with no room for a detail line the step keeps one line of its own.
            WidgetFormsText(forms: stepLine, width: max(0, railWidth - 2 * PanelMetrics.railHorizontalPadding),
                            pointSize: HearthFont.footnote.pointSize(scale: textScale), relativeTo: .footnote,
                            wrapLines: fit.detailLines >= Self.stepLines ? Self.stepLines : 1,
                            alignment: detailTrailing ? .trailing : .leading)
                .foregroundStyle(ink.opacity(detailOpacity))
                .frame(maxWidth: .infinity, alignment: Alignment(horizontal: detailAlignment, vertical: .center))
                .padding(.top, PanelMetrics.railDetailGap)
        } else if let message {
            let showsOthers = house != nil && fit.rowHeight == nil
            let others = showsOthers ? message.othersSpoken ?? message.others : nil
            AlarmRailMessageLines(message: message, showsOthers: showsOthers, alignment: detailAlignment, ink: ink, opacity: detailOpacity,
                                  accessibilityLabel: [detailAccessibilityLabel, others].compactMap { $0 }.joined(separator: ", "))
        } else {
            plainDetails(fit)
        }
    }

    /// A step's line may take two lines of the rail while it runs (roadmap "Alarm progress copy").
    private static let stepLines = 2

    @ViewBuilder private func plainDetails(_ fit: AlarmHouseRailFit) -> some View {
        let (lines, extra) = shownLines(fit)
        let shown = lines + extra
        if !shown.isEmpty {
            VStack(alignment: detailAlignment, spacing: 0) {
                ForEach(Array(shown.enumerated()), id: \.offset) { index, line in
                    BeaconRailDetailLine(line: line, wrapLines: wrapLines(line, fit: fit, shown: shown.count),
                                         ink: ink, emphasized: detailEmphasized, shrinksBeforeWrapping: true,
                                         alignment: detailTrailing ? .trailing : .leading,
                                         highlight: index == 0 ? detailHighlight : nil,
                                         opacity: detailOpacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: Alignment(horizontal: detailAlignment, vertical: .center))
            .padding(.top, PanelMetrics.railDetailGap)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(([detailAccessibilityLabel] + extra.map { house?.openSpoken ?? $0 }).joined(separator: ", "))
        }
    }

    /// Beside a table a line keeps to one, except "1 open, 1 was open" where it stands in for the table: two facts, two lines.
    private func wrapLines(_ line: String, fit: AlarmHouseRailFit, shown: Int) -> Int {
        guard house != nil else { return fit.detailLines - shown + 1 }
        return fit.rowHeight == nil && line == house?.openLine && house?.openSpoken != nil ? 2 : 1
    }

    /// Every row in one type: the fit's, or a smaller one where a name and its state would not
    /// both fit the rail's width ("Garage  Open 3m" in a narrow card), so no name is cut alone.
    private func rows(_ fit: AlarmHouseRailFit, house: AlarmHouseTable) -> some View {
        ViewThatFits(in: .horizontal) {
            ForEach(fit.rowType.andSmaller, id: \.self) { type in
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(house.rows.enumerated()), id: \.offset) { _, row in
                        AlarmHouseRowView(row: row, ink: ink, detailOpacity: detailOpacity, font: type.font,
                                          height: fit.rowHeight ?? 0)
                    }
                }
            }
        }
    }

    private static let rulePadding: CGFloat = 4
}

/// One door of the table: its name in the rail's quieter ink, its state in bold at the right.
/// An open door's state is heavier and underlined. A last-known state says so ("Was shut") and is one
/// step lighter; an open one keeps the full ink and its line, so it never looks less than a shut door.
private struct AlarmHouseRowView: View {
    let row: AlarmHouseRow
    let ink: Color
    let detailOpacity: Double
    let font: HearthFont
    let height: CGFloat
    @Environment(\.cardTextScale) private var textScale

    var body: some View {
        HStack(spacing: PanelMetrics.railRowGap) {
            Text(row.name).font(font.font(scale: textScale))
                .foregroundStyle(ink.opacity(detailOpacity))
                .lineLimit(1).minimumScaleFactor(Self.shrink)
            Spacer(minLength: 0)
            Text(row.value).font(font.font(scale: textScale).weight(valueWeight))
                .underline(row.open)
                .foregroundStyle(row.old && !row.open ? ink.opacity(detailOpacity) : ink)
                .lineLimit(1).minimumScaleFactor(Self.shrink)
                .layoutPriority(1)
        }
        .frame(height: height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.spoken)
    }

    private var valueWeight: Font.Weight {
        if row.open { return row.old ? .bold : .heavy }
        return row.old ? .regular : .bold
    }

    private static let shrink: CGFloat = 0.8
}

/// The sizes the Alarm rail tries, largest first. The first is the approved picture's; each
/// next one is smaller; the last of `choices` has no table. `plainChoices` are the same steps
/// for a rail with no house doors, then fewer detail lines.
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

    /// No table: the table's steps without it, then the detail gives up lines.
    static let plainChoices: [AlarmHouseRailFit] = choices.dropLast().map(\.withoutTable)
        + [1, 0].map { choices[choices.count - 2].withoutTable.keeping(detailLines: $0) }

    /// With a message, which never goes: after the table, whose open doors get a line of their own then, the glyph goes too.
    static let messageChoices: [AlarmHouseRailFit] = choices + choices.dropLast().suffix(1).map(\.withoutTable)

    private var withoutTable: AlarmHouseRailFit { with(detailLines: detailLines, rowHeight: nil) }
    private func keeping(detailLines lines: Int) -> AlarmHouseRailFit { with(detailLines: lines, rowHeight: rowHeight) }
    private func with(detailLines lines: Int, rowHeight height: CGFloat?) -> AlarmHouseRailFit {
        AlarmHouseRailFit(glyphSize: glyphSize, wordSize: wordSize, longWordSize: longWordSize, wordLines: wordLines,
                          detailLines: lines, rowType: rowType, rowHeight: height, verticalPadding: verticalPadding)
    }
}
