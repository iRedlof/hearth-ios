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

/// A tile-grid two-panel widget (Quick actions, Favourites) drawn from its `TilePanel`.
/// `intent` is the command a live tile sends; a tile that is not live is drawn but takes no tap.
///
/// The grid is planned once in code (`panelTilePlan`, F-108 / F-100): each tile stacked only if
/// it fits at the drawn line heights, else compact; then the names step down together, then a name
/// that still doesn't fit takes its first word, then fewer tiles, then a tile is dropped; "+N more"
/// for what is left out. No layout is offered to `ViewThatFits`, and every line is drawn in a
/// frame of its planned height, so what was measured is what is drawn: never clipped, never "…".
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

    /// The tile's fixed parts at the card's growth, as `BeaconPanelTile` draws them.
    private var geometry: PanelTileGeometry {
        PanelTileGeometry(gap: PanelMetrics.gridSpacing * growth,
                          horizontalPadding: PanelMetrics.tileHorizontalPadding * growth,
                          verticalPadding: PanelMetrics.tileVerticalPadding * growth,
                          glyph: PanelMetrics.tileDiskSize * growth, glyphGap: PanelMetrics.tileGlyphGap * growth,
                          glyphBottomGap: PanelMetrics.tileGlyphBottomGap * growth,
                          lineGap: PanelMetrics.tileLineGap * growth, moreGap: PanelMetrics.moreGap)
    }

    var body: some View {
        BeaconTwoPanel {
            BeaconStatusRail(panel.rail, compactGlyph: true)
        } surface: {
            BeaconPanelBody(title: title, kind: kind, checked: panel.checked, notice: panel.notice,
                            prompt: panel.prompt) {
                GeometryReader { proxy in
                    let measure = PanelTextMeasurer(textScale: textScale, dynamicType: dynamicType)
                    let plan = panelTilePlan(panel.tiles, grids: panelSize.tileGrids, size: proxy.size,
                                             geometry: geometry, measure: measure.tileMeasure,
                                             readingScales: PanelMetrics.readingScales,
                                             keepsRows: panelSize == .large)
                    grid(plan)
                }
            }
        }
    }

    private func grid(_ plan: PanelTilePlan) -> some View {
        let rows = panelRows(plan.tiles, columns: plan.grid.columns)
        return VStack(alignment: .leading, spacing: PanelMetrics.moreGap) {
            VStack(spacing: geometry.gap) {
                ForEach(0..<plan.rows, id: \.self) { row in
                    HStack(alignment: .top, spacing: geometry.gap) {
                        let cells = row < rows.count ? rows[row] : []
                        ForEach(cells, id: \.tile.id) { cell($0, plan: plan) }
                        ForEach(cells.count..<plan.grid.columns, id: \.self) { _ in
                            Color.clear.frame(maxWidth: .infinity).accessibilityHidden(true)
                        }
                    }
                    .frame(height: plan.rowHeight)
                }
            }
            if let more = plan.moreLabel {
                BeaconPanelMore(label: more, opensSettings: true, ink: Color(argb: look.ink), kind: kind)
                    .frame(height: plan.moreLineHeight)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private func cell(_ planned: PanelPlannedTile, plan: PanelTilePlan) -> some View {
        let label = BeaconPanelTile(planned: planned, nameToken: PanelTextMeasurer.tileNameToken(plan.nameStep),
                                    nameLineHeight: plan.nameLineHeight, readingScale: plan.readingScale,
                                    readingLineHeight: plan.readingLineHeight, shape: shape, look: look)
        if planned.tile.live {
            Button(intent: intent(planned.tile)) { label }.buttonStyle(.plain)
        } else {
            label
        }
    }
}
