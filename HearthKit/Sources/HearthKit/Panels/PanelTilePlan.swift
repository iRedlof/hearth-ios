import CoreGraphics

/// The tile plan of a small Favourites / Quick actions card (F-108, F-95/F-95a, F-100), decided in
/// code at the heights the tiles are drawn at, never estimated and never by `ViewThatFits`:
///
/// 1. **Layout first.** Each tile is drawn stacked (glyph over name over state) only if that fits
///    its row at the drawn line heights, else compact (the state beside the glyph).
/// 2. **Names step down together**, by at most one step (`PanelTileNameStep`).
/// 3. **A name that still doesn't fit** (its width, or its row's height) is shortened to its first
///    whole word (that name only).
/// 4. **A tile that still doesn't fit is dropped**, in this grid: its slot goes to the next tile in
///    the owner's order, and it is counted in "+N more" (the rail still counts it). One name that
///    can never fit never shrinks the whole card.
/// 5. **Fewer tiles** only when the grid itself can't hold them (its rows too short, or its state
///    lines too narrow): fewer rows, then one column, two rows, then one.
///
/// Never clipped, never "…" (names or state lines), never an icon without its name. Every height is
/// measured from the actual string (emoji and CJK lines are taller than Roboto's), lines break where
/// the system's word segmentation says (CJK and Thai have no spaces), and the view draws exactly
/// this plan, each text in a frame of its planned height, so measured equals drawn.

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

/// The text as drawn: widths and heights of the actual strings in the fonts the tile uses.
public struct PanelTileMeasure: Sendable {
    /// One line of a name: its width at a step.
    public let name: @Sendable (String, PanelTileNameStep) -> CGFloat
    /// A name's lines, drawn as one text at a step: its height (the tallest glyphs counted).
    public let nameHeight: @Sendable ([String], PanelTileNameStep) -> CGFloat
    /// A state line's width at a scale of its size.
    public let reading: @Sendable (String, CGFloat) -> CGFloat
    /// A state line's height at a scale.
    public let readingHeight: @Sendable (String, CGFloat) -> CGFloat
    /// "+N more".
    public let moreLineHeight: CGFloat

    public init(name: @escaping @Sendable (String, PanelTileNameStep) -> CGFloat,
                nameHeight: @escaping @Sendable ([String], PanelTileNameStep) -> CGFloat,
                reading: @escaping @Sendable (String, CGFloat) -> CGFloat,
                readingHeight: @escaping @Sendable (String, CGFloat) -> CGFloat, moreLineHeight: CGFloat) {
        self.name = name; self.nameHeight = nameHeight; self.reading = reading
        self.readingHeight = readingHeight; self.moreLineHeight = moreLineHeight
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
    /// The name's planned height (its frame), and the state line's.
    public let nameHeight: CGFloat
    public let readingHeight: CGFloat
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
    public let readingScale: CGFloat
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
        if let plan = panelGridPlan(tiles, grid: grid, size: size, geometry: geometry, measure: measure,
                                    readingScales: readingScales, keepsRows: keepsRows) {
            return plan
        }
    }
    let last = grids.last ?? PanelTileGrid(columns: 1, rows: 1)
    return PanelTilePlan(grid: last, rows: 0, rowHeight: 0, columnWidth: 0, nameStep: .full,
                         readingScale: readingScales.first ?? 1, tiles: [], hiddenCount: tiles.count,
                         moreLineHeight: measure.moreLineHeight)
}

/// One grid (steps 1–4): the first tiles that fit; a tile that can never fit here is dropped and
/// its slot goes to the next one. Nil when the grid itself can't hold a tile (step 5: fewer tiles).
private func panelGridPlan(_ tiles: [PanelTile], grid: PanelTileGrid, size: CGSize, geometry: PanelTileGeometry,
                           measure: PanelTileMeasure, readingScales: [CGFloat], keepsRows: Bool) -> PanelTilePlan? {
    var pool = tiles
    while !pool.isEmpty {
        let shown = panelShownTiles(Array(pool.prefix(grid.capacity)))
        switch panelPageFit(shown, hidden: tiles.count - shown.count, grid: grid, size: size, geometry: geometry,
                            measure: measure, readingScales: readingScales, keepsRows: keepsRows) {
        case .fits(let plan): return plan
        case .gridTooSmall: return nil
        case .drop(let ids): pool.removeAll { ids.contains($0.id) }
        }
    }
    return nil
}

