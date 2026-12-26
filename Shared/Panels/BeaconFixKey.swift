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
    @Environment(\.drawsKeysOnly) private var drawsKeysOnly

    var body: some View {
        if drawsKeysOnly {
            drawn
        } else if interactionsEnabled {
            Button(intent: HaSetupIntent(reconnect: action.reconnect, kind: kind)) { label(action.label) }
                .buttonStyle(.plain)
                .accessibilityLabel(action.spokenLabel(card: widgetCardName(kindID: kind)))
        } else {
            drawn
        }
    }

    private var drawn: some View {
        label(action.label).accessibilityLabel(action.spokenLabel(card: widgetCardName(kindID: kind)))
    }
}

extension BeaconFixKey where Label == BeaconPanelKey {
    /// F-108d: the key's words give way whole: its label with its arrow, then without it, then its
    /// short label ("Settings"), and only then smaller; never "…".
    init(action: PanelAction, kind: String, style: BeaconKeyStyle = .plain, interactionsEnabled: Bool = true) {
        self.init(action: action, kind: kind, interactionsEnabled: interactionsEnabled) {
            BeaconPanelKey(title: $0, shortTitle: action.distinctShortLabel, icon: BeaconFixKeyLook.icon, style: style)
        }
    }

    /// The same key measured as drawn in a key `width` wide (F-100/F-108d): the plan picks its
    /// words, its arrow and its scale (`panelFixKeyFit`).
    init(action: PanelAction, kind: String, width: CGFloat, measure: PanelTextMeasurer,
         style: BeaconKeyStyle = .plain, interactionsEnabled: Bool = true) {
        let fit = BeaconFixKeyLook.fit(action, width: width, measure: measure)
        self.init(action: action, kind: kind, interactionsEnabled: interactionsEnabled) { _ in
            BeaconPanelKey(title: fit.text, icon: fit.icon ? BeaconFixKeyLook.icon : nil, style: style,
                           measured: fit.icon ? nil : CpFittedLine(lines: [fit.text], scale: fit.scale))
        }
    }
}

/// The fix key's look (a generic view holds no static stored property).
enum BeaconFixKeyLook {
    static let icon = "arrow.right"

    /// The key's label in `width`, as `BeaconPanelKey` draws it: inside its padding and its height,
    /// the arrow in the caption type (semibold, at the card's base size) and its gap.
    static func fit(_ action: PanelAction, width: CGFloat, measure: PanelTextMeasurer) -> PanelKeyFit {
        let room = width - 2 * PanelMetrics.keyHorizontalPadding
        let arrow = measure.symbolSize(icon, token: .caption, weight: .semibold,
                                       scale: 1 / max(measure.textScale, 0.01)).width
        return panelFixKeyFit(forms: action.labelForms, room: room, iconRoom: arrow + PanelMetrics.keyIconGap,
                              height: PanelMetrics.keyHeight,
                              lineHeight: { measure.lineHeight(token: .groupLabel, weight: PanelMetrics.keyLabelWeight,
                                                               scale: CGFloat($0)) }) {
            measure.width($0, token: .groupLabel, weight: PanelMetrics.keyLabelWeight, scale: CGFloat($1))
        }
    }
}
