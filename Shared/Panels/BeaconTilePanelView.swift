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
            BeaconPanelBody(title: title, kind: kind, checked: panel.checked, notice: panel.notice,
                            prompt: panel.prompt) {
                VStack(alignment: .leading, spacing: PanelMetrics.sectionGap) {
                    // The body's width fits each layout's text in code; `ViewThatFits` then only
                    // weighs a handful of plain grids (TestFlight 80: a fan-out of text candidates took
                    // the extension past its memory limit).
                    GeometryReader { geometry in
                        let measure = PanelTextMeasurer(textScale: textScale, dynamicType: dynamicType)
                        ViewThatFits(in: .vertical) {
                            ForEach(panelSize.tileChoices, id: \.self) { grid($0, width: geometry.size.width, measure: measure) }
                        }
                    }
                    // F-106a: a read that partly answered keeps every tile; its fix key sits in the
                    // footer slot, under the tiles (the grid fits the height left above it).
                    if let fix = panel.fix { BeaconFixKey(action: fix, kind: kind) }
                }
            }
        }
    }

    private func grid(_ fit: PanelTileFit, width: CGFloat, measure: PanelTextMeasurer) -> some View {
        let page = panelPage(panel.tiles, limit: fit.tileLimit)
        let shown = panelShownTiles(page.shown)
        let gap = PanelMetrics.gridSpacing * growth
        let inner = (width - gap) / CGFloat(PanelLimits.tileColumns) - 2 * PanelMetrics.tileHorizontalPadding * growth
        // Compact tiles set the state line beside the glyph.
        let slot = fit.roomy ? inner : inner - (PanelMetrics.tileDiskSize + PanelMetrics.tileGlyphGap) * growth
        let names = shown.map { panelFittedText($0.name, width: inner, lines: PanelMetrics.tileNameLines, measure: measure.name) }
        let readings = panelReadingPlan(shown.map(\.readingLines), slotWidth: slot,
                                        scales: PanelMetrics.readingScales, measure: measure.reading)
        let drawn = Dictionary(shown.indices.map { (shown[$0].id, ($0, names[$0], readings.lines[$0])) },
                               uniquingKeysWith: { first, _ in first })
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