private enum PanelPageFit {
    case fits(PanelTilePlan)
    /// The grid can't hold these tiles whatever their names: its rows or state lines are too small.
    case gridTooSmall
    /// These tiles' names can never fit this grid's tiles (or would read like another's): drop them.
    case drop(Set<String>)
}

/// `shown` in `grid` at the first name step that fits them all.
private func panelPageFit(_ shown: [PanelTile], hidden: Int, grid: PanelTileGrid, size: CGSize,
                          geometry g: PanelTileGeometry, measure: PanelTileMeasure, readingScales: [CGFloat],
                          keepsRows: Bool) -> PanelPageFit {
    let rows = keepsRows ? grid.rows : max(1, min(grid.rows, (shown.count + grid.columns - 1) / grid.columns))
    let more = hidden > 0 ? g.moreGap + measure.moreLineHeight : 0
    let rowHeight = (size.height - more - g.gap * CGFloat(rows - 1)) / CGFloat(rows)
    let columnWidth = (size.width - g.gap * CGFloat(grid.columns - 1)) / CGFloat(grid.columns)
    let inner = columnWidth - 2 * g.horizontalPadding
    let besideGlyph = inner - g.glyph - g.glyphGap
    guard rowHeight > 0, besideGlyph > 0 else { return .gridTooSmall }
    // The state lines share one size, fitted beside the glyph (the narrower slot), so each fits either
    // form; one that can't fit even at the smallest size would end in "…": the grid is too narrow.
    let readings = panelReadingPlan(shown.map(\.readingLines), slotWidth: besideGlyph, scales: readingScales,
                                    measure: measure.reading)
    guard readings.lines.allSatisfy({ line in line.isEmpty || measure.reading(line, readings.scale) <= besideGlyph })
    else { return .gridTooSmall }
    let attempts: [(PanelTileNameStep, Bool)] = [(.full, false), (.stepped, false), (.stepped, true)]
    var lastFailing: Set<String> = []
    for (step, firstWord) in attempts {
        let fits: (String) -> Bool = { measure.name($0, step) <= inner }
        var planned: [PanelPlannedTile] = []
        var failing: Set<String> = []
        var heightOnly = true
        for (index, tile) in shown.enumerated() {
            // A stacked tile's state line takes the tile's full width (as before): its most complete
            // line at the page's size.
            let compactReading = readings.lines[index]
            let stackedReading = tile.readingLines.first { measure.reading($0, readings.scale) <= inner } ?? compactReading
            let candidates = panelNameCandidates(tile.name, firstWord: firstWord, fits: fits)
            if candidates.isEmpty { heightOnly = false }
            let placed = candidates.lazy.compactMap { candidate -> PanelPlannedTile? in
                let nameHeight = measure.nameHeight(candidate.lines, step)
                let compactState = compactReading.isEmpty ? 0 : measure.readingHeight(compactReading, readings.scale)
                let stackedState = stackedReading.isEmpty ? 0 : measure.readingHeight(stackedReading, readings.scale)
                let stacked = 2 * g.verticalPadding + g.glyph + g.glyphBottomGap + g.lineGap + nameHeight
                    + (stackedReading.isEmpty ? 0 : g.lineGap + stackedState)
                if stacked <= rowHeight {
                    return PanelPlannedTile(tile: tile, nameLines: candidate.lines, reading: stackedReading, stacked: true,
                                            shortened: candidate.shortened, nameHeight: nameHeight,
                                            readingHeight: stackedState, height: stacked)
                }
                let compact = 2 * g.verticalPadding + max(g.glyph, compactState) + g.lineGap + nameHeight
                guard compact <= rowHeight else { return nil }
                return PanelPlannedTile(tile: tile, nameLines: candidate.lines, reading: compactReading, stacked: false,
                                        shortened: candidate.shortened, nameHeight: nameHeight,
                                        readingHeight: compactState, height: compact)
            }.first
            if let placed { planned.append(placed) } else { failing.insert(tile.id) }
        }
        failing.formUnion(panelAlikeShortenedNames(planned))
        if failing.isEmpty {
            return .fits(PanelTilePlan(grid: grid, rows: rows, rowHeight: rowHeight, columnWidth: columnWidth,
                                       nameStep: step, readingScale: readings.scale, tiles: planned,
                                       hiddenCount: hidden, moreLineHeight: measure.moreLineHeight))
        }
        lastFailing = failing
        // Every tile failing on height alone at the last step: the rows are too short for anyone.
        if step == .stepped, firstWord, heightOnly, failing.count == shown.count { return .gridTooSmall }
    }
    // Step 4: drop the names that never fit this grid (a name's whole and first word alike).
    let neverFit = Set(shown.filter { tile in
        panelNameCandidates(tile.name, firstWord: true, fits: { measure.name($0, .stepped) <= inner }).isEmpty
    }.map(\.id))
    let drop = neverFit.isEmpty ? lastFailing : neverFit
    return drop.count == shown.count && neverFit.isEmpty ? .gridTooSmall : .drop(drop)
}

