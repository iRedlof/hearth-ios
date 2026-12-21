import CoreGraphics

/// The tile plan of a small Favourites / Quick actions card (F-108, F-95/F-95a, F-100), decided in
/// code at the heights the tiles are drawn at, never estimated and never by `ViewThatFits`:
///
/// 1. **Layout first.** Each tile is drawn stacked (glyph over name over state) only if that fits
///    its row at the drawn line heights, else compact (the state beside the glyph).
/// 2. **Names step down together**, by at most one step (`PanelTileNameStep`).
/// 3. **A name that still doesn't fit** (its width, or its row's height) is shortened to its first
///    whole word (that name only).
/// 4. **Fewer tiles**: fewer rows when the height can't hold them; then one column (wider tiles),
///    two rows, then one, the first N in the owner's order, and "+N more".
/// 5. **A tile that still doesn't fit is dropped** (counted in "+N more"; the rail still counts it).
///
/// Never clipped, never "…", never an icon without its name. The view draws exactly this plan,
/// each line in a frame of its planned height, so measured equals drawn.

/// One grid a tile card may draw.
public struct PanelTileGrid: Sendable, Equatable, Hashable {
    public let columns: Int
    public let rows: Int
    public var capacity: Int { columns * rows }
    public init(columns: Int, rows: Int) { self.columns = columns; self.rows = rows }
}

public extension PanelSize {
    /// F-108's order of grids: two columns with the most rows the size has first (fewer rows when
    /// the height can't hold them), then one column of two rows, then one.
    var tileGrids: [PanelTileGrid] {
        var rows: [Int] = []
        for fit in tileChoices where !rows.contains(fit.rows) { rows.append(fit.rows) }
        return rows.map { PanelTileGrid(columns: PanelLimits.tileColumns, rows: $0) }
            + [PanelTileGrid(columns: 1, rows: 2), PanelTileGrid(columns: 1, rows: 1)]
    }
}

/// A tile name's size: as designed, or the one step smaller every name takes together.
public enum PanelTileNameStep: Int, Sendable, Equatable, CaseIterable {
    case full = 0
    case stepped = 1
}

/// The fixed parts around a tile's text, at the card's growth (`PanelMetrics` in points).
public struct PanelTileGeometry: Sendable, Equatable {
    public let gap: CGFloat
    public let horizontalPadding: CGFloat
    public let verticalPadding: CGFloat
    /// The glyph's disk (or an action glyph's box): as tall as it is wide.
    public let glyph: CGFloat
    /// Between a compact tile's glyph and its state line.
    public let glyphGap: CGFloat
    /// Under a stacked tile's glyph, before the name.
    public let glyphBottomGap: CGFloat
    /// Between a tile's rows (glyph row, name, state line).
    public let lineGap: CGFloat
    /// Above "+N more".
    public let moreGap: CGFloat

    public init(gap: CGFloat, horizontalPadding: CGFloat, verticalPadding: CGFloat, glyph: CGFloat, glyphGap: CGFloat,
                glyphBottomGap: CGFloat, lineGap: CGFloat, moreGap: CGFloat) {
        self.gap = gap; self.horizontalPadding = horizontalPadding; self.verticalPadding = verticalPadding
        self.glyph = glyph; self.glyphGap = glyphGap; self.glyphBottomGap = glyphBottomGap
        self.lineGap = lineGap; self.moreGap = moreGap
    }
}

/// The text as drawn: widths and line heights of the fonts the tile uses.
public struct PanelTileMeasure: Sendable {
    /// A name's width at a step.
    public let name: @Sendable (String, PanelTileNameStep) -> CGFloat
    /// One line of a name at a step.
    public let nameLineHeight: @Sendable (PanelTileNameStep) -> CGFloat
    /// A state line's width at a scale of its size.
    public let reading: @Sendable (String, CGFloat) -> CGFloat
    /// One state line at a scale.
    public let readingLineHeight: @Sendable (CGFloat) -> CGFloat
    /// "+N more".
    public let moreLineHeight: CGFloat

    public init(name: @escaping @Sendable (String, PanelTileNameStep) -> CGFloat,
                nameLineHeight: @escaping @Sendable (PanelTileNameStep) -> CGFloat,
                reading: @escaping @Sendable (String, CGFloat) -> CGFloat,
                readingLineHeight: @escaping @Sendable (CGFloat) -> CGFloat, moreLineHeight: CGFloat) {
        self.name = name; self.nameLineHeight = nameLineHeight; self.reading = reading
        self.readingLineHeight = readingLineHeight; self.moreLineHeight = moreLineHeight
    }
}

