import SwiftUI
import HearthKit

/// The body's header, the same on every card: the title on the left, the shared "Checked" stamp
/// and reload button on the right. Both are always there. A long title shrinks a little, then
/// ends in "…" on its one line; it never wraps and never pushes the stamp out (owner, Dec 2026:
/// a long site name was hiding the "Checked" time).
///
/// `subtitle` is a line of the card's own under the title, beside the stamp (ChargePoint's
/// account). It takes the width the title has and never decides whether the stamp is shown.
struct BeaconPanelHeader<Subtitle: View>: View {
    let title: String
    /// The widget kind id the reload button refreshes.
    let kind: String
    /// The time after "Checked"; nil: no stamp.
    let checked: String?
    let ink: Color
    /// False in an inert sample: the reload button is drawn but is not a control.
    let interactionsEnabled: Bool
    let thermostatSelection: ThermostatSelectionOrigin?
    /// A command of the card's own is running: the stamp reads "Checking" and the reload dims.
    var inFlight = false
    /// False while there is nothing to check yet (not signed in, no site): no stamp, no reload.
    var showsFreshness = true
    /// The last check failed and the card shows kept data: an amber dot on the reload (Android's
    /// ChargePoint card).
    var checkFailed = false
    let subtitle: Subtitle
    @Environment(\.cardTextScale) private var textScale

    init(title: String, kind: String, checked: String?, ink: Color, interactionsEnabled: Bool = true,
         thermostatSelection: ThermostatSelectionOrigin? = nil, @ViewBuilder subtitle: () -> Subtitle) {
        self.title = title; self.kind = kind; self.checked = checked; self.ink = ink
        self.interactionsEnabled = interactionsEnabled; self.thermostatSelection = thermostatSelection
        self.subtitle = subtitle()
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(PanelMetrics.titleShrinkSteps, id: \.self) { step in
                row(title: fixedTitle(step), showsStamp: checked != nil)
            }
            row(title: flexibleTitle, showsStamp: checked != nil)
        }
    }

    private func row<Title: View>(title: Title, showsStamp: Bool) -> some View {
        HStack(alignment: .top, spacing: PanelMetrics.headerSpacing) {
            // The title owns the spare width (a Spacer beside it would take half of it).
            VStack(alignment: .leading, spacing: 0) {
                title
                // No ideal width of its own: only the title is tested against the stamp.
                subtitle.frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if showsFreshness {
                BeaconFreshness(checkedAt: checked ?? "", kind: kind, ink: ink,
                                interactionsEnabled: interactionsEnabled, thermostatSelection: thermostatSelection,
                                showsStamp: showsStamp, inFlight: inFlight)
                    .overlay(alignment: .topTrailing) {
                        if checkFailed && !inFlight {
                            Circle().fill(Color(argb: Self.checkFailedDot))
                                .frame(width: Self.checkFailedDotSize, height: Self.checkFailedDotSize)
                                .accessibilityLabel("Last check failed")
                        }
                    }
            }
        }
    }

    /// The same header with its freshness cluster changed (`inFlight`, `showsFreshness`, `checkFailed`).
    func freshness(inFlight: Bool, shown: Bool, checkFailed: Bool = false) -> Self {
        var copy = self; copy.inFlight = inFlight; copy.showsFreshness = shown; copy.checkFailed = checkFailed
        return copy
    }

    /// Android's failed-check dot (`cp_dot`, 0xFFFFB547), 6 dp.
    private static var checkFailedDot: UInt32 { 0xFFFFB547 }
    private static var checkFailedDotSize: CGFloat { 6 }

    private func titleText(_ step: CGFloat) -> some View {
        Text(title).font(.system(size: PanelMetrics.titleSize * textScale * step, weight: .bold))
            .foregroundStyle(ink).lineLimit(1)
    }

    /// At its natural width, so `ViewThatFits` can tell whether it fits beside the stamp.
    private func fixedTitle(_ step: CGFloat) -> some View { titleText(step).fixedSize() }

    /// Too long at every step: the smallest step, then "…" at the end.
    private var flexibleTitle: some View {
        titleText(PanelMetrics.titleShrinkSteps.last ?? 1).truncationMode(.tail)
    }
}

extension BeaconPanelHeader where Subtitle == EmptyView {
    init(title: String, kind: String, checked: String?, ink: Color, interactionsEnabled: Bool = true,
         thermostatSelection: ThermostatSelectionOrigin? = nil) {
        self.init(title: title, kind: kind, checked: checked, ink: ink, interactionsEnabled: interactionsEnabled,
                  thermostatSelection: thermostatSelection) { EmptyView() }
    }
}