/// A name's drawn forms, best first: its whole words in at most two lines, then (step 3) its first
/// word. Lines break where the system's word segmentation says (spaces, CJK and Thai word bounds).
private func panelNameCandidates(_ name: String, firstWord: Bool,
                                 fits: (String) -> Bool) -> [(lines: [String], shortened: Bool)] {
    var candidates: [(lines: [String], shortened: Bool)] = []
    if let whole = panelWholeWordLines(name, lines: PanelTileLimits.nameLines, fits: fits) {
        candidates.append((whole, false))
    }
    if firstWord, let first = panelFirstWord(name), fits(first), candidates.first?.lines != [first] {
        candidates.append(([first], true))
    }
    return candidates
}

public enum PanelTileLimits {
    /// A tile's name takes at most two lines of whole words.
    public static let nameLines = 2
}

/// `text` split where a line may break: each piece is a word with what follows it (spaces,
/// punctuation), as the system's word segmentation finds words (CJK and Thai have no spaces). A
/// leading piece with no letters (an emoji, a number) stays with the word after it, so a name never
/// breaks or shortens to a lone "🛋️".
public func panelBreakPieces(_ text: String) -> [String] {
    var starts: [String.Index] = []
    text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: [.byWords, .substringNotRequired]) { _, range, _, _ in
        starts.append(range.lowerBound)
    }
    guard !text.isEmpty else { return [] }
    if starts.first != text.startIndex { starts.insert(text.startIndex, at: 0) }
    var pieces = zip(starts, starts.dropFirst() + [text.endIndex]).map { String(text[$0..<$1]) }
    while pieces.count > 1, !panelHasLetters(pieces[0]) {
        pieces[1] = pieces[0] + pieces[1]
        pieces.removeFirst()
    }
    return pieces.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
}

/// Letters of any script (CJK and Thai included), never an emoji's variation selector, which
/// `CharacterSet.letters` counts as a mark.
private func panelHasLetters(_ text: String) -> Bool { text.unicodeScalars.contains { $0.properties.isAlphabetic } }

/// The first word a name shortens to (F-95a): its first break piece, a lone emoji kept with its
/// word; nil with no letters at all.
public func panelFirstWord(_ name: String) -> String? {
    guard let first = panelBreakPieces(name).first?.trimmingCharacters(in: .whitespaces), panelHasLetters(first)
    else { return nil }
    return first
}

/// `text` in at most `lines` lines, broken only where a word ends (`panelBreakPieces`), each line
/// fitting; nil when it can't (a word wider than a line, or more lines than allowed). Never cut,
/// never "…".
public func panelWholeWordLines(_ text: String, lines: Int, fits: (String) -> Bool) -> [String]? {
    let pieces = panelBreakPieces(text)
    guard !pieces.isEmpty, lines > 0 else { return nil }
    var result: [String] = []
    var current = ""
    for piece in pieces {
        let word = piece.trimmingCharacters(in: .whitespaces)
        guard fits(word) else { return nil }
        let candidate = current + piece
        if fits(candidate.trimmingCharacters(in: .whitespaces)) { current = candidate; continue }
        result.append(current.trimmingCharacters(in: .whitespaces))
        current = piece
        if result.count >= lines { return nil }
    }
    result.append(current.trimmingCharacters(in: .whitespaces))
    return result
}

/// A shortened name must not read like another tile's: two "Kitchen"s with no tie-breaker can't be
/// told apart. The later of two alike tiles fails (the earlier keeps its slot).
private func panelAlikeShortenedNames(_ planned: [PanelPlannedTile]) -> Set<String> {
    var failing: Set<String> = []
    for (index, tile) in planned.enumerated() where tile.shortened {
        if planned[..<index].contains(where: { $0.name == tile.name }) || planned[(index + 1)...].contains(where: {
            $0.name == tile.name && !$0.shortened }) {
            failing.insert(tile.tile.id)
        }
    }
    return failing
}
