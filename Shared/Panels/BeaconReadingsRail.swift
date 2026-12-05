import SwiftUI
import HearthKit

/// A rail that lists readings (Thermostat, Car): a number on top with the widget's glyph beside
/// it, a line or two under it, a rule, then rows of name and value. It shares the status rail's
/// insets, gradient and type; in a compact card its rows close up so that all of them stay.
struct BeaconReadingsRail<Content: View>: View {
    let fillARGB: UInt32
    let compact: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
            Spacer(minLength: 0)
        }
        .padding(.horizontal, PanelMetrics.railHorizontalPadding)
        .padding(.vertical, compact ? PanelMetrics.railCompactVerticalPadding : PanelMetrics.railVerticalPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(BeaconRailBackground(fillARGB: fillARGB, fade: PanelMetrics.railFade))
    }
}

/// The number a readings rail leads with ("65°", "79" + "%"), under the widget's small glyph at
/// the top-left: the same place the Alarm card's glyph has (approved rule).
struct BeaconRailHero: View {
    let value: String
    /// Set small after the number ("%"); nil: none.
    var unit: String? = nil
    let icon: String
    let ink: Color
    @Environment(\.cardTextScale) private var textScale

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            BeaconRailGlyph(icon: icon, ink: ink)
                .frame(height: PanelMetrics.railSmallGlyphRow, alignment: .topLeading)
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(value).font(.system(size: PanelMetrics.heroSize * textScale, weight: .heavy))
                    .tracking(PanelMetrics.heroTracking)
                if let unit {
                    Text(unit).font(.system(size: PanelMetrics.heroUnitSize * textScale, weight: .heavy))
                }
            }
            .lineLimit(1).minimumScaleFactor(PanelMetrics.railWordShrink)
            .frame(height: PanelMetrics.heroRowHeight, alignment: .leading)
        }
        .foregroundStyle(ink)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A readings rail's small filled glyph. The thermometer is drawn: every SF thermometer carries a
/// scale beside its stem, and the approved rail glyph is a plain filled one.
struct BeaconRailGlyph: View {
    let icon: String
    let ink: Color

    var body: some View {
        if icon == Self.thermometer {
            ThermometerGlyph().fill(ink)
                .frame(width: PanelMetrics.railSmallGlyphSize * 0.5, height: PanelMetrics.railSmallGlyphSize)
                .accessibilityHidden(true)
        } else {
            Image(systemName: icon).font(.system(size: PanelMetrics.railSmallGlyphSize, weight: .semibold))
                .foregroundStyle(ink)
        }
    }

    /// The name that asks for the drawn thermometer.
    static let thermometer = "hearth.thermometer"
}

/// A plain thermometer: a round-ended stem on a round bulb, one filled shape.
struct ThermometerGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let bulb = rect.width
        let stem = rect.width * 0.5
        let stemRect = CGRect(x: rect.midX - stem / 2, y: rect.minY, width: stem, height: rect.height - bulb * 0.6)
        var path = Path(roundedRect: stemRect, cornerRadius: stem / 2)
        path.addEllipse(in: CGRect(x: rect.minX, y: rect.maxY - bulb, width: bulb, height: bulb))
        return path
    }
}

/// A line under the hero. The first names the number ("In the room", "242 mi range"), one size
/// above the lines and rows under it; the rest are detail in the status rail's quieter ink.
struct BeaconRailLine: View {
    let text: String
    var names = false
    /// The naming line's weight: bold on the Thermostat, medium for the Car's range.
    var namesWeight: Font.Weight = .bold
    let ink: Color
    @Environment(\.cardTextScale) private var textScale

    private var token: HearthFont { names ? .groupLabel : .footnote }

    var body: some View {
        TightEllipsis.text(text, pointSize: token.pointSize(scale: textScale))
            .font(token.font(scale: textScale).weight(names ? namesWeight : .regular))
            .foregroundStyle(names ? ink : ink.opacity(PanelMetrics.railDetailOpacity))
            // Never cut: a long line ("Fan only · set 64–68°") gets smaller before it loses its end.
            .lineLimit(1).minimumScaleFactor(PanelMetrics.railLineShrink)
            .frame(height: PanelMetrics.railLineHeight, alignment: .leading)
    }
}

/// The rule between the lines and the readings.
struct BeaconRailRule: View {
    let ink: Color
    let compact: Bool

    var body: some View {
        Rectangle().fill(ink.opacity(PanelMetrics.railRuleOpacity)).frame(height: 1)
            .padding(.vertical, compact ? PanelMetrics.railCompactRulePadding : PanelMetrics.railRulePadding)
    }
}

/// One reading: its name, and its value in bold at the right. A value that warns is heavier and
/// underlined; one that is last known has a clock before it.
struct BeaconRailReading: View {
    let name: String
    let value: String
    var warns = false
    var lastKnown = false
    /// The whole card is last known: the value dims with its name, so old data looks old.
    var dimmed = false
    let ink: Color
    let compact: Bool
    @Environment(\.cardTextScale) private var textScale

    var body: some View {
        HStack(spacing: PanelMetrics.railRowGap) {
            Text(name).font(HearthFont.caption.font(scale: textScale))
                .foregroundStyle(ink.opacity(PanelMetrics.railDetailOpacity)).lineLimit(1)
            Spacer(minLength: 0)
            HStack(spacing: PanelMetrics.railRowGap) {
                if lastKnown {
                    Image(systemName: "clock").font(HearthFont.caption.font)
                        .foregroundStyle(ink.opacity(PanelMetrics.railDetailOpacity))
                }
                Text(value).font(HearthFont.caption.font(scale: textScale).weight(warns ? .heavy : .bold))
                    .foregroundStyle(dimmed ? ink.opacity(PanelMetrics.railDetailOpacity) : ink).underline(warns)
                    .lineLimit(1).minimumScaleFactor(PanelMetrics.railValueShrink)
            }
            .layoutPriority(1)
        }
        .beaconRailRow(compact: compact)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name), \(value)\(lastKnown ? ", last known" : "")")
    }
}

extension View {
    /// The height of one row of a readings rail.
    func beaconRailRow(compact: Bool) -> some View {
        frame(height: compact ? PanelMetrics.railCompactRowHeight : PanelMetrics.railRowHeight)
    }
}
