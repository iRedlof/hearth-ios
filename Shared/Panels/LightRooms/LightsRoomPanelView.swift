import SwiftUI
import HearthKit

/// The medium Lights widget: rooms as tiles, and a room opens in place. `lightsRoomPlan` works everything out once for the
/// card's size, and this draws it.
struct LightsRoomPanelView: View {
    let input: LightsRoomInput
    /// The moment this drawing is for, which can be later than now: a timeline is planned ahead.
    let date: Date
    @Environment(\.cardStyle) private var cardStyle
    @Environment(\.cardTextScale) private var textScale
    @Environment(\.dynamicTypeSize) private var dynamicType

    private var look: BeaconLook { beaconLook(cardStyle) }

    var body: some View {
        ZStack {
            WidgetTapCatcher()   // a tap beside the keys does nothing (QA-94)
            GeometryReader { geometry in
                card(LightsDrawing(input, card: geometry.size, textScale: textScale, dynamicType: dynamicType,
                                   smallPrint: cardStyle.smallPrint, now: date))
            }
        }
        .background(CardSurfaceView(look.body))
    }

    private func card(_ drawing: LightsDrawing) -> some View {
        let slot = drawing.slot, panel = drawing.plan.panel, controls = LightsRoomControls(place: panel.place)
        return VStack(alignment: .leading, spacing: 0) {
            LightsRoomHeader(panel: panel, fit: drawing.plan.header, metrics: drawing.metrics, look: look, controls: controls)
            if let prompt = panel.prompt {
                BeaconPanelPrompt(prompt: prompt, look: look, kind: LightsPageStore.widgetKind)
                    // The shared prompt cuts its message at the largest text sizes.
                    .dynamicTypeSize(...LightsDrawing.largestHeaderType)
            } else {
                if let notice = panel.notice {
                    BeaconPanelNotice(message: notice, ink: Color(argb: look.heat), scale: drawing.noticeScale)
                        .dynamicTypeSize(...LightsDrawing.largestHeaderType)
                        .padding(.top, PanelMetrics.noticeGap * slot.growth)
                }
                tiles(drawing, controls)
                    .padding(.top, slot.sectionGap)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .padding(.horizontal, slot.horizontalPadding)
        .padding(.top, slot.topPadding)
        .padding(.bottom, slot.bottomPadding)
    }

    @ViewBuilder private func tiles(_ drawing: LightsDrawing, _ controls: LightsRoomControls) -> some View {
        if let body = drawing.plan.body {
            let panel = drawing.plan.panel
            HStack(alignment: .top, spacing: drawing.slot.gap) {
                grid(panel.tiles, body, drawing.slot, controls)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                if panel.pageCount > 1 {
                    GeometryReader { geometry in
                        LightsRoomPager(page: panel.page, pageCount: panel.pageCount, height: geometry.size.height, metrics: drawing.metrics,
                                        ink: Color(argb: look.ink), controls: controls)
                    }
                    .frame(width: drawing.metrics.pagerKey)
                }
            }
        }
    }

    private func grid(_ tiles: [LightsRoomTile], _ body: LightsRoomBody, _ slot: LightsSlot, _ controls: LightsRoomControls) -> some View {
        let block = body.tiles.map(\.height).max() ?? 0
        return VStack(alignment: .leading, spacing: slot.gap) {
            ForEach(Array(stride(from: 0, to: tiles.count, by: body.columns)), id: \.self) { start in
                HStack(spacing: slot.gap) {
                    ForEach(start..<min(start + body.columns, tiles.count), id: \.self) { index in
                        LightsRoomTileView(tile: tiles[index], text: body.tiles[index], block: block, size: body.cell, slot: slot, look: look,
                                           controls: controls)
                    }
                }
            }
        }
    }
}
