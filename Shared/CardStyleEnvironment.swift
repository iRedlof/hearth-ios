import SwiftUI
import HearthKit

private struct CardStyleKey: EnvironmentKey {
    static let defaultValue = CardStyle.default
}

private struct PanelSizeKey: EnvironmentKey {
    static let defaultValue = PanelSize.medium
}

extension EnvironmentValues {
    /// The Card style the enclosing widget card draws with. Every widget view reads it from here,
    /// so the Home Screen widget, the in-app previews and the parity fixtures share one path.
    var cardStyle: CardStyle {
        get { self[CardStyleKey.self] }
        set { self[CardStyleKey.self] = newValue }
    }

    /// The slot the card is drawn in (`CardStyledContent` sets it from the widget family).
    var panelSize: PanelSize {
        get { self[PanelSizeKey.self] }
        set { self[PanelSizeKey.self] = newValue }
    }

    /// What every text in the card is multiplied by (Android `BeaconChrome.kt:188`, `ts()`): the
    /// Card style's text size, grown on a large card.
    var cardTextScale: CGFloat { cardStyle.textSize.scale * panelSize.growth }
}

extension View {
    /// Draws the widget card inside this view in `style`.
    func cardStyle(_ style: CardStyle) -> some View {
        environment(\.cardStyle, style)
    }
}
