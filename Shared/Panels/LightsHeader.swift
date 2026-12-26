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
    /// The header's width: measured as drawn, it gives way whole (F-108d). Nil: everything drawn.
    var width: CGFloat? = nil
    @Environment(\.cardTextScale) private var textScale
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.cardStyle) private var cardStyle
    @Environment(\.drawsKeysOnly) private var drawsKeysOnly

    private var fit: LightsHeaderFit {
        let measured = LightsHeaderMeasure(panel: panel, showsFreshness: showsFreshness, slot: slot, textScale: textScale,
                                           dynamicType: dynamicType, smallPrint: cardStyle.smallPrint)
        return width.map { measured.fit(width: $0) } ?? LightsHeaderFit(showsStamp: true, showsCount: true)
    }

    private var ink: Color { Color(argb: look.ink) }
    private var growth: CGFloat { slot.growth }
    /// The count speaks for tiles: none while a prompt or "No lights to show" stands in for them.
    private var showsCount: Bool { panel.prompt == nil && panel.total > 0 }

    var body: some View {
        HStack(spacing: LightsMetrics.headerSpacing * growth) {
            Group {
                if drawsKeysOnly { title } else { Link(destination: LightsLink.url) { title } }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Lights")
            .accessibilityHint(drawsKeysOnly ? "" : "Opens All lights")
            .accessibilityAddTraits(drawsKeysOnly ? [] : .isLink)
            .layoutPriority(1)
            if showsCount && fit.showsCount { count }
            Spacer(minLength: LightsMetrics.headerMinimumGap * growth)
            if showsFreshness {
                BeaconFreshness(checkedAt: panel.checked ?? "", kind: LightsPageStore.widgetKind, ink: ink,
                                showsStamp: panel.checked != nil && fit.showsStamp)
            }
        }
    }

    private var title: some View {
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

/// F-108d: the Lights header measured as drawn, for the header and for the panel that plans the
/// height under it: "Lights ›" in its fixed system type, the count in the caption type, the
/// stamp and ↻ as `BeaconFreshness` draws them.
struct LightsHeaderMeasure {
    let panel: LightsPagedPanel
    let showsFreshness: Bool
    let slot: LightsSlot
    let textScale: CGFloat
    let dynamicType: DynamicTypeSize
    let smallPrint: Bool

    private var measure: PanelTextMeasurer { PanelTextMeasurer(textScale: textScale, dynamicType: dynamicType) }
    private var growth: CGFloat { slot.growth }
    private var reload: CGFloat? { showsFreshness ? PanelMetrics.reloadButtonSize * growth : nil }
    /// The count speaks for tiles: none while a prompt or "No lights to show" stands in for them.
    private var counts: Bool { panel.prompt == nil && panel.total > 0 }

    func fit(width: CGFloat) -> LightsHeaderFit {
        let measure = measure
        let title = measure.systemWidth("Lights", size: PanelMetrics.titleSize * textScale, weight: .bold)
            + LightsMetrics.titleChevronGap * growth
            + measure.symbolSize("chevron.right", size: LightsMetrics.titleChevronSize * growth, weight: .heavy).width
        let header = panel.header
        let pill = header.pill.map {
            measure.naturalWidth($0, token: .caption, weight: .bold) + 2 * LightsMetrics.pillHorizontalPadding * growth
                + LightsMetrics.countSpacing * growth
        } ?? 0
        let count: CGFloat? = counts ? pill + measure.naturalWidth(header.detail, token: .caption, weight: .regular) : nil
        let words = ["Checked", panelCheckedTime(panel.checked ?? "")].compactMap { $0 }
        let stamp: CGFloat? = reload.flatMap { reload in
            guard panel.checked != nil, words.count == 2, cardShowsCheckedStamp(smallPrint: smallPrint) else { return nil }
            return (words.map { measure.naturalWidth($0, token: .caption, weight: .regular) }.max() ?? 0)
                + PanelMetrics.stampSpacing + reload
        }
        return lightsHeaderFit(width: width, title: title, count: count, stampRoom: stamp, reloadRoom: reload,
                               gap: LightsMetrics.headerSpacing * growth, minimumGap: LightsMetrics.headerMinimumGap * growth)
    }

    /// The header's height as drawn in `width`: its tallest part, and never less than its slot.
    func height(width: CGFloat) -> CGFloat {
        let fit = fit(width: width)
        let caption = measure.lineHeight(token: .caption, weight: .regular)
        let title = measure.systemLineHeight(size: PanelMetrics.titleSize * textScale, weight: .bold)
        let count = fit.showsCount ? (panel.header.pill == nil ? caption
            : measure.lineHeight(token: .caption, weight: .bold) + 2 * LightsMetrics.pillVerticalPadding * growth) : 0
        let freshness = fit.showsStamp && panel.checked != nil ? 2 * caption + PanelMetrics.stampLineOverlap : (reload ?? 0)
        return max(title, count, freshness, slot.headerHeight)
    }
}
