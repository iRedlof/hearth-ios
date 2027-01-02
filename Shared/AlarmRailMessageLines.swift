import SwiftUI
import HearthKit

/// A failed Arm or Disarm on the Alarm rail (`AlarmRailMessage`): its words whole on one row or two, then the door that set the alarm
/// off, then, where the door table has no room, the other open doors. The time after the door's name gives way before the name does.
/// Nothing here is drawn smaller than `alarmRailLeastSize`.
struct AlarmRailMessageLines: View {
    let message: AlarmRailMessage
    /// No table below: the other open doors are said here.
    let showsOthers: Bool
    let alignment: HorizontalAlignment
    let ink: Color
    let opacity: Double
    let accessibilityLabel: String
    @Environment(\.cardTextScale) private var textScale
    /// The footnote's size at iOS's text size, before the card's own.
    @ScaledMetric(relativeTo: .footnote) var footnote: CGFloat = HearthFont.footnote.pointSize()

    private static let oneRow = [1, Double(PanelMetrics.railDetailShrink)]
    /// The sizes of any detail line on one row (`BeaconRailDetailLine`).
    private static let doorRow = [1, Double(PanelMetrics.railDetailShrink), Double(PanelMetrics.railLineShrink)]
    private static let twoRows = [1, Double(PanelMetrics.railDetailShrink), 0.8, Double(PanelMetrics.railLineShrink)]

    private var full: Double { Double(footnote * textScale) }

    var body: some View {
        VStack(alignment: alignment, spacing: 0) {
            words
            if let door = message.door, let name = message.doorName { doorLine(door, name: name) }
            if showsOthers, let others = message.others {
                fitted(alarmRailSizesToLeast([1], full: full).map { text(others, font: font($0)) })
            }
        }
        .frame(maxWidth: .infinity, alignment: Alignment(horizontal: alignment, vertical: .center))
        .padding(.top, PanelMetrics.railDetailGap)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }

    private var words: some View {
        fitted(alarmRailMessageTries(message, oneRow: Self.oneRow, twoRows: Self.twoRows, full: full)
            .map { text($0.rows.joined(separator: "\n"), font: font($0.size).weight(.semibold)) })
    }

    /// With its time where that fits whole, else the name alone.
    private func doorLine(_ line: String, name: String) -> some View {
        let time = String(line.dropFirst(name.count))
        let whole = alarmRailSizes(Self.doorRow, full: full).map { doorName(name, font: font($0)) + text(time, font: font($0)) }
        return fitted(whole + alarmRailSizesToLeast([1], full: full).map { doorName(name, font: font($0)) })
    }

    /// The first of `tries` that fits whole. The last one may take two rows; only a name longer than those can lose its end.
    private func fitted(_ tries: [Text]) -> some View {
        ViewThatFits(in: .horizontal) {
            ForEach(0...tries.count, id: \.self) { index in
                if index < tries.count { tries[index].fixedSize() }
                else if let last = tries.last { last.lineLimit(2).fixedSize(horizontal: false, vertical: true) }
            }
        }
        .multilineTextAlignment(alignment == .trailing ? .trailing : .leading)
    }

    private func text(_ words: String, font: Font) -> Text {
        Text(verbatim: words).font(font).foregroundStyle(ink.opacity(opacity))
    }

    /// As the door table draws an open door: heavier and underlined.
    private func doorName(_ name: String, font: Font) -> Text {
        Text(verbatim: name).font(font.weight(.heavy)).underline().foregroundStyle(ink)
    }

    private func font(_ size: AlarmRailSize) -> Font {
        switch size {
        case .share(let share): HearthFont.footnote.font(scale: textScale * CGFloat(share))
        case .points(let points): HearthFont.footnote.font(fixedSize: CGFloat(points))
        }
    }
}
