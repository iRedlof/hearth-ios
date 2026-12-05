import SwiftUI
import HearthKit

/// One earlier event: its time, its glyph, the device, and what happened in its own trailing
/// column. Every row is the same size: a long name is cut with "…", never shrunk, and the verb
/// always shows. Who did it is a grey second line when the row is given room for it.
struct ActivityPanelRowView: View {
    let row: ActivityPanelRow
    let ink: Color
    /// The attribution line is drawn ("by Ring Armed & Home routine").
    var showsAttribution = false
    @Environment(\.cardTextScale) private var textScale

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: PanelMetrics.activityColumnGap) {
            Text(row.time).font(HearthFont.caption.font(scale: textScale).weight(.medium))
                .foregroundStyle(ink.opacity(PanelMetrics.secondaryOpacity))
                .lineLimit(PanelMetrics.activityTextLines)
                .frame(width: PanelMetrics.activityTimeWidth * textScale, alignment: .leading)
            Image(systemName: row.icon).font(HearthFont.footnote.font)
                .foregroundStyle(ink.opacity(PanelMetrics.secondaryOpacity))
                .frame(width: PanelMetrics.activityGlyphWidth)
            VStack(alignment: .leading, spacing: 0) {
                TightTruncatedText(text: row.name, token: .footnote, weight: .medium).foregroundStyle(ink)
                if showsAttribution, let by = row.by {
                    TightTruncatedText(text: by, token: .caption)
                        .foregroundStyle(ink.opacity(PanelMetrics.secondaryOpacity))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !row.verb.isEmpty {
                Text(row.verb).font(HearthFont.footnote.font(scale: textScale))
                    .foregroundStyle(ink).lineLimit(1).fixedSize()
            }
        }
        .padding(.vertical, PanelMetrics.rowVerticalPadding)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.time), \(row.text)\(showsAttribution ? row.by.map { ", \($0)" } ?? "" : "")")
    }
}
