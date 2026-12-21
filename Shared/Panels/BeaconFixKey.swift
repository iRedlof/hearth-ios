import SwiftUI
import AppIntents
import HearthKit

/// F-106: the key a card shows in its key slot when only the person can put it right. "Sign in" when
/// the cause is auth (the sign-in sheet), otherwise "Open Settings" (that card's own page), both
/// through `HaSetupIntent`. It is drawn as Car's "Open Settings" (the same font, arrow and height)
/// and spoken "Sign in to <card>" / "Open <card> settings". It replaces the slot's key, never stacks
/// with it; the card's ↻ still only reads. An inert sample draws the same key, not a control.
struct BeaconFixKey: View {
    let action: PanelAction
    /// The card's WidgetKit kind: the page its Open Settings opens, and the name it is spoken with.
    let kind: String
    var style: BeaconKeyStyle = .plain
    var interactionsEnabled = true

    static let icon = "arrow.right"

    var body: some View {
        if interactionsEnabled {
            Button(intent: HaSetupIntent(reconnect: action.reconnect, kind: kind)) { label }
                .buttonStyle(.plain)
                .accessibilityLabel(action.spokenLabel(card: widgetCardName(kindID: kind)))
        } else {
            label.accessibilityLabel(action.spokenLabel(card: widgetCardName(kindID: kind)))
        }
    }

    private var label: BeaconPanelKey {
        BeaconPanelKey(title: action.label, icon: Self.icon, style: style)
    }
}
