import SwiftUI
import HearthKit

/// The Lights widget's header: "Lights ›" (opens All lights), the state count in the old rail's
/// warm colour ("3 on" "of 35", "All off · 35", or "35 lights" while last known), then the shared
/// "Checked" stamp and reload ring.
struct LightsHeader: View {
    let panel: LightsPagedPanel
    /// False while there is nothing to check yet (not set up): no stamp, no reload.
    let showsFreshness: Bool
    let slot: LightsSlot
    let look: BeaconLook
    @Environment(\.cardTextScale) private var textScale

    private var ink: Color { Color(argb: look.ink) }
    private var growth: CGFloat { slot.growth }
    /// The count speaks for tiles: none while a prompt or "No lights to show" stands in for them.
    private var showsCount: Bool { panel.prompt == nil && panel.total > 0 }

    var body: some View {
        HStack(spacing: LightsMetrics.headerSpacing * growth) {
            Link(destination: LightsLink.url) {
                HStack(spacing: LightsMetrics.titleChevronGap * growth) {
                    Text("Lights")
                        .font(.system(size: PanelMetrics.titleSize * textScale, weight: .bold))
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.system(size: LightsMetrics.titleChevronSize * growth, weight: .heavy))
                        .opacity(LightsMetrics.titleChevronOpacity)
                }
                .foregroundStyle(ink)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Lights")
            .accessibilityHint("Opens All lights")
            .accessibilityAddTraits(.isLink)
            .layoutPriority(1)
            if showsCount { count }
            Spacer(minLength: LightsMetrics.headerMinimumGap * growth)
            if showsFreshness {
                BeaconFreshness(checkedAt: panel.checked ?? "", kind: LightsPageStore.widgetKind, ink: ink,
                                showsStamp: panel.checked != nil)
            }
        }
    }

    private var count: some View {
        let header = panel.header
        return HStack(spacing: LightsMetrics.countSpacing * growth) {
            if let pill = header.pill {
                Text(pill)
                    .font(HearthFont.caption.font(scale: textScale).weight(.bold))
                    .foregroundStyle(Color(argb: LightsMetrics.litInk))
                    .padding(.horizontal, LightsMetrics.pillHorizontalPadding * growth)
                    .padding(.vertical, LightsMetrics.pillVerticalPadding * growth)
                    .background(Color(argb: LightsMetrics.litFill), in: Capsule())
            }
            Text(header.detail)
                .font(HearthFont.caption.font(scale: textScale))
                .foregroundStyle(ink.opacity(PanelMetrics.secondaryOpacity))
        }
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}
