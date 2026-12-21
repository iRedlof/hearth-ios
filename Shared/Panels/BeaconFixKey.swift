import SwiftUI
import AppIntents
import HearthKit

/// F-106: the key a card shows in its key slot when only the person can put it right. "Sign in" when
/// the cause is auth (the sign-in sheet), otherwise "Open Settings" (that card's own page), both
/// through `HaSetupIntent`. It is drawn as Car's "Open Settings" (the same font, arrow and height)
/// and spoken "Sign in to <card>" / "Open <card> settings". It replaces the slot's key, never stacks
/// with it; the card's ↻ still only reads. An inert sample draws the same key, not a control.
struct BeaconFixKey<Label: View>: View {
    let action: PanelAction
    /// The card's WidgetKit kind: the page its Open Settings opens, and the name it is spoken with.
    let kind: String
    var interactionsEnabled = true
    /// The key's face for its words: Car's key (`BeaconPanelKey` with its arrow) unless a card draws
    /// its own (Car's readable summary keeps its 44 pt keys).
    let label: (String) -> Label

    var body: some View {
        if interactionsEnabled {
            Button(intent: HaSetupIntent(reconnect: action.reconnect, kind: kind)) { label(action.label) }
                .buttonStyle(.plain)
                .accessibilityLabel(action.spokenLabel(card: widgetCardName(kindID: kind)))
        } else {
            label(action.label).accessibilityLabel(action.spokenLabel(card: widgetCardName(kindID: kind)))
        }
    }
}

extension BeaconFixKey where Label == BeaconPanelKey {
    init(action: PanelAction, kind: String, style: BeaconKeyStyle = .plain, interactionsEnabled: Bool = true) {
        self.init(action: action, kind: kind, interactionsEnabled: interactionsEnabled) {
            BeaconPanelKey(title: $0, icon: BeaconFixKeyLook.icon, style: style)
        }
    }
}

/// The fix key's look (a generic view holds no static stored property).
enum BeaconFixKeyLook {
    static let icon = "arrow.right"
}
