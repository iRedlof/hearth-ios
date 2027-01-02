import SwiftUI
import AppIntents
import HearthKit

/// The slim pager down the right edge: ▲, a dot per page, ▼. A key at either end is dimmed, and its tap changes nothing.
struct LightsRoomPager: View {
    let page: Int
    let pageCount: Int
    let height: CGFloat
    let metrics: LightsRoomMetrics
    let ink: Color
    let controls: LightsRoomControls

    var body: some View {
        let fit = LightsPagerFit(page: page, pages: pageCount, height: height, metrics: metrics)
        VStack(spacing: 0) {
            key("chevron.up", "Previous page", to: page - 1)
            Spacer(minLength: 0)
            VStack(spacing: fit.dot) {
                ForEach(Array(fit.dots.enumerated()), id: \.offset) { _, isCurrent in
                    Capsule()
                        .fill(ink.opacity(isCurrent ? LightsMetrics.pagerCurrentDotOpacity : LightsMetrics.pagerDotOpacity))
                        .frame(width: fit.dot, height: isCurrent ? fit.currentDot : fit.dot)
                }
            }
            .accessibilityHidden(true)   // the keys say it
            Spacer(minLength: 0)
            key("chevron.down", "Next page", to: page + 1)
        }
        .frame(width: metrics.pagerKey, height: height)
    }

    private func key(_ glyph: String, _ label: String, to target: Int) -> some View {
        let isUsable = (0..<pageCount).contains(target)
        return Button(intent: isUsable ? controls.page(target) : controls.stay) {
            Image(systemName: glyph)
                .font(.system(size: LightsMetrics.pagerGlyphSize * metrics.growth, weight: .bold))
                .foregroundStyle(ink.opacity(PanelMetrics.reloadGlyphOpacity))
                .frame(width: metrics.pagerKey, height: metrics.pagerKey)
                .background(ink.opacity(PanelMetrics.reloadFillOpacity), in: Circle())
        }
        .buttonStyle(.plain)
        .opacity(isUsable ? 1 : LightsMetrics.pagerEndOpacity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isUsable ? label : "\(label), unavailable")
        .accessibilityValue("Page \(page + 1) of \(pageCount)")
        .accessibilityAddTraits(isUsable ? .isButton : [])
    }
}
