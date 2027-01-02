import SwiftUI
import AppIntents
import HearthKit

/// The Lights widget without a rail (the owner-approved mock, tiles with the lights that are on
/// first and a right-edge pager): the header, then one page of tiles beside ▲ dots ▼. In place of
/// the tiles it shows the prompt (not set up, checking, none found) or "No lights to show"; after
/// a failed read the notice sits over the last-known tiles.
///
/// No layout is offered to `ViewThatFits`: the page holds a fixed number of tiles and each name
/// and state line is fitted once in code (#180).
struct LightsPagedPanelView: View {
    let panel: LightsPagedPanel
    @Environment(\.cardStyle) private var cardStyle
    @Environment(\.panelSize) private var panelSize
    @Environment(\.cardTextScale) private var textScale

    private var look: BeaconLook { beaconLook(cardStyle) }
    private var ink: Color { Color(argb: look.ink) }

    var body: some View {
        let slot = LightsSlot(size: panelSize)
        VStack(alignment: .leading, spacing: 0) {
            // Not set up: nothing to check yet, so no stamp and no reload.
            LightsHeader(panel: panel, showsFreshness: panel.prompt?.keyOnly != true, slot: slot, look: look)
                .frame(height: slot.headerHeight)
            if let prompt = shownPrompt {
                BeaconPanelPrompt(prompt: prompt, look: look, kind: LightsPageStore.widgetKind)
            } else {
                if let notice = panel.notice {
                    BeaconPanelNotice(message: notice, ink: Color(argb: look.heat))
                        .padding(.top, PanelMetrics.noticeGap * slot.growth)
                }
                Spacer(minLength: 0).frame(height: slot.sectionGap)
                HStack(alignment: .top, spacing: slot.gap) {
                    GeometryReader { geometry in
                        LightsTileGrid(panel: panel, slot: slot, size: geometry.size, look: look)
                    }
                    LightsEdgePager(page: panel.page, pageCount: panel.pageCount, drawn: panel.drawn,
                                    slot: slot, ink: ink)
                        .frame(width: slot.pagerKey)
                }
                .frame(maxHeight: .infinity)
            }
        }
        .padding(.horizontal, slot.horizontalPadding)
        .padding(.top, slot.topPadding)
        .padding(.bottom, slot.bottomPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(CardSurfaceView(look.body))
    }

    /// What stands in for the tiles. There is no rail to carry the message, so a prompt that is
    /// "key only" on the two-panel cards ("Connect Home Assistant") shows its message here too.
    private var shownPrompt: PanelPrompt? {
        if let prompt = panel.prompt { return PanelPrompt(message: prompt.message, action: prompt.action) }
        return panel.empty.map { PanelPrompt(message: $0, action: nil) }
    }
}

/// One page of tiles in fixed-size cells, top-aligned: a short last page keeps its cells
/// cell-sized. Each live tile toggles its light (`LightToggleIntent`); a last-known one takes no tap.
private struct LightsTileGrid: View {
    let panel: LightsPagedPanel
    let slot: LightsSlot
    let size: CGSize
    let look: BeaconLook
    @Environment(\.cardTextScale) private var textScale
    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        let measure = PanelTextMeasurer(textScale: textScale, dynamicType: dynamicType)
        let tileWidth = slot.tileWidth(gridWidth: size.width)
        let cellHeight = slot.tileHeight(gridHeight: size.height)
        let lineHeight = measure.nameLineHeight
        let lines = slot.tileNameLines(tileHeight: cellHeight, lineHeight: lineHeight)
        let nameWidth = slot.nameWidth(tileWidth: tileWidth)
        let tiles = panel.tiles, drawn = panel.drawn.encoded
        let names = tiles.map { panelFittedText($0.name, width: nameWidth, lines: lines, measure: measure.name) }
        let readings = panelReadingPlan(tiles.map(\.readingLines), slotWidth: slot.readingWidth(tileWidth: tileWidth),
                                        scales: PanelMetrics.readingScales, measure: measure.reading)
        VStack(spacing: slot.gap) {
            ForEach(Array(stride(from: 0, to: tiles.count, by: slot.columns)), id: \.self) { start in
                HStack(spacing: slot.gap) {
                    ForEach(start..<min(start + slot.columns, tiles.count), id: \.self) { index in
                        cell(LightsTile(tile: tiles[index], name: names[index], reading: readings.lines[index],
                                        readingScale: readings.scale, nameLines: lines, lineHeight: lineHeight,
                                        cellHeight: cellHeight, pending: panel.pending.contains(tiles[index].id),
                                        slot: slot, look: look), drawn: drawn)
                    }
                    ForEach(0..<max(0, start + slot.columns - tiles.count), id: \.self) { _ in
                        Color.clear.frame(maxWidth: .infinity)
                    }
                }
                .frame(height: cellHeight)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    @ViewBuilder private func cell(_ tile: LightsTile, drawn: String) -> some View {
        if tile.tile.live {
            Button(intent: LightToggleIntent(tile.tile.id, on: tile.tile.turnOn, drawn: drawn)) { tile }.buttonStyle(.plain)
        } else {
            tile
        }
    }
}
