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
    /// The title as its card fitted it in code (ChargePoint, F-82 / F-88: whole, then its leading
    /// whole words, "Harbor", then its first word broken over two lines; never "…"), drawn as
    /// measured beside the stamp. Nil: the title steps down itself, then ends in "…".
    var fittedTitle: CpFittedLine? = nil
    /// F-105 Q13 (QA-94): the card's details page. The title then reads "Title ›", as Lights' does,
    /// and is the card's one way into Hearth (no whole-card tap). Nil: the title is only text.
    var titleLink: URL? = nil
    let subtitle: Subtitle
    @Environment(\.cardTextScale) private var textScale

    init(title: String, kind: String, checked: String?, ink: Color, interactionsEnabled: Bool = true,
         thermostatSelection: ThermostatSelectionOrigin? = nil, @ViewBuilder subtitle: () -> Subtitle) {
        self.title = title; self.kind = kind; self.checked = checked; self.ink = ink
        self.interactionsEnabled = interactionsEnabled; self.thermostatSelection = thermostatSelection
        self.subtitle = subtitle()
    }

    var body: some View {
        if let fittedTitle {
            row(title: measuredTitle(fittedTitle), showsStamp: checked != nil)
        } else {
            ViewThatFits(in: .horizontal) {
                ForEach(PanelMetrics.titleShrinkSteps, id: \.self) { step in
                    row(title: fixedTitle(title, step), showsStamp: checked != nil)
                }
                row(title: flexibleTitle, showsStamp: checked != nil)
            }
        }
    }

    /// The fitted title: its lines as broken, at its step. VoiceOver reads the whole title.
    private func measuredTitle(_ fit: CpFittedLine) -> some View {
        titleText(fit.text, CGFloat(fit.scale), lines: fit.lines)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(title)
            .cpProbeLine("header", fit.text, spoken: title, scale: fit.scale, floor: CP_TEXT_FLOOR) { [textScale] in
                let measurer = PanelTextMeasurer(textScale: textScale, dynamicType: .large)
                return fit.text.split(separator: "\n").map {
                    measurer.systemWidth(String($0), size: PanelMetrics.titleSize * textScale * CGFloat(fit.scale), weight: .bold)
                }.max() ?? 0
            }
    }

    private func row<Title: View>(title: Title, showsStamp: Bool) -> some View {
        HStack(alignment: .top, spacing: PanelMetrics.headerSpacing) {
            // The title owns the spare width (a Spacer beside it would take half of it).
            VStack(alignment: .leading, spacing: 0) {
                linked(title)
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

    /// The title, as a "Title ›" link to the details page when the card has one.
    @ViewBuilder private func linked<Title: View>(_ title: Title) -> some View {
        if let titleLink {
            Link(destination: titleLink) {
                HStack(spacing: BeaconTitleChevron.gap) {
                    title
                    Image(systemName: "chevron.right")
                        .font(.system(size: PanelMetrics.titleSize * textScale * BeaconTitleChevron.scale, weight: .heavy))
                        .foregroundStyle(ink).opacity(BeaconTitleChevron.opacity)
                        .accessibilityHidden(true)
                }
                // F-109b: the link's touch area grows only where nothing else is: up through the
                // body's top padding to the card's edge, and across the title's column to the stamp.
                // Below it sits the subtitle or the body, which it never covers.
                .padding(.top, PanelMetrics.bodyTopPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .padding(.top, -PanelMetrics.bodyTopPadding)
            .accessibilityAddTraits(.isLink)
            .accessibilityHint("Opens \(self.title) readings")
        } else {
            title
        }
    }

    /// The same header with its details page (`titleLink`).
    func linked(to url: URL?) -> Self {
        var copy = self; copy.titleLink = url
        return copy
    }


    /// The same header with its freshness cluster changed (`inFlight`, `showsFreshness`, `checkFailed`).
    func freshness(inFlight: Bool, shown: Bool, checkFailed: Bool = false) -> Self {
        var copy = self; copy.inFlight = inFlight; copy.showsFreshness = shown; copy.checkFailed = checkFailed
        return copy
    }

    /// The same header with its title fitted in code (F-88), never "…".
    func fitted(title fit: CpFittedLine) -> Self {
        var copy = self; copy.fittedTitle = fit
        return copy
    }

    private static var checkFailedDot: UInt32 { BeaconCheckFailedDot.argb }
    private static var checkFailedDotSize: CGFloat { BeaconCheckFailedDot.size }

    private func titleText(_ text: String, _ step: CGFloat, lines: Int = 1) -> some View {
        Text(verbatim: text).font(.system(size: PanelMetrics.titleSize * textScale * step, weight: .bold))
            .foregroundStyle(ink).lineLimit(lines)
    }

    /// At its natural width, so `ViewThatFits` can tell whether it fits beside the stamp. VoiceOver
    /// reads the whole title.
    private func fixedTitle(_ text: String, _ step: CGFloat) -> some View {
        titleText(text, step).fixedSize().accessibilityLabel(title)
    }

    /// Too long at every step: the smallest step, then "…" at the end.
    private var flexibleTitle: some View {
        titleText(title, PanelMetrics.titleShrinkSteps.last ?? 1).truncationMode(.tail)
    }
}

extension BeaconPanelHeader where Subtitle == EmptyView {
    init(title: String, kind: String, checked: String?, ink: Color, interactionsEnabled: Bool = true,
         thermostatSelection: ThermostatSelectionOrigin? = nil) {
        self.init(title: title, kind: kind, checked: checked, ink: ink, interactionsEnabled: interactionsEnabled,
                  thermostatSelection: thermostatSelection) { EmptyView() }
    }
}

/// Android's failed-check dot (`cp_dot`, 0xFFFFB547), 6 dp: the header's and the one card's ↻ (QA-73 PR 5).
enum BeaconCheckFailedDot {
    static let argb: UInt32 = 0xFFFFB547
    static let size: CGFloat = 6
}

/// The "Title ›" chevron's size and spacing (a generic header can hold no static stored property).
enum BeaconTitleChevron {
    static let gap: CGFloat = 4
    static let scale: CGFloat = 0.7
    static let opacity: Double = 0.7
}