/// One tile as drawn.
public struct PanelPlannedTile: Sendable, Equatable {
    public let tile: PanelTile
    /// The name's lines, each whole words (the whole name, or its first word).
    public let nameLines: [String]
    /// The state line as drawn ("" for none).
    public let reading: String
    /// Glyph over name over state; false: the state beside the glyph.
    public let stacked: Bool
    /// The name was shortened to its first word (F-95a).
    public let shortened: Bool
    /// The tile's content height as drawn (paddings included); never more than the row's.
    public let height: CGFloat

    public var name: String { nameLines.joined(separator: "\n") }
}

/// What the card draws.
public struct PanelTilePlan: Sendable, Equatable {
    public let grid: PanelTileGrid
    /// Rows drawn, each `rowHeight` tall (a medium card's single row of two takes the body).
    public let rows: Int
    public let rowHeight: CGFloat
    public let columnWidth: CGFloat
    public let nameStep: PanelTileNameStep
    public let nameLineHeight: CGFloat
    public let readingScale: CGFloat
    public let readingLineHeight: CGFloat
    public let tiles: [PanelPlannedTile]
    /// Tiles left out: those past the grid, and any dropped (step 5).
    public let hiddenCount: Int
    public let moreLineHeight: CGFloat

    public var moreLabel: String? { hiddenCount > 0 ? "+\(hiddenCount) more" : nil }
    /// Everything the plan draws, top to bottom: the rows, their gaps and "+N more".
    public func drawnHeight(gap: CGFloat, moreGap: CGFloat) -> CGFloat {
        CGFloat(rows) * rowHeight + CGFloat(max(0, rows - 1)) * gap + (moreLabel == nil ? 0 : moreGap + moreLineHeight)
    }
}

/// The plan for `tiles` (in the owner's order) in a body of `size`. `keepsRows`: a large card keeps
/// every row of its grid (tiles stay tile-sized); a medium one lets a short page's rows take the body.
public func panelTilePlan(_ tiles: [PanelTile], grids: [PanelTileGrid], size: CGSize, geometry: PanelTileGeometry,
                          measure: PanelTileMeasure, readingScales: [CGFloat], keepsRows: Bool) -> PanelTilePlan {
    for grid in grids {
        let shown = panelShownTiles(Array(tiles.prefix(grid.capacity)))
        if let plan = panelTilePlan(shown, hidden: tiles.count - shown.count, grid: grid, size: size,
                                    geometry: geometry, measure: measure, readingScales: readingScales,
                                    keepsRows: keepsRows) {
            return plan
        }
    }
    // Step 5, in the fewest-tile grid: the first tiles (in order) that fit on their own; the rest dropped.
    let last = grids.last ?? PanelTileGrid(columns: 1, rows: 1)
    var kept: [PanelTile] = []
    for tile in tiles where kept.count < last.capacity {
        let trial = kept + [tile]
        if panelTilePlan(panelShownTiles(trial), hidden: tiles.count - trial.count, grid: last, size: size,
                         geometry: geometry, measure: measure, readingScales: readingScales, keepsRows: keepsRows) != nil {
            kept = trial
        }
    }
    let shown = panelShownTiles(kept)
    return panelTilePlan(shown, hidden: tiles.count - shown.count, grid: last, size: size, geometry: geometry,
                         measure: measure, readingScales: readingScales, keepsRows: keepsRows)
        ?? PanelTilePlan(grid: last, rows: 0, rowHeight: 0, columnWidth: 0, nameStep: .full,
                         nameLineHeight: measure.nameLineHeight(.full), readingScale: readingScales.first ?? 1,
                         readingLineHeight: measure.readingLineHeight(readingScales.first ?? 1), tiles: [],
                         hiddenCount: tiles.count, moreLineHeight: measure.moreLineHeight)
}

