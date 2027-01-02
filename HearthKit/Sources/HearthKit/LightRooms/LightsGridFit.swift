import CoreGraphics
import Foundation

/// The open view's cells as fitted: how many, how large, and every tile's words.
public struct LightsRoomBody: Equatable, Sendable {
    public let columns: Int
    public let cell: CGSize
    public let tiles: [LightsTileText]
}

/// Chooses the grid. One is used for every page of a view, and it depends on what the tiles could say, not on what they
/// say now: nothing moves under a thumb when a light waits, fails or gets old.
struct LightsGridFit {
    private struct Grid {
        let columns: Int, rows: Int
        var count: Int { columns * rows }
        init(_ columns: Int, _ rows: Int) { self.columns = columns; self.rows = rows }
    }

    struct Choice {
        let perPage: Int, columns: Int, cell: CGSize
        let names: [String: LightsFittedText]
    }

    private static let roomGrids = [Grid(4, 2), Grid(3, 2), Grid(2, 2), Grid(4, 1), Grid(3, 1), Grid(2, 1), Grid(1, 1)]
    private static let lightGrids = [Grid(3, 2), Grid(2, 2), Grid(3, 1), Grid(2, 1), Grid(1, 1)]

    let content: LightsRoomContent
    let area: CGSize
    let metrics: LightsRoomMetrics
    let measured: LightsMeasured
    /// The least height page keys are drawn in.
    let pagerHeight: CGFloat

    private var fit: LightsTileFit { LightsTileFit(metrics: metrics, measured: measured) }

    /// The first grid that fits, the one with the most cells first. The last resort is one cell whose words break across lines.
    func choice() -> Choice? {
        let cells = content.plannedCells, count = LightsRoomContent.plannedCount(cells)
        for grid in content.place.view == .rooms ? Self.roomGrids : Self.lightGrids {
            if let choice = build(grid, cells, count, splits: false) { return choice }
        }
        return build(Grid(1, 1), cells, count, splits: true)
    }

    func body(_ choice: Choice, _ panel: LightsRoomPanel) -> LightsRoomBody {
        // "was 1 on" and "was off" have one size, on all pages: the smallest that any of them needs.
        let shared = content.oldRoomTiles.map { text($0, choice).reading.scale }.min()
        return LightsRoomBody(columns: choice.columns, cell: choice.cell, tiles: panel.tiles.map { tile in
            let fitted = text(tile, choice)
            return shared.map { fit.text(fitted, of: tile, readingAtMost: $0) } ?? fitted
        })
    }

    private func text(_ tile: LightsRoomTile, _ choice: Choice) -> LightsTileText {
        fit.text(tile, name: choice.names[tile.id] ?? LightsFittedText(text: "", scale: 1), size: choice.cell)
    }

    private func build(_ grid: Grid, _ cells: [LightCell], _ count: Int, splits: Bool) -> Choice? {
        let isPaged = count > grid.count
        guard !isPaged || area.height >= pagerHeight else { return nil }
        let width = area.width - (isPaged ? metrics.pagerKey + metrics.gap : 0)
        let cell = CGSize(width: (width - CGFloat(grid.columns - 1) * metrics.gap) / CGFloat(grid.columns),
                          height: (area.height - CGFloat(grid.rows - 1) * metrics.gap) / CGFloat(grid.rows))
        let settled = cells.map(content.settledTile)
        let words = Dictionary(zip(settled.map(\.id), zip(cells, settled).map { possibleWords($0, $1) }), uniquingKeysWith: { first, _ in first })
        guard let names = fit.names(settled, words: { words[$0.id] ?? [$0.readings] }, size: cell, splits: splits) else { return nil }
        return Choice(perPage: grid.count, columns: grid.columns, cell: cell,
                      names: Dictionary(zip(settled.map(\.id), names), uniquingKeysWith: { first, _ in first }))
    }

    /// Everything a cell may come to say while the grid stays. "Offline" for a light needs less than "Turning off".
    private func possibleWords(_ cell: LightCell, _ tile: LightsRoomTile) -> [[String]] {
        let states: [[String]] = switch cell {
        case .light: [["Turning off"], ["was off"], ["100%"]]
        case .room(let room):
            [true, false].map { LightsRoomTiles.counts(room.lights.count + room.offline.count, isLive: $0) } + [["was off"], [LightsRoomCopy.offline]]
        case .offline: []
        }
        return [tile.readings] + states
    }
}
