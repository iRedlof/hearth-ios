import SwiftUI
import AppIntents
import HearthKit

/// "Lights ›" (the labelled link to All lights) or "‹ Kitchen" (one key), the counts, and the shared "Checked" stamp with ↻.
/// The words are the ones `LightsRoomHeaderFit` kept.
struct LightsRoomHeader: View {
    let panel: LightsRoomPanel
    let fit: LightsRoomHeaderFit
    let metrics: LightsRoomMetrics
    let look: BeaconLook
    let controls: LightsRoomControls
    @Environment(\.cardTextScale) private var textScale

    private var growth: CGFloat { metrics.growth }
    private var ink: Color { Color(argb: look.ink) }
    private var quietInk: Color { ink.opacity(PanelMetrics.secondaryOpacity) }
    /// The status and the detail, as small as the fit made them.
    private var words: Font { HearthFont.caption.font(scale: textScale * fit.scale) }

    var body: some View {
        HStack(spacing: 0) {
            title
            if fit.status != nil || fit.detail != nil { counts.padding(.leading, metrics.titleGap) }
            Spacer(minLength: 0)
            if panel.showsReload {
                BeaconFreshness(checkedAt: panel.checked ?? "", kind: LightsPageStore.widgetKind, ink: ink, showsStamp: fit.showsStamp,
                                hasCatcherBelow: true)
            }
        }
        .frame(height: metrics.headerHeight)
        .dynamicTypeSize(...LightsDrawing.largestHeaderType)
    }

    // MARK: - The title

    @ViewBuilder private var title: some View {
        switch panel.title {
        case .home:
            Link(destination: LightsLink.url) {
                HStack(spacing: LightsMetrics.titleChevronGap * growth) {
                    titleText
                    Image(systemName: "chevron.right")
                        .font(.system(size: LightsMetrics.titleChevronSize * growth, weight: .heavy))
                        .foregroundStyle(ink.opacity(LightsMetrics.titleChevronOpacity))
                }
                .fixedSize()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(LightsRoomHeader.homeLabel)
            .accessibilityHint("Opens All lights")
            .accessibilityAddTraits(.isLink)
        case .back(let name):
            Button(intent: controls.back) { backLabel }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(name)
                .accessibilityHint("Back to rooms")
                .accessibilityAddTraits(.isButton)
        }
    }

    private static let homeLabel = "Lights"

    private var backLabel: some View {
        HStack(spacing: metrics.titleGap) {
            Image(systemName: "chevron.left")
                .font(.system(size: LightsRoomLook.backChevronSize * growth, weight: .bold))
                .foregroundStyle(ink.opacity(PanelMetrics.reloadGlyphOpacity))
                .frame(width: metrics.headerHeight, height: metrics.headerHeight)
                .background(ink.opacity(PanelMetrics.reloadFillOpacity), in: Circle())
            HStack(alignment: fit.title.contains("\n") ? .center : .firstTextBaseline, spacing: LightsRoomHeaderFit.partGap) {
                titleText
                if let part = panel.part {
                    Text(verbatim: part).font(HearthFont.caption.font(scale: textScale * fit.partScale)).foregroundStyle(quietInk)
                }
            }
        }
        .fixedSize()
        .contentShape(Rectangle())
    }

    private var titleText: some View {
        Text(verbatim: fit.title).font(.system(size: fit.titleSize * textScale, weight: .bold)).foregroundStyle(ink)
    }

    // MARK: - Counts

    private var counts: some View {
        HStack(spacing: metrics.countGap) {
            if let words = fit.status { status(words) }
            if let detail = fit.detail { Text(verbatim: detail).font(words).foregroundStyle(quietInk) }
        }
        .lineLimit(1).fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(panel.spokenHeader(showsStamp: fit.showsStamp))
    }

    @ViewBuilder private func status(_ status: String) -> some View {
        switch panel.status?.tone {
        case .lit: LightsCountPill(text: status, growth: growth, scale: fit.scale)
        case .was: LightsCountPill(text: status, growth: growth, scale: fit.scale, ink: quietInk, fill: ink.opacity(PanelMetrics.reloadFillOpacity))
        case .quiet, nil: Text(verbatim: status).font(words).foregroundStyle(quietInk)
        }
    }
}

/// "3 on" in the warm state colour of every Card style.
struct LightsCountPill: View {
    let text: String
    let growth: CGFloat
    var scale: CGFloat = 1
    var ink = Color(argb: LightsMetrics.litInk)
    var fill = Color(argb: LightsMetrics.litFill)
    @Environment(\.cardTextScale) private var textScale

    var body: some View {
        Text(verbatim: text)
            .font(HearthFont.caption.font(scale: textScale * scale).weight(.bold))
            .foregroundStyle(ink)
            .fixedSize()
            .padding(.horizontal, LightsMetrics.pillHorizontalPadding * growth * scale)
            .padding(.vertical, LightsMetrics.pillVerticalPadding * growth * scale)
            .background(fill, in: Capsule())
    }
}