/// `shown` in `grid`, or nil when a tile doesn't fit at any name step (the caller tries fewer tiles).
private func panelTilePlan(_ shown: [PanelTile], hidden: Int, grid: PanelTileGrid, size: CGSize,
                           geometry g: PanelTileGeometry, measure: PanelTileMeasure, readingScales: [CGFloat],
                           keepsRows: Bool) -> PanelTilePlan? {
    let rows = keepsRows ? grid.rows : max(1, min(grid.rows, (shown.count + grid.columns - 1) / grid.columns))
    let more = hidden > 0 ? g.moreGap + measure.moreLineHeight : 0
    let rowHeight = (size.height - more - g.gap * CGFloat(rows - 1)) / CGFloat(rows)
    let columnWidth = (size.width - g.gap * CGFloat(grid.columns - 1)) / CGFloat(grid.columns)
    let inner = columnWidth - 2 * g.horizontalPadding
    guard rowHeight > 0, inner > 0 else { return nil }
    // The state lines share one size, fitted beside the glyph (the narrower slot), so they fit either form.
    let readings = panelReadingPlan(shown.map(\.readingLines), slotWidth: inner - g.glyph - g.glyphGap,
                                    scales: readingScales, measure: measure.reading)
    let readingHeight = measure.readingLineHeight(readings.scale)
    let attempts: [(PanelTileNameStep, Bool)] = [(.full, false), (.stepped, false), (.stepped, true)]
    for (step, firstWord) in attempts {
        let lineHeight = measure.nameLineHeight(step)
        let fits: (String) -> Bool = { measure.name($0, step) <= inner }
        var planned: [PanelPlannedTile] = []
        for (index, tile) in shown.enumerated() {
            let reading = readings.lines[index]
            let stateHeight = reading.isEmpty ? 0 : readingHeight
            // The whole name, then (step 3) its first word: the first that fits the tile's width and
            // its row's height at the drawn line heights.
            var candidates: [(lines: [String], shortened: Bool)] = []
            if let whole = panelWholeWordLines(tile.name, lines: PanelTileLimits.nameLines, fits: fits) {
                candidates.append((whole, false))
            }
            if firstWord, let first = tile.name.split(separator: " ").first.map(String.init), fits(first),
               candidates.first?.lines != [first] {
                candidates.append(([first], true))
            }
            let placed = candidates.lazy.compactMap { candidate -> PanelPlannedTile? in
                let nameHeight = CGFloat(candidate.lines.count) * lineHeight
                let compact = 2 * g.verticalPadding + max(g.glyph, stateHeight) + g.lineGap + nameHeight
                let stacked = 2 * g.verticalPadding + g.glyph + g.glyphBottomGap + g.lineGap + nameHeight
                    + (reading.isEmpty ? 0 : g.lineGap + readingHeight)
                guard compact <= rowHeight else { return nil }
                return PanelPlannedTile(tile: tile, nameLines: candidate.lines, reading: reading,
                                        stacked: stacked <= rowHeight, shortened: candidate.shortened,
                                        height: stacked <= rowHeight ? stacked : compact)
            }.first
            guard let placed else { break }
            planned.append(placed)
        }
        guard planned.count == shown.count, panelShortenedNamesAreDistinct(planned) else { continue }
        return PanelTilePlan(grid: grid, rows: rows, rowHeight: rowHeight, columnWidth: columnWidth, nameStep: step,
                             nameLineHeight: lineHeight, readingScale: readings.scale, readingLineHeight: readingHeight,
                             tiles: planned, hiddenCount: hidden, moreLineHeight: measure.moreLineHeight)
    }
    return nil
}

public enum PanelTileLimits {
    /// A tile's name takes at most two lines of whole words.
    public static let nameLines = 2
}

/// `text` in at most `lines` lines, broken only between words, each line fitting; nil when it
/// can't (a word wider than a line, or more lines than allowed). Never cut, never "…".
public func panelWholeWordLines(_ text: String, lines: Int, fits: (String) -> Bool) -> [String]? {
    let words = text.split(separator: " ").map(String.init)
    guard !words.isEmpty, lines > 0 else { return nil }
    var result: [String] = []
    var current = ""
    for word in words {
        guard fits(word) else { return nil }
        let candidate = current.isEmpty ? word : current + " " + word
        if fits(candidate) { current = candidate; continue }
        result.append(current)
        current = word
        if result.count >= lines { return nil }
    }
    result.append(current)
    return result
}

/// A shortened name must not read like another tile's: two "Kitchen"s with no tie-breaker can't be
/// told apart, so that page doesn't fit as planned.
private func panelShortenedNamesAreDistinct(_ planned: [PanelPlannedTile]) -> Bool {
    for (index, tile) in planned.enumerated() where tile.shortened {
        if planned.indices.contains(where: { $0 != index && planned[$0].name == tile.name }) { return false }
    }
    return true
}
