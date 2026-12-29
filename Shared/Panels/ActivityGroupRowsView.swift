import SwiftUI
import HearthKit

/// The Activity widget's rows, one per device: its glyph, its whole name and what happened, beside
/// the name when both fit on one line, else under it. Only whole rows are shown; the rest is a
/// count. The text is fitted once in code, as every card's is (TestFlight 80).
struct ActivityGroupRowsView: View {
    let rows: [ActivityGroupRow]
    let look: BeaconLook
    @Environment(\.cardTextScale) private var textScale
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.panelSize) private var panelSize

    private var ink: Color { Color(argb: look.ink) }
    private var growth: CGFloat { panelSize.growth }

    var body: some View {
        GeometryReader { geometry in
            let measure = PanelTextMeasurer(textScale: textScale, dynamicType: dynamicType)
            let width = geometry.size.width
            ViewThatFits(in: .vertical) {
                ForEach(panelSize.rowChoices, id: \.self) { limit in
                    list(panelRowPage(rows, limit: limit), width: width, measure: measure)
                }
                // Two devices with long names on the smallest card: one whole row and "+1 more".
                list(panelPage(rows, limit: 1), width: width, measure: measure)
                // The largest text under a notice: only the last event, so the count keeps its line.
                list(panelPage(rows, limit: 1), width: width, measure: measure, barest: true)
            }
        }
    }

    private func list(_ page: PanelPage<ActivityGroupRow>, width: CGFloat, measure: PanelTextMeasurer,
                      barest: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: PanelMetrics.activityRowSpacing * growth) {
            ForEach(page.shown) { row($0, width: width, measure: measure, barest: barest) }
            more(activityMoreLabels(page, all: rows), width: width, measure: measure)
        }
    }

    /// The most complete count that fits; the plainest one gets smaller before it is cut.
    @ViewBuilder private func more(_ labels: [String], width: CGFloat, measure: PanelTextMeasurer) -> some View {
        if let label = labels.first(where: { eventWidth($0, measure) <= width }) ?? labels.last {
            BeaconPanelMore(label: label, opensSettings: false, ink: ink)
                .minimumScaleFactor(PanelMetrics.activityMoreShrink)
                .accessibilityLabel(labels.first ?? label)
        }
    }

    private func row(_ row: ActivityGroupRow, width: CGFloat, measure: PanelTextMeasurer, barest: Bool) -> some View {
        let gap = PanelMetrics.activityGlyphGap * growth, glyph = PanelMetrics.activityGlyphWidth * growth
        let textWidth = width - glyph - gap
        let beside = textWidth - measure.name(row.name) - PanelMetrics.activityEventGap * growth
        let besideLine = row.lines.first { eventWidth($0, measure) <= beside }
        return HStack(alignment: .firstTextBaseline, spacing: gap) {
            Image(systemName: row.icon).font(HearthFont.footnote.font(scale: textScale))
                .foregroundStyle(eventInk(row)).frame(width: glyph)
            if let besideLine {
                name(row.name)
                Spacer(minLength: 0)
                event(besideLine, row: row)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    name(panelFittedText(row.name, width: textWidth, lines: barest ? 1 : PanelMetrics.activityTextLines,
                                         measure: measure.name))
                    event(barest ? row.shortest
                            : activityEventLine(row, width: textWidth, lines: PanelMetrics.activityTextLines,
                                                measure: { eventWidth($0, measure) }), row: row)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.name), \(row.lines.first ?? row.shortest)")
    }

    private func eventWidth(_ text: String, _ measure: PanelTextMeasurer) -> CGFloat {
        measure.width(text, token: .caption, weight: .regular)
    }

    private func eventInk(_ row: ActivityGroupRow) -> Color {
        row.urgent ? Color(argb: look.alert) : ink.opacity(PanelMetrics.secondaryOpacity)
    }

    private func name(_ text: String) -> some View {
        TightEllipsis.text(text, pointSize: HearthFont.footnote.pointSize(scale: textScale))
            .font(HearthFont.footnote.font(scale: textScale).weight(.bold)).foregroundStyle(ink)
            .lineLimit(PanelMetrics.activityTextLines).fixedSize(horizontal: false, vertical: true)
    }

    private func event(_ text: String, row: ActivityGroupRow) -> some View {
        Text(text).font(HearthFont.caption.font(scale: textScale)).foregroundStyle(eventInk(row))
            .lineLimit(PanelMetrics.activityTextLines).fixedSize(horizontal: false, vertical: true)
    }
}
