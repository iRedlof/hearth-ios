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
    private let catchesTaps: Bool
    @Environment(\.widgetFamily) private var family

    /// `catchesTaps`: false while a tap beside this card's keys should open Hearth, although its kind lies on the catcher.
    init(beacon kind: HomeWidgetKind, catchesTaps: Bool = true, @ViewBuilder content: () -> Content) {
        self.style = CardStyleStore.effectiveStyle(for: kind)
        self.content = content()
        self.catchesTaps = catchesTaps && kind.liesOnTapCatcher
    }

    var body: some View {
        ZStack {
            if catchesTaps { WidgetTapCatcher() }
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
