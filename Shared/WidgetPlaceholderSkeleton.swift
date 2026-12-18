import SwiftUI
import WidgetKit
import HearthKit

/// What WidgetKit's `placeholder(in:)` draws for ChargePoint and Thermostat (F-75): the card's own
/// two colours and grey bars where the text goes, Apple's placeholder look. WidgetKit renders a
/// placeholder of every placed widget at install and update, in one process with the first
/// timeline; the full card there was the extension's memory peak. No store read, no image, no
/// text layout. The gallery (`getSnapshot` with `isPreview`) keeps the full sample card.
///
/// The frame is the real card's: the same container, the same rail split (`BeaconTwoPanel`), so
/// nothing moves when the timeline's card replaces it.
struct BeaconPlaceholderSkeleton: View {
    let tone: BeaconTone
    @Environment(\.cardStyle) private var cardStyle

    var body: some View {
        BeaconTwoPanel { _ in
            SkeletonBars(rows: WidgetPlaceholderLayout.railRows, ink: Color(argb: tone.inkARGB))
                .padding(.horizontal, PanelMetrics.railHorizontalPadding)
                .padding(.vertical, PanelMetrics.railVerticalPadding)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(BeaconRailBackground(fillARGB: tone.fillARGB, fade: PanelMetrics.railFade))
        } surface: { _ in
            SkeletonBars(rows: WidgetPlaceholderLayout.bodyRows, ink: Color(argb: beaconLook(cardStyle).ink))
                .padding(.horizontal, PanelMetrics.bodyHorizontalPadding)
                .padding(.top, PanelMetrics.bodyTopPadding)
                .padding(.bottom, PanelMetrics.bodyBottomPadding)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .accessibilityHidden(true)
    }
}

/// The compact Thermostat's placeholder: bars on the small card, or on the Lock Screen's own
/// background (rectangular), or the system's round background alone (circular).
struct CompactPlaceholderSkeleton: View {
    /// The slot, when drawn outside WidgetKit (the parity screen); else the widget's own family.
    var slot: WidgetFamily? = nil
    @Environment(\.widgetFamily) private var family
    @Environment(\.cardStyle) private var cardStyle

    var body: some View {
        switch slot ?? family {
        case .accessoryCircular:
            AccessoryWidgetBackground().clipShape(Circle())
        case .accessoryRectangular:
            SkeletonBars(rows: WidgetPlaceholderLayout.lockRows, ink: .primary)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        default:
            SkeletonBars(rows: WidgetPlaceholderLayout.squareRows, ink: Color(argb: beaconLook(cardStyle).ink))
                .padding(PanelMetrics.bodyHorizontalPadding)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(CardSurfaceView(beaconLook(cardStyle).body))
        }
    }
}

/// Rounded grey bars, one per row, each a fraction of the available width.
private struct SkeletonBars: View {
    let rows: [WidgetPlaceholderLayout.Row]
    let ink: Color

    var body: some View {
        GeometryReader { geometry in
            VStack(alignment: .leading, spacing: WidgetPlaceholderLayout.rowGap) {
                ForEach(rows.indices, id: \.self) { index in
                    let row = rows[index]
                    RoundedRectangle(cornerRadius: row.height / 2, style: .continuous)
                        .fill(ink.opacity(WidgetPlaceholderLayout.barOpacity))
                        .frame(width: geometry.size.width * row.widthFraction, height: row.height)
                }
            }
        }
    }
}
