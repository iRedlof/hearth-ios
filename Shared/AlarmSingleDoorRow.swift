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
    let detailKind: AlarmDoorRowDetail
    let ink: Color
    let fill: Color
    let textScale: CGFloat
    let accessibilityText: String
    /// The trailing key, narrow or not.
    @ViewBuilder let key: (_ narrow: Bool) -> Key

    private typealias Metrics = AlarmSingleDoorRowMetrics

    private var fits: [AlarmDoorRowFit] { alarmDoorRowFits(detail: detailKind) }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(fits, id: \.self) { fit in
                if fit.detailWrapped {
                    // Two lines only where the row is tall enough for them, else none.
                    ViewThatFits(in: .vertical) {
                        content(fit)
                        content(AlarmDoorRowFit(showsDetail: false, narrowKey: fit.narrowKey, nameScale: fit.nameScale))
                    }
                } else {
                    content(fit)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(fill, in: RoundedRectangle(cornerRadius: PanelMetrics.tileRadius))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityText)
    }

    private func content(_ fit: AlarmDoorRowFit) -> some View {
        HStack(spacing: Metrics.spacing) {
            if fit.showsGlyph {
                // The glyph in the name's own ink, so the two read as one.
                Image(systemName: icon)
                    .font(HearthFont.cardHeading.font).foregroundStyle(ink)
                    .frame(width: Metrics.iconWidth)
            }
            VStack(alignment: .leading, spacing: fit.detailWrapped || fit.nameWrapped ? 0 : Metrics.lineSpacing) {
                nameLines(fit)
                // Green when locked, red when unlocked; "since …" on its own line under it.
                Text(status)
                    .font(HearthFont.footnote.font(scale: textScale).weight(.semibold))
                    .foregroundStyle(statusColor).lineLimit(1).minimumScaleFactor(lastResortShrink(fit))
                if fit.showsDetail, let detail { detailLines(detail, fit: fit) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            key(fit.narrowKey)
        }
        .padding(.horizontal, Metrics.padding)
        // Four lines of text take some of the row's padding, as in the approved two-line picture.
        .padding(.vertical, fit.detailWrapped || fit.nameWrapped ? Metrics.wrappedVerticalPadding : Metrics.padding)
    }

    /// The name on one line, or a long one on two split at a word, each its own line so the
    /// row's choice of layout measures both.
    @ViewBuilder private func nameLines(_ fit: AlarmDoorRowFit) -> some View {
        if fit.nameWrapped, let (first, second) = alarmWrapAtWord(name) {
            VStack(alignment: .leading, spacing: 0) {
                nameText(first, fit: fit)
                nameText(second, fit: fit)
            }
            .accessibilityElement(children: .combine)
        } else {
            nameText(name, fit: fit)
        }
    }

    private func nameText(_ line: String, fit: AlarmDoorRowFit) -> some View {
        Text(line)
            .font(HearthFont.groupLabel.font(scale: textScale * fit.nameScale).weight(.semibold))
            .foregroundStyle(ink).lineLimit(1).minimumScaleFactor(lastResortShrink(fit))
    }

    /// The third line ("since …", or a missing door's "Pick another in Settings"), only drawn
    /// where it fits whole: on one line, or the fix on two split at a word ("Pick another" /
    /// "in Settings"), each its own line so the row's choice of layout measures both.
    @ViewBuilder private func detailLines(_ line: String, fit: AlarmDoorRowFit) -> some View {
        if fit.detailWrapped, let (first, second) = alarmWrapAtWord(line) {
            VStack(alignment: .leading, spacing: 0) {
                detailText(first, scale: fit.detailScale)
                detailText(second, scale: fit.detailScale)
            }
            .accessibilityElement(children: .combine)
        } else {
            detailText(line, scale: fit.detailScale)
        }
    }

    private func detailText(_ line: String, scale: Double) -> some View {
        Text(line)
            .font(HearthFont.caption.font(scale: textScale * scale))
            .foregroundStyle(ink.opacity(PanelMetrics.secondaryOpacity))
            .lineLimit(1)
    }

    /// Only the last layout may shrink its text further, at a text size where nothing else fits.
    private func lastResortShrink(_ fit: AlarmDoorRowFit) -> CGFloat {
        fit == fits.last ? Metrics.lastResortScale : 1
    }
}

/// The single door row's fixed parts (a generic view can't hold static stored properties).
private enum AlarmSingleDoorRowMetrics {
    static let padding: CGFloat = 9
    static let wrappedVerticalPadding: CGFloat = 6
    static let lineSpacing: CGFloat = 1
    static let spacing: CGFloat = 8
    static let iconWidth: CGFloat = 20
    static let lastResortScale: CGFloat = 0.8
}
