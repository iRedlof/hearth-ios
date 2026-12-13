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

    private var look: BeaconLook { beaconLook(cardStyle) }

    var body: some View {
        BeaconTwoPanel {
            BeaconStatusRail(panel.rail, compactGlyph: true)
        } surface: {
            BeaconPanelBody(title: title, kind: kind, checked: panel.checked, notice: panel.notice,
                            prompt: panel.prompt) {
                ViewThatFits(in: .vertical) {
                    ForEach(panelSize.tileChoices, id: \.self) { grid($0) }
                }
            }
        }
    }

    private func grid(_ fit: PanelTileFit) -> some View {
        let page = panelPage(panel.tiles, limit: fit.tileLimit)
        let shown = panelShownTiles(page.shown)
        let lines = panelShortestLines(shown)
        return VStack(alignment: .leading, spacing: PanelMetrics.moreGap) {
            // Large: the grid keeps all its rows, so a few tiles stay tile-sized, never stretched.
            BeaconTileGrid(tiles: shown, rows: panelSize == .large ? fit.rows : 0) {
                cell($0, roomy: fit.roomy, pageLines: lines)
            }
            if let more = page.moreLabel {
                BeaconPanelMore(label: more, opensSettings: true, ink: Color(argb: look.ink))
            }
        }
    }

    @ViewBuilder private func cell(_ tile: PanelTile, roomy: Bool, pageLines: [String]) -> some View {
        if tile.live {
            Button(intent: intent(tile)) { label(tile, roomy: roomy, pageLines: pageLines) }.buttonStyle(.plain)
        } else {
            label(tile, roomy: roomy, pageLines: pageLines)
        }
    }

    @ViewBuilder private func label(_ tile: PanelTile, roomy: Bool, pageLines: [String]) -> some View {
        BeaconPanelTile(tile: tile, pageLines: pageLines, roomy: roomy, shape: shape, look: look)
    }
}
