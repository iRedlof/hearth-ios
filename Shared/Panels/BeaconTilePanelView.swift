import SwiftUI
import AppIntents
import HearthKit

/// How a tile-grid widget draws its tiles.
enum BeaconTileShape {
    /// A switch: its glyph in a disk, filled light while on (Lights, Favourites).
    case tile
    /// An action: its own bare glyph, and when it last ran (Quick actions).
    case chip
}

/// A tile-grid two-panel widget (Lights, Quick actions, Favourites) drawn from its `TilePanel`.
/// `intent` is the command a live tile sends; a tile that is not live is drawn but takes no tap.
///
/// The grid fits the height it is given: all four tiles as pictured, then all four in the shorter
/// form, then a single row (`PanelTileFit`), with "+N more" for what is left out.
struct BeaconTilePanelView<Intent: AppIntent>: View {
    let panel: TilePanel
    let title: String
    let kind: String
    let shape: BeaconTileShape
    let intent: (PanelTile) -> Intent
    @Environment(\.cardStyle) private var cardStyle
    @Environment(\.panelSize) private var panelSize
    @Environment(\.cardTextScale) private var textScale
    @Environment(\.dynamicTypeSize) private var dynamicType

    private var look: BeaconLook { beaconLook(cardStyle) }
    private var growth: CGFloat { panelSize.growth }

    var body: some View {
        BeaconTwoPanel {
            BeaconStatusRail(panel.rail, compactGlyph: true)
        } surface: {
            // A partial read's notice sits in the footer, directly above its fix key (Android M5);
            // without a key, at the top of the body. Either way it is planned with the grid here.
            BeaconPanelBody(title: title, kind: kind, checked: panel.checked, notice: nil, prompt: panel.prompt) {
                // Measured, never tried in `ViewThatFits` (F-100/F-111b): the grid's and the
                // footer's heights come from the fonts as drawn, and the first layout that fits the
                // body's height is drawn (`panelTileFit`, `panelTileFooterFit`).
                GeometryReader { geometry in
                    let measure = PanelTextMeasurer(textScale: textScale, dynamicType: dynamicType)
                    let width = geometry.size.width
                    if let fix = panel.fix {
                        let plan = footerPlan(height: geometry.size.height, width: width, measure: measure)
                        VStack(alignment: .leading, spacing: 0) {
                            if let fit = plan.tiles {
                                grid(fit, width: width, measure: measure)
                                Spacer(minLength: PanelMetrics.sectionGap)
                            } else {
                                Spacer(minLength: 0)
                            }
                            footer(fix, step: plan.notice, width: width, measure: measure)
                        }
                    } else if let notice = panel.notice {
                        // QA-154: the full notice only while the grid still fits, then its short
                        // form, then the rows give way; never "…".
                        let plan = noticePlan(height: geometry.size.height, width: width, measure: measure, key: false)
                        VStack(alignment: .leading, spacing: PanelMetrics.sectionGap) {
                            if let step = plan.notice, let lines = noticeLines(step, width: width, measure: measure) {
                                BeaconPanelNotice(message: notice, ink: Color(argb: look.heat),
                                                  fit: PanelNoticeFit(step: step, lines: lines))
                            }
                            if let fit = plan.tiles { grid(fit, width: width, measure: measure) }
                        }
                    } else {
                        grid(panelTileFit(available: geometry.size.height, fits: panelSize.tileChoices) {
                            gridHeight($0, width: width, measure: measure)
                        }, width: width, measure: measure)
                    }
                }
            }
        }
    }

    // MARK: F-106b / QA-154: a partial read's notice, planned with the grid

    /// The notice's lines at `step` (`PanelNoticeStep.all`), broken between whole words as drawn
    /// beside its glyph; nil when the step can't draw it on its lines (the full form past two, the
    /// short form past one).
    private func noticeLines(_ step: Int, width: CGFloat, measure: PanelTextMeasurer) -> [String]? {
        guard let notice = panel.notice else { return nil }
        let form = PanelNoticeStep.all[step]
        let text = panelNoticeText(notice, form.form)
        let room = max(width - BeaconPanelNotice.leading(measure: measure, scale: form.scale), 1)
        return panelWholeWordLines(text, width: room, lines: form.lines) {
            measure.width($0, token: .caption, weight: .regular, scale: form.scale)
        }
    }

    /// The notice above its fix key, in the footer slot; the key alone when nothing else fits.
    private func footer(_ fix: PanelAction, step: Int?, width: CGFloat, measure: PanelTextMeasurer) -> some View {
        VStack(alignment: .leading, spacing: PanelMetrics.noticeGap) {
            if let step, let notice = panel.notice, let lines = noticeLines(step, width: width, measure: measure) {
                BeaconPanelNotice(message: notice, ink: Color(argb: look.heat), fit: PanelNoticeFit(step: step, lines: lines))
            }
            // F-108d: its label, then its short label, measured; never "…".
            BeaconFixKey(action: fix, kind: kind, width: width, measure: measure)
        }
    }

    private func footerPlan(height: CGFloat, width: CGFloat, measure: PanelTextMeasurer) -> PanelTileFooterFit {
        noticePlan(height: height, width: width, measure: measure, key: true)
    }

    /// The grid and the notice's step that fit the body: the notice shortens with the fullest grid,
    /// then the rows drop (`panelTileFooterFit`). With a key the footer holds the notice and the
    /// key; without one, the notice alone.
    private func noticePlan(height: CGFloat, width: CGFloat, measure: PanelTextMeasurer, key: Bool) -> PanelTileFooterFit {
        panelTileFooterFit(available: height, fits: panelSize.tileChoices, gap: PanelMetrics.sectionGap,
                           noticeSteps: panel.notice == nil ? 0 : PanelNoticeStep.all.count,
                           gridHeight: { gridHeight($0, width: width, measure: measure) },
                           footerHeight: { footerHeight(step: $0, width: width, measure: measure, key: key) })
    }

