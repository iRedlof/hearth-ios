import SwiftUI
import HearthKit

/// The line under the header when the items below are last known: why the read failed, and when
/// the last good one was ("Can't reach Home Assistant · last checked 8:00 AM"), in amber: a real
/// fault the person should notice.
struct BeaconPanelNotice: View {
    let message: String
    let ink: Color
    @Environment(\.cardTextScale) private var textScale

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: "clock").font(HearthFont.caption.font)
            Text(message).font(HearthFont.caption.font(scale: textScale))
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(ink)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(message)
    }
}
