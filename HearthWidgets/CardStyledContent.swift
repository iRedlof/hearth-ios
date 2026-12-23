import SwiftUI
import WidgetKit
import HearthKit

/// Draws a widget in its Card style: the kind's own, else All cards'. Every widget kind goes
/// through here, so none can forget the style.
///
/// Every widget is a Beacon card: it paints its own body in the style and its rail in the state
/// colour, over a graphite container.
///
/// The style is resolved in `init`, not in `body`: a store lookup inside a WidgetKit configuration
/// body pushes it past the Swift type-checker's limit.
struct CardStyledContent<Content: View>: View {
    private let style: CardStyle
    private let content: Content
    /// F-104a (QA-94): the content lies on the no-open catcher, so a tap off its controls does
    /// nothing. ChargePoint's widget brings its own (`CpWidgetTapCatcher`, F-103).
    private let catchesTaps: Bool
    private let kind: HomeWidgetKind
    @Environment(\.widgetFamily) private var family

    init(beacon kind: HomeWidgetKind, @ViewBuilder content: () -> Content) {
        self.style = CardStyleStore.effectiveStyle(for: kind)
        self.content = content()
        self.catchesTaps = kind != .chargePoint
        self.kind = kind
    }

    var body: some View {
        ZStack {
            if catchesTaps { WidgetTapCatcher(kind: kind.widgetKitKind) }
            content
        }
        .cardStyle(style)
        // Large is a real size (offered in the gallery too) for Activity, Lights and
        // Favourites, drawn with their large layout. Small is not medium: only Thermostat
        // offers it, and its compact square lays itself out from the slot, ignoring panelSize.
        .environment(\.panelSize, family == .systemLarge ? .large : .medium)
        .containerBackground(for: .widget) { Color(argb: BeaconSurfaceColors.graphiteARGB) }
    }
}
