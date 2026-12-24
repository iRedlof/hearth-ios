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
    /// QA-154: the least height the items need to still be drawn (one row), measured; the notice
    /// takes its full form only while that is left, else its short form. Nil: none.
    var itemsMinimum: ((PanelTextMeasurer) -> CGFloat)? = nil
    /// The title with how many items there are ("Favourites · 4"), for the size left for the items; nil:
    /// the title alone. Drawn only when it fits without changing the header otherwise (F-108e).
    var countedTitle: ((CGSize) -> String?)? = nil
    /// The header keeps the "Checked" stamp's room whether or not there is one, so the items never move for it.
    var keepsStampRoom = false
    @ViewBuilder let items: () -> Items
    @Environment(\.cardStyle) private var cardStyle
    @Environment(\.cardTextScale) private var textScale
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.panelSize) private var panelSize

    private var look: BeaconLook { beaconLook(cardStyle) }
    private var ink: Color { Color(argb: look.ink) }

    var body: some View {
        // The body's width, so its header is measured as drawn (F-108d). The body fills its half
        // of the card either way, so the reader changes no layout.
        GeometryReader { geometry in
            column(headerWidth: max(geometry.size.width - 2 * PanelMetrics.bodyHorizontalPadding, 0),
                   height: geometry.size.height)
        }
    }

    /// QA-154 / F-106g: the notice as it fits, measured as drawn: the full form on at most two lines
    /// while the items still fit under it, then the error without its time, then the short form on
    /// one; with no room for the items too, the short form all the same (the items give way). Nil:
    /// not even that fits.
    private func noticeFit(_ notice: String, width: CGFloat, height: CGFloat) -> PanelNoticeFit? {
        let measure = PanelTextMeasurer(textScale: textScale, dynamicType: dynamicType)
        let header = headerMeasure(title)
        let left = height - PanelMetrics.bodyTopPadding - PanelMetrics.bodyBottomPadding - header.height(width: width)
            - PanelMetrics.noticeGap - itemsGap
        let least = itemsMinimum?(measure) ?? 0
        return BeaconPanelNotice.fit(notice, width: width, measure: measure) { step, lines in
            left - BeaconPanelNotice.height(PanelNoticeFit(step: step, lines: Array(repeating: "", count: lines)),
                                            measure: measure) >= least
        } ?? BeaconPanelNotice.fit(notice, width: width, measure: measure) { step, _ in
            PanelNoticeStep.all[step].form == .short
        }
    }

    private func headerMeasure(_ title: String) -> BeaconHeaderMeasure {
        BeaconHeaderMeasure(title: title, checked: checked, inFlight: false,
                            showsFreshness: prompt?.keyOnly != true, linked: titleLink != nil,
                            textScale: textScale, dynamicType: dynamicType,
                            smallPrint: cardStyle.smallPrint, growth: panelSize.growth, keepsStampRoom: keepsStampRoom)
    }

    /// `countedTitle` when it fits the header on one line at the title's own size, the stamp unchanged.
    private func headerTitle(width: CGFloat, height: CGFloat) -> String {
        guard prompt == nil, let countedTitle else { return title }
        let plain = headerMeasure(title)
        let room = height - PanelMetrics.bodyTopPadding - PanelMetrics.bodyBottomPadding - plain.height(width: width) - itemsGap
        guard let counted = countedTitle(CGSize(width: width, height: max(room, 0))) else { return title }
        return plain.canCount(as: counted, width: width) ? counted : title
    }

    private func column(headerWidth: CGFloat, height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // Not connected yet: nothing to check, so no stamp and no reload.
            BeaconPanelHeader(title: headerTitle(width: headerWidth, height: height), kind: kind, checked: checked, ink: ink,
                              interactionsEnabled: interactionsEnabled, thermostatSelection: thermostatSelection)
                .freshness(inFlight: false, shown: prompt?.keyOnly != true)
                .linked(to: titleLink)
                .within(width: headerWidth)
                .keepingStampRoom(keepsStampRoom)
                .spoken(as: title)
                // Never wider than the body: a header that can't fit (AX5's stamp on the smallest
                // medium) must not widen the column, or the items below it, a fix key with them,
                // would run past the card's edge (F-106b).
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            if let prompt {
                BeaconPanelPrompt(prompt: prompt, look: look, kind: kind, interactionsEnabled: interactionsEnabled,
                                  helper: helperPrompt)
            } else {
                if let notice, let fit = noticeFit(notice, width: headerWidth, height: height) {
                    BeaconPanelNotice(message: notice, ink: Color(argb: look.heat), fit: fit)
                        .padding(.top, PanelMetrics.noticeGap)
                }
                items()
                    .padding(.top, itemsGap)
                    // No wider or taller than the body: items that can't fit never widen the
                    // column (pushing ↻ past the card's edge) or push the header up (F-108d).
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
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
