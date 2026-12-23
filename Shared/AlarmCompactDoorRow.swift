import SwiftUI
import HearthKit

/// One of the Alarm card's two compact door rows: icon and name on the first line, a one-line
/// status under it, and a trailing control. Every size comes from `AlarmDoorRowsLayout` in exact
/// points, so both rows fit the medium widget whatever the card's text size.
struct AlarmCompactDoorRow<Trailing: View>: View {
    let icon: String
    let name: String
    /// Longest first; the first that fits the row is shown (`doorCompactStatusLines`).
    let statusLines: [String]
    let statusColor: Color
    let ink: Color
    let fill: Color
    let layout: AlarmDoorRowsLayout
    let accessibilityText: String
    /// A step's line in place of the status (progress transparency): its forms, fitted whole.
    var stepLine: WidgetLineForms? = nil
    /// The garage's travel bar along the row's bottom edge while its step runs.
    var travel: ClosedRange<Date>? = nil
    @ViewBuilder let trailing: () -> Trailing

    private typealias Metrics = AlarmDoorRowsMetrics

    var body: some View {
        HStack(spacing: Metrics.contentSpacing) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: Metrics.iconSpacing) {
                    Image(systemName: icon)
                        .font(.system(size: layout.nameSize * Metrics.iconScale, weight: .semibold))
                        .foregroundStyle(ink)   // the name's own ink, so the two read as one
                    Text(name)
                        .font(HearthFont.groupLabel.font(fixedSize: layout.nameSize).weight(.semibold))
                        .foregroundStyle(ink).lineLimit(1).minimumScaleFactor(Metrics.nameShrink)
                }
                status
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: layout.rowHeight)
            // Text is kept inside the row's height; the key isn't clipped, or its touch area would be (QA-177).
            .clipShape(AlarmDoorTextClip(side: Metrics.rowHorizontalPadding))
            trailing()
        }
        .padding(.horizontal, Metrics.rowHorizontalPadding)
        .frame(maxWidth: .infinity)
        .frame(height: layout.rowHeight)
        .background {
            // Clipped to its own shape as well, so its corners are drawn exactly as when the whole row was clipped.
            Color.clear.background(fill, in: RoundedRectangle(cornerRadius: PanelMetrics.tileRadius))
                .clipShape(RoundedRectangle(cornerRadius: PanelMetrics.tileRadius))
            // Flush on the row's bottom edge, clipped to the row's corners. Under the row's key, so the key keeps its whole
            // touch area. A system timer gives a tap on it to a key close by, whatever `allowsHitTesting` says (one on this
            // bar armed the home, 2026-12-23), so the widget's catcher lies on it, as on the step's ticking line below.
            if let travel {
                Color.clear.overlay(alignment: .bottom) {
                    WidgetTravelBar(range: travel, tint: ink).overlay { WidgetTapCatcher(kind: LockStepRuntime.kind) }
                        .clipShape(RoundedRectangle(cornerRadius: PanelMetrics.tileRadius))
                }
                .clipShape(RoundedRectangle(cornerRadius: PanelMetrics.tileRadius))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityText)
    }

    /// "Shut · since 9:50 AM" where it fits, else "Shut"; a step's line fitted whole.
    @ViewBuilder private var status: some View {
        if let stepLine {
            // The status's own width, read in place: the line is fitted to it in code.
            GeometryReader { geometry in
                WidgetFormsText(forms: stepLine, width: geometry.size.width, pointSize: layout.statusSize)
                    .foregroundStyle(statusColor)
                    .frame(width: geometry.size.width, height: geometry.size.height, alignment: .leading)
                    .overlay { WidgetTapCatcher(kind: LockStepRuntime.kind) }
            }
            .frame(height: layout.statusSize * AlarmDoorRowsMetrics.lineHeightFactor)
        } else {
            plainStatus
        }
    }

    private var plainStatus: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(statusLines, id: \.self) { line in
                TightEllipsis.text(line, pointSize: layout.statusSize)
                    .font(HearthFont.caption.font(fixedSize: layout.statusSize).weight(.semibold))
                    .foregroundStyle(statusColor).lineLimit(1)
            }
        }
    }
}

/// The row's full height, and past the text's sides up to the row's padding, so no glyph's edge is cut.
private struct AlarmDoorTextClip: Shape {
    let side: CGFloat
    func path(in rect: CGRect) -> Path { Path(rect.insetBy(dx: -side, dy: 0)) }
}

/// The trailing pill of a compact door row (Unlock / Lock / Open / Close / Stop / Settings).
struct AlarmCompactDoorLabel: View {
    let text: String
    let ink: Color
    let fill: Color
    let layout: AlarmDoorRowsLayout
    /// The key's command runs: its moving ring before the word ("Locking…", "Stop").
    var ring: ClosedRange<Date>? = nil

    private typealias Metrics = AlarmDoorRowsMetrics

    var body: some View {
        HStack(spacing: Self.ringGap) {
            if let ring { WidgetProgressRing(range: ring, ink: ink, size: layout.buttonTextSize) }
            word(text)
        }
            .foregroundStyle(ink)
            .padding(.horizontal, Metrics.buttonHorizontalPadding)
            .frame(minWidth: layout.buttonMinimumWidth)
            .frame(height: layout.buttonHeight)
            .background(fill, in: RoundedRectangle(cornerRadius: Metrics.buttonCornerRadius))
            .fixedSize(horizontal: true, vertical: false)
    }

    private func word(_ text: String) -> some View {
        TightEllipsis.text(widgetKeepPhrases(text), pointSize: layout.buttonTextSize)
            .font(HearthFont.groupLabel.font(fixedSize: layout.buttonTextSize).weight(PanelMetrics.keyLabelWeight))
            .lineLimit(1)
            .accessibilityLabel(text)
    }

    private static let ringGap: CGFloat = 5
}
