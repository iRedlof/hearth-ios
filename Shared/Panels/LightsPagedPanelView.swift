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
    @Environment(\.dynamicTypeSize) private var dynamicType

    private var look: BeaconLook { beaconLook(cardStyle) }
    private var ink: Color { Color(argb: look.ink) }

    var body: some View {
        let slot = LightsSlot(size: panelSize)
        // The body's width, so its notice is measured as drawn (QA-154).
        GeometryReader { geometry in
            content(slot: slot, width: geometry.size.width, height: geometry.size.height)
        }
        .padding(.horizontal, slot.horizontalPadding)
        .padding(.top, slot.topPadding)
        .padding(.bottom, slot.bottomPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(CardSurfaceView(look.body))
    }

    /// QA-154 / F-106g: the notice as it fits, measured as drawn: its long forms only while a page
    /// of tiles still fits under it, else its short form; with no room for the tiles even then, the
    /// tiles give way (`showsTiles`).
    private func noticePlan(_ notice: String, slot: LightsSlot, width: CGFloat,
                            height: CGFloat) -> (fit: PanelNoticeFit?, showsTiles: Bool) {
        let measure = PanelTextMeasurer(textScale: textScale, dynamicType: dynamicType)
        let left = height - headerMeasure(slot).height(width: width) - PanelMetrics.noticeGap * slot.growth - slot.sectionGap
        let least = gridMinimum(slot: slot, measure: measure)
        func room(_ fit: PanelNoticeFit) -> CGFloat { left - BeaconPanelNotice.height(fit, measure: measure) }
        let fits: (Int, Int) -> Bool = { step, lines in
            room(PanelNoticeFit(step: step, lines: Array(repeating: "", count: lines))) >= least
        }
        if let fit = BeaconPanelNotice.fit(notice, width: width, measure: measure, fits: fits) { return (fit, true) }
        let short = BeaconPanelNotice.fit(notice, width: width, measure: measure) { step, _ in
            PanelNoticeStep.all[step].form == .short
        }
        return (short, false)
    }

    private func headerMeasure(_ slot: LightsSlot) -> LightsHeaderMeasure {
        LightsHeaderMeasure(panel: panel, showsFreshness: panel.prompt?.keyOnly != true, slot: slot, textScale: textScale,
                            dynamicType: dynamicType, smallPrint: cardStyle.smallPrint)
    }

    /// A page of tiles at its least: each row as tall as a tile's state line and name as drawn
    /// (`LightsTile`), or the pager's keys and dot, the taller.
    private func gridMinimum(slot: LightsSlot, measure: PanelTextMeasurer) -> CGFloat {
        let state = max(slot.tileDisk, measure.lineHeight(token: .caption, weight: .regular))
        let tile = 2 * slot.tileVerticalPadding + state + slot.tileLineGap + measure.lineHeight(token: .footnote, weight: .bold)
        let tiles = CGFloat(slot.rows) * tile + CGFloat(max(slot.rows - 1, 0)) * slot.gap
        let pager = 2 * slot.pagerKey + 2 * LightsMetrics.pagerDotsMinimumGap * slot.growth
            + LightsMetrics.pagerDotSize * LightsMetrics.pagerCurrentDotStretch * slot.growth
        return max(tiles, pager)
    }

    private func content(slot: LightsSlot, width: CGFloat, height: CGFloat) -> some View {
        let plan = panel.notice.map { noticePlan($0, slot: slot, width: width, height: height) }
        return VStack(alignment: .leading, spacing: 0) {
            // Not set up: nothing to check yet, so no stamp and no reload.
            // F-108d: measured in its width, as tall as it draws (never less than its slot).
            LightsHeader(panel: panel, showsFreshness: panel.prompt?.keyOnly != true, slot: slot, look: look, width: width)
                .frame(height: headerMeasure(slot).height(width: width))
            if let prompt = shownPrompt {
                BeaconPanelPrompt(prompt: prompt, look: look, kind: LightsPageStore.widgetKind)
            } else {
                // QA-154: the full notice on at most two lines while the tiles still fit, else its
                // short form; never "…".
                if let notice = panel.notice, let fit = plan?.fit {
                    BeaconPanelNotice(message: notice, ink: Color(argb: look.heat), fit: fit)
                        .padding(.top, PanelMetrics.noticeGap * slot.growth)
                }
                Spacer(minLength: 0).frame(height: slot.sectionGap)
                if plan?.showsTiles != false {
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
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// What stands in for the tiles. There is no rail to carry the message, so a prompt that is
    /// "key only" on the two-panel cards ("Connect Home Assistant") shows its message here too.
    private var shownPrompt: PanelPrompt? {
        if let prompt = panel.prompt { return PanelPrompt(message: prompt.message, action: prompt.action) }
        return panel.empty.map { PanelPrompt(message: $0, action: nil) }
    }
}

/// One page of tiles in fixed-size cells, top-aligned: a short last page keeps its cells
/// cell-sized. Each live tile toggles its light (`LightToggleIntent`); a last-known one takes no tap, nor does one
/// still waiting for Home Assistant, until it answers or the wait runs out (`lightsRedrawDates`).
private struct LightsTileGrid: View {
    let panel: LightsPagedPanel
    let slot: LightsSlot
    let size: CGSize
    let look: BeaconLook
    @Environment(\.cardTextScale) private var textScale
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.drawsKeysOnly) private var drawsKeysOnly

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
        if drawsKeysOnly {
            tile
        } else if tile.tile.live && !tile.pending {
            Button(intent: LightToggleIntent(tile.tile.id, on: tile.tile.turnOn, drawn: drawn)) { tile }.buttonStyle(.plain)
        } else {
            tile
        }
    }
}
