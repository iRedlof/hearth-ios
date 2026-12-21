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
    @Environment(\.cardTextScale) private var textScale

    /// The clock glyph and its gap before the text, as measured for a footer's height (F-106b): the
    /// SF Symbol at the caption's size is a little wider than its point size; the measure errs wide.
    static let spacing: CGFloat = 5
    static func leading(measure: PanelTextMeasurer) -> CGFloat {
        (measure.pointSize(.caption) * 1.2).rounded(.up) + spacing
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Self.spacing) {
            Image(systemName: "clock").font(HearthFont.caption.font)
            Text(message).font(HearthFont.caption.font(scale: textScale * scale))
                .lineLimit(lines).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(ink)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(message)
    }
}
