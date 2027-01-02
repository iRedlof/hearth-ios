import SwiftUI
import HearthKit

/// The line under the header when the items below are last known: why the read failed, and when
/// the last good one was ("Can't reach Home Assistant · last checked 8:00 AM"), in amber: a real
/// fault the person should notice.
struct BeaconPanelNotice: View {
    let message: String
    let ink: Color
    /// How much smaller than the card's text a card without room draws it.
    var scale: CGFloat = 1
    /// The whole line for VoiceOver where `message` is shorter.
    var spoken: String? = nil
    @Environment(\.cardTextScale) private var textScale

    private nonisolated static let glyph = "clock", spacing: CGFloat = 5

    /// What stands before the message.
    nonisolated static func glyphWidth(_ measurer: PanelTextMeasurer) -> CGFloat {
        measurer.symbolWidth(glyph, token: .caption, weight: .regular) + spacing
    }
    nonisolated static func height(lines: Int, _ measurer: PanelTextMeasurer, scale: CGFloat) -> CGFloat {
        CGFloat(lines) * max(measurer.lineHeight(token: .caption, weight: .regular, scale: scale),
                             measurer.lineHeight(token: .caption, weight: .regular, scale: measurer.textScale == 0 ? 1 : 1 / measurer.textScale))
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Self.spacing) {
            Image(systemName: Self.glyph).font(HearthFont.caption.font)
            Text(message).font(HearthFont.caption.font(scale: textScale * scale))
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(ink)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken ?? message)
    }
}