    /// The footer as drawn: the notice's lines at its step, and the key below it when there is
    /// one; nil when the step can't be drawn on its lines.
    private func footerHeight(step: Int?, width: CGFloat, measure: PanelTextMeasurer, key: Bool) -> CGFloat? {
        let keyRoom = key ? PanelMetrics.keyHeight : 0
        guard let step else { return keyRoom }
        guard let lines = noticeLines(step, width: width, measure: measure) else { return nil }
        let notice = BeaconPanelNotice.height(PanelNoticeFit(step: step, lines: lines), measure: measure)
        return notice + (key ? PanelMetrics.noticeGap + keyRoom : 0)
    }

    // MARK: The grid, measured as drawn

    /// The tiles a layout draws, their names and state lines as fitted, and its "+N more".
    private struct GridText {
        let shown: [PanelTile]
        let names: [String]
        let readings: [String]
        let readingScale: CGFloat
        let moreLabel: String?
    }

    private func gridText(_ fit: PanelTileFit, width: CGFloat, measure: PanelTextMeasurer) -> GridText {
        let page = panelPage(panel.tiles, limit: fit.tileLimit)
        let shown = panelShownTiles(page.shown)
        let gap = PanelMetrics.gridSpacing * growth
        let inner = (width - gap) / CGFloat(PanelLimits.tileColumns) - 2 * PanelMetrics.tileHorizontalPadding * growth
        // Compact tiles set the state line beside the glyph.
        let slot = fit.roomy ? inner : inner - (PanelMetrics.tileDiskSize + PanelMetrics.tileGlyphGap) * growth
        let names = shown.map { panelFittedText($0.name, width: inner, lines: PanelMetrics.tileNameLines, measure: measure.name) }
        let readings = panelReadingPlan(shown.map(\.readingLines), slotWidth: slot,
                                        scales: PanelMetrics.readingScales, measure: measure.reading)
        return GridText(shown: shown, names: names, readings: readings.lines, readingScale: readings.scale,
                        moreLabel: page.moreLabel)
    }

    /// The grid's height as `BeaconPanelTile` and `BeaconTileGrid` draw it: each row as tall as its
    /// tallest tile, the rows' gaps, and "+N more" under them.
    private func gridHeight(_ fit: PanelTileFit, width: CGFloat, measure: PanelTextMeasurer) -> CGFloat {
        let text = gridText(fit, width: width, measure: measure)
        let nameLine = measure.lineHeight(token: .footnote, weight: .bold)
        let readingLine = measure.lineHeight(token: .caption, weight: .regular, scale: text.readingScale)
        let lineGap = PanelMetrics.tileLineGap * growth
        let disk = PanelMetrics.tileDiskSize * growth
        func tileHeight(_ index: Int) -> CGFloat {
            let nameLines = CGFloat(text.names[index].split(separator: "\n", omittingEmptySubsequences: false).count)
            let hasReading = !text.readings[index].isEmpty
            let content = fit.roomy
                ? disk + PanelMetrics.tileGlyphBottomGap * growth + lineGap + nameLines * nameLine
                    + (hasReading ? lineGap + readingLine : 0)
                : max(disk, hasReading ? readingLine : 0) + lineGap + nameLines * nameLine
            return content + 2 * PanelMetrics.tileVerticalPadding * growth
        }
        let rows = panelRows(Array(text.shown.indices), columns: PanelLimits.tileColumns)
        let gridGap = PanelMetrics.gridSpacing * growth
        let tiles = rows.map { $0.map(tileHeight).max() ?? 0 }.reduce(0, +) + CGFloat(max(rows.count - 1, 0)) * gridGap
        let more = text.moreLabel == nil ? 0 : PanelMetrics.moreGap + measure.lineHeight(token: .caption, weight: .regular)
        return (tiles + more).rounded(.up)
    }

    private func grid(_ fit: PanelTileFit, width: CGFloat, measure: PanelTextMeasurer) -> some View {
        let text = gridText(fit, width: width, measure: measure)
        let shown = text.shown
        let drawn = Dictionary(shown.indices.map { (shown[$0].id, ($0, text.names[$0], text.readings[$0])) },
                               uniquingKeysWith: { first, _ in first })
        let readings = (scale: text.readingScale, lines: text.readings)
        let page = (moreLabel: text.moreLabel, shown: shown)
        return VStack(alignment: .leading, spacing: PanelMetrics.moreGap) {
            // Large: the grid keeps all its rows, so a few tiles stay tile-sized, never stretched.
            BeaconTileGrid(tiles: shown, rows: panelSize == .large ? fit.rows : 0) { tile in
                let text = drawn[tile.id]
                cell(tile, name: text?.1 ?? tile.name, reading: text?.2 ?? tile.reading,
                     readingScale: readings.scale, roomy: fit.roomy)
            }
            if let more = page.moreLabel {
                BeaconPanelMore(label: more, opensSettings: true, ink: Color(argb: look.ink), kind: kind)
            }
        }
    }

    @ViewBuilder private func cell(_ tile: PanelTile, name: String, reading: String, readingScale: CGFloat,
                                   roomy: Bool) -> some View {
        let label = BeaconPanelTile(tile: tile, name: name, reading: reading, readingScale: readingScale,
                                    roomy: roomy, shape: shape, look: look)
        if tile.live {
            Button(intent: intent(tile)) { label }.buttonStyle(.plain)
        } else {
            label
        }
    }
}

