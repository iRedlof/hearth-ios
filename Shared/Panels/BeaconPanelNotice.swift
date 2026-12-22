import SwiftUI
import HearthKit

/// The line under the header when the items below are last known: why the read failed, and when
/// the last good one was ("Can't reach Home Assistant · last checked 8:00 AM"), in amber: a real
/// fault the person should notice.
struct BeaconPanelNotice: View {
    let message: String
    let ink: Color
    /// A footer's notice at a smaller type step, on its measured lines (F-106b).
    var scale: CGFloat = 1
    var lines = 2
    /// QA-154: the lines as measured (`BeaconPanelNotice.fit`), drawn as broken. Nil: `message`
    /// on at most `lines` lines.
    var planned: [String]? = nil
    @Environment(\.cardTextScale) private var textScale
    @Environment(\.dynamicTypeSize) private var dynamicType

    /// The clock glyph and its gap before the text, as measured for a footer's height (F-106b): the
    /// SF Symbol at the caption's size is a little wider than its point size; the measure errs wide.
    static let spacing: CGFloat = 5
    static func leading(measure: PanelTextMeasurer, scale: CGFloat = 1) -> CGFloat {
        (measure.pointSize(.caption, scale: scale) * 1.2).rounded(.up) + spacing
    }

    var body: some View {
        let shown = planned ?? [message]
        let measure = PanelTextMeasurer(textScale: textScale, dynamicType: dynamicType)
        HStack(alignment: .firstTextBaseline, spacing: Self.spacing) {
            // The glyph steps down with the text: the line is as tall as measured (F-106b, AX5).
            Image(systemName: Self.glyph).font(HearthFont.caption.font(scale: textScale * scale))
            Text(verbatim: shown.joined(separator: "\n")).font(HearthFont.caption.font(scale: textScale * scale))
                .lineLimit(planned?.count ?? lines).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(ink)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(message)
        // The glyph as drawn, its gap and the widest line: the notice's drawn width when whole.
        .drawnFit(need: measure.symbolSize(Self.glyph, token: .caption, weight: .regular, scale: scale).width
                    + Self.spacing + (shown.map { measure.naturalWidth($0, token: .caption, weight: .regular, scale: scale) }.max() ?? 0),
                  drawn: shown)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    static let glyph = "clock"

    /// QA-154: the notice as it fits `width` (the body's), measured as drawn: the full form on at
    /// most two lines while the body still fits (`fits(step, lines)`), then the short form on one,
    /// smaller in steps. Nil: not even that fits; nothing is drawn cut.
    static func fit(_ message: String, width: CGFloat, measure: PanelTextMeasurer,
                    fits: (_ step: Int, _ lines: Int) -> Bool) -> PanelNoticeFit? {
        let steps = PanelNoticeStep.all
        return panelNoticeFit(message, room: { width - leading(measure: measure, scale: steps[$0].scale) },
                              measure: { measure.width($0, token: .caption, weight: .regular, scale: $1) }, fits: fits)
    }

    /// A planned notice's height: its lines at its step.
    static func height(_ fit: PanelNoticeFit, measure: PanelTextMeasurer) -> CGFloat {
        CGFloat(fit.lines.count) * measure.lineHeight(token: .caption, weight: .regular, scale: PanelNoticeStep.all[fit.step].scale)
    }
}

extension BeaconPanelNotice {
    /// The notice drawn as `fit` planned it.
    init(message: String, ink: Color, fit: PanelNoticeFit) {
        self.init(message: message, ink: ink, scale: PanelNoticeStep.all[fit.step].scale, lines: fit.lines.count,
                  planned: fit.lines)
    }
}
