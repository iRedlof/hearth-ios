import SwiftUI
import HearthKit

/// One line of text that is cut, when it must be, with the card's tight "…" (`TightEllipsis`)
/// instead of the font's wide one: a text that does not fit loses characters from its end until
/// it does. SwiftUI's own truncation draws Roboto Flex's "…" as three spaced stops.
///
/// The cut is measured in code for the width the line is given (`panelFittedText` with
/// `PanelTextMeasurer`), then drawn as one text. It used to offer `ViewThatFits` every shorter
/// candidate; across a widget's rows and layouts that fan-out cost the extension tens of
/// megabytes (TestFlight 80), so it must not come back (`WidgetTextBudgetTests`).
struct TightTruncatedText: View {
    let text: String
    let token: HearthFont
    var weight: Font.Weight = .regular
    @Environment(\.cardTextScale) private var textScale
    @Environment(\.dynamicTypeSize) private var dynamicType

    private var font: Font { token.font(scale: textScale).weight(weight) }
    private var pointSize: CGFloat { token.pointSize(scale: textScale) }

    var body: some View {
        // One line's height, as wide as the line is given; the fitted text is drawn over it.
        Text(verbatim: "X").font(font).lineLimit(1).hidden()
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .leading) {
                GeometryReader { geometry in
                    let measure = PanelTextMeasurer(textScale: textScale, dynamicType: dynamicType)
                    let fitted = panelFittedText(text, width: geometry.size.width, lines: 1) {
                        measure.width($0, token: token, weight: weight)
                    }
                    TightEllipsis.text(fitted, pointSize: pointSize).font(font).lineLimit(1)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
    }
}
