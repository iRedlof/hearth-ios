import SwiftUI
import AppIntents
import HearthKit

/// The slim pager down the Lights widget's right edge: ▲, a dot per page (at most
/// `lightsPagerMaxDots`, centred on the current one), ▼. Each key turns the page through
/// `LightsPageIntent`, carrying the lit set the page was drawn under.
struct LightsEdgePager: View {
    let page: Int
    let pageCount: Int
    let onSignature: String
    let slot: LightsSlot
    let ink: Color

    private var growth: CGFloat { slot.growth }

    var body: some View {
        let dots = pagerDots(page: page, pages: pageCount, maxDots: lightsPagerMaxDots(slot.size))
        let dot = (dots.count <= LightsMetrics.pagerRoomyDots ? LightsMetrics.pagerDotSize : LightsMetrics.pagerSmallDotSize) * growth
        VStack(spacing: 0) {
            key("chevron.up", label: "Previous page", target: page - 1, enabled: page > 0)
            Spacer(minLength: LightsMetrics.pagerDotsMinimumGap * growth)
            VStack(spacing: dot) {
                ForEach(Array(dots.enumerated()), id: \.offset) { _, current in
                    Capsule()
                        .fill(ink.opacity(current ? LightsMetrics.pagerCurrentDotOpacity : LightsMetrics.pagerDotOpacity))
                        .frame(width: dot, height: current ? dot * LightsMetrics.pagerCurrentDotStretch : dot)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Page \(page + 1) of \(pageCount)")
            Spacer(minLength: LightsMetrics.pagerDotsMinimumGap * growth)
            key("chevron.down", label: "Next page", target: page + 1, enabled: page + 1 < pageCount)
        }
        .accessibilityElement(children: .contain)
    }

    private func key(_ glyph: String, label: String, target: Int, enabled: Bool) -> some View {
        LightsPagerKey(glyph: glyph, label: label,
                       intent: LightsPageIntent(size: slot.size, page: target, onSignature: onSignature),
                       enabled: enabled, size: slot.pagerKey, glyphSize: LightsMetrics.pagerGlyphSize * growth, ink: ink)
    }
}

/// A pager key: the reload ring's round chip with a chevron. At either end of the pages it dims
/// and takes no tap.
struct LightsPagerKey: View {
    let glyph: String
    let label: String
    let intent: LightsPageIntent
    let enabled: Bool
    let size: CGFloat
    let glyphSize: CGFloat
    let ink: Color

    var body: some View {
        Button(intent: intent) {
            Image(systemName: glyph)
                .font(.system(size: glyphSize, weight: .bold))
                .foregroundStyle(ink.opacity(PanelMetrics.reloadGlyphOpacity))
                .frame(width: size, height: size)
                .background(ink.opacity(PanelMetrics.reloadFillOpacity), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : LightsMetrics.pagerEndOpacity)
        .accessibilityLabel(label)
    }
}
