import SwiftUI
import HearthKit

/// Tiles in rows of two. An odd last tile keeps its half of the row, as pictured.
struct BeaconTileGrid<Cell: View>: View {
    let tiles: [PanelTile]
    /// At least this many rows share the height; the ones no tile needs stay empty.
    var rows: Int = 0
    @ViewBuilder let cell: (PanelTile) -> Cell
    @Environment(\.panelSize) private var panelSize

    private var tileRows: [[PanelTile]] { panelRows(tiles, columns: PanelLimits.tileColumns) }

    var body: some View {
        VStack(spacing: PanelMetrics.gridSpacing * panelSize.growth) {
            ForEach(Array(tileRows.enumerated()), id: \.offset) { _, row in
                // The rows share the body's height, so the grid fills it to the foot.
                HStack(alignment: .top, spacing: PanelMetrics.gridSpacing * panelSize.growth) {
                    ForEach(row) { cell($0) }
                    ForEach(row.count..<PanelLimits.tileColumns, id: \.self) { _ in emptyCell }
                }
                .frame(maxHeight: .infinity)
            }
            ForEach(tileRows.count..<max(rows, tileRows.count), id: \.self) { _ in
                Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityHidden(true)
            }
        }
    }

    /// Holds a column's width without adding any height to its row.
    private var emptyCell: some View {
        Color.clear.frame(maxWidth: .infinity).frame(height: 0).accessibilityHidden(true)
    }
}
