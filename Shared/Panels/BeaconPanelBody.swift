import SwiftUI
import HearthKit

/// The right half of every card, on the body the Card style paints: the header, then either the
/// prompt (not set up, checking, nothing found) or the notice and the items.
///
/// `items` is given all the height left and must fit it: each widget offers `ViewThatFits` its
/// layouts from fullest to barest.
struct BeaconPanelBody<Items: View>: View {
    let title: String
    let kind: String
    let checked: String?
    let notice: String?
    let prompt: PanelPrompt?
    /// False in an inert sample: the reload button and the prompt's key are drawn, not controls.
    var interactionsEnabled = true
    var thermostatSelection: ThermostatSelectionOrigin? = nil
    /// The gap above the items. A card whose items keep that gap themselves (a well centred in
    /// the middle, the Alarm card's door rows) passes 0.
    var itemsGap = PanelMetrics.sectionGap
    /// The prompt is a helper line beside one bright key (`BeaconPanelPrompt.helper`).
    var helperPrompt = false
    /// The card's details page: its title reads "Title ›" (F-105 Q13, QA-94).
    var titleLink: URL? = nil
    @ViewBuilder let items: () -> Items
    @Environment(\.cardStyle) private var cardStyle

    private var look: BeaconLook { beaconLook(cardStyle) }
    private var ink: Color { Color(argb: look.ink) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Not connected yet: nothing to check, so no stamp and no reload.
            BeaconPanelHeader(title: title, kind: kind, checked: checked, ink: ink,
                              interactionsEnabled: interactionsEnabled, thermostatSelection: thermostatSelection)
                .freshness(inFlight: false, shown: prompt?.keyOnly != true)
                .linked(to: titleLink)
                // Never wider than the body: a header that can't fit (AX5's stamp on the smallest
                // medium) must not widen the column, or the items below it, a fix key with them,
                // would run past the card's edge (F-106b).
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            if let prompt {
                BeaconPanelPrompt(prompt: prompt, look: look, kind: kind, interactionsEnabled: interactionsEnabled,
                                  helper: helperPrompt)
            } else {
                if let notice {
                    BeaconPanelNotice(message: notice, ink: Color(argb: look.heat)).padding(.top, PanelMetrics.noticeGap)
                }
                items()
                    .padding(.top, itemsGap)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .beaconBodyInsets()
    }
}

extension View {
    /// The insets of every card's body, and its place in its half of the card.
    func beaconBodyInsets() -> some View {
        padding(.horizontal, PanelMetrics.bodyHorizontalPadding)
            .padding(.top, PanelMetrics.bodyTopPadding)
            .padding(.bottom, PanelMetrics.bodyBottomPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
