import SwiftUI
import HearthKit

/// The Alarm card's single front-door row (no garage): the door glyph, then name / state / "since …"
/// with the key on the right. It never cuts the name or the state with "…": the layouts of
/// `alarmDoorRowFits` are tried in turn and the first that fits the row's width is drawn, so
/// the third line ("since …", or a missing door's fix) gives way first (smaller, then dropped), then the key narrows, then the name steps down.
struct AlarmSingleDoorRow<Key: View>: View {
    let icon: String
    let name: String
    let status: String
    let statusColor: Color
    /// "since 8:36 AM", "Last known · 9:41 AM", or the way to fix a missing door.
    let detail: String?
    let ink: Color
    let fill: Color
    let textScale: CGFloat
    let accessibilityText: String
    /// The trailing key, narrow or not.
    @ViewBuilder let key: (_ narrow: Bool) -> Key

    private typealias Metrics = AlarmSingleDoorRowMetrics

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(alarmDoorRowFits(detailDroppable: detail != nil), id: \.self) { fit in
                content(fit)
            }
        }
        .padding(Metrics.padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(fill, in: RoundedRectangle(cornerRadius: PanelMetrics.tileRadius))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityText)
    }

    private func content(_ fit: AlarmDoorRowFit) -> some View {
        HStack(spacing: Metrics.spacing) {
            // The glyph in the name's own ink, so the two read as one.
            Image(systemName: icon)
                .font(HearthFont.cardHeading.font).foregroundStyle(ink)
                .frame(width: Metrics.iconWidth)
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                    .font(HearthFont.groupLabel.font(scale: textScale * fit.nameScale).weight(.semibold))
                    .foregroundStyle(ink).lineLimit(1).minimumScaleFactor(lastResortShrink(fit))
                // Green when locked, red when unlocked; "since …" on its own line under it.
                Text(status)
                    .font(HearthFont.footnote.font(scale: textScale).weight(.semibold))
                    .foregroundStyle(statusColor).lineLimit(1).minimumScaleFactor(lastResortShrink(fit))
                if fit.showsDetail, let detail { detailLine(detail, scale: fit.detailScale) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            key(fit.narrowKey)
        }
    }

    /// The third line ("since …", or a missing door's "Pick another in Settings") is one line,
    /// only drawn where it fits whole.
    private func detailLine(_ line: String, scale: Double) -> some View {
        Text(line)
            .font(HearthFont.caption.font(scale: textScale * scale))
            .foregroundStyle(ink.opacity(PanelMetrics.secondaryOpacity))
            .lineLimit(1)
    }

    /// Only the smallest layout may shrink its text further, at a text size where nothing else fits.
    private func lastResortShrink(_ fit: AlarmDoorRowFit) -> CGFloat {
        fit.nameScale == AlarmDoorRowFitMetrics.nameScales.last ? Metrics.lastResortScale : 1
    }
}

/// The single door row's fixed parts (a generic view can't hold static stored properties).
private enum AlarmSingleDoorRowMetrics {
    static let padding: CGFloat = 9
    static let spacing: CGFloat = 8
    static let iconWidth: CGFloat = 20
    static let lastResortScale: CGFloat = 0.8
}
