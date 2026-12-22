import CoreGraphics

/// The tile plan of a small Favourites / Quick actions card (F-108, F-95/F-95a, F-100), decided in
/// code at the heights the tiles are drawn at, never estimated and never by `ViewThatFits`:
///
/// 1. **Layout first.** Each tile is drawn stacked (glyph over name over state) only if that fits
///    its row at the drawn line heights, else compact (the state beside the glyph).
/// 2. **Names step down together**, by at most one step (`PanelTileNameStep`).
/// 3. **A name that still doesn't fit** its tile is shortened to its first whole word (that name only).
/// 4. **Only that name gets smaller**, down to 9 pt before text scaling, then **breaks at a syllable**
///    with a hyphen over two lines (`panelSystemHyphens`), at the largest size that fits. With no
///    break that fits, **only that tile takes a full row**, compact, beside as many others as fit (F-108e).
/// 5. **Fewer tiles** only when the height runs out: of the grids (fewer rows, then one column), the
///    one that shows the most tiles, the first ones in the owner's order. What is left out, and a
///    name that fits no tile of this card at all, is counted in "+N more" (the rail still counts it).
///
/// When not even one tile fits, one full-width tile is drawn on a single row: its glyph and its name,
/// or in the name's place a message that matters more ("Unavailable", "Not sent"), with no state line.
/// What the last tap came to is never lost: a tile that would be left out because of its message
/// draws it in the name's place, and at worst has the card to itself (`PanelTile.showsTap`).
///
/// "+N more" is drawn only under a full row of tiles (F-106h): when its line would leave less, the plan
/// is made again without it, and VoiceOver says the count (`spokenMoreLabel`).
///
/// Never clipped, never "…" (names or state lines), never mid-syllable, never an icon without its name. Every height is
/// measured from the actual string (emoji and CJK lines are taller than Roboto's), lines break at
/// spaces (inside CJK and Thai, which have none, at the system's word bounds), and the view draws exactly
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

/// The font a name is drawn in: the page's step, and for the one name that needs it, smaller (F-108e).
public struct PanelTileNameFont: Sendable, Equatable {
    public let step: PanelTileNameStep
    /// Of the step's size; 1 for every name that fits.
    public let scale: CGFloat
    public init(_ step: PanelTileNameStep, scale: CGFloat = 1) { self.step = step; self.scale = scale }

    /// The sizes one name tries on its own, largest first: from the stepped size (11 pt) to F-108c's
    /// 9 pt floor by half points, before text scaling.
    static let ownScales: [CGFloat] = stride(from: 22, through: 18, by: -1).map { CGFloat($0) / 22 }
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
    /// One line of a name: its width in a font.
    public let name: @Sendable (String, PanelTileNameFont) -> CGFloat
    /// A name's lines, drawn as one text in a font: its height (the tallest glyphs counted).
    public let nameHeight: @Sendable ([String], PanelTileNameFont) -> CGFloat
    /// A state line's width at a scale of its size.
    public let reading: @Sendable (String, CGFloat) -> CGFloat
    /// A state line's height at a scale.
    public let readingHeight: @Sendable (String, CGFloat) -> CGFloat
    /// "+N more".
    public let moreLineHeight: CGFloat

    public init(name: @escaping @Sendable (String, PanelTileNameFont) -> CGFloat,
                nameHeight: @escaping @Sendable ([String], PanelTileNameFont) -> CGFloat,
                reading: @escaping @Sendable (String, CGFloat) -> CGFloat,
                readingHeight: @escaping @Sendable (String, CGFloat) -> CGFloat, moreLineHeight: CGFloat) {
        self.name = name; self.nameHeight = nameHeight; self.reading = reading
        self.readingHeight = readingHeight; self.moreLineHeight = moreLineHeight
    }
}

/// One tile as drawn.
public struct PanelPlannedTile: Sendable, Equatable {
    public let tile: PanelTile
    /// The name's lines, each whole words (the whole name, or its first word), or one word broken at
    /// a syllable with a hyphen.
    public let nameLines: [String]
    /// The name's size, of the page's step (F-108e: only a name that doesn't fit is smaller).
    public let nameScale: CGFloat
    /// The tile takes a whole row of a two-column grid.
    public let fullWidth: Bool
    /// The last resort: the glyph with the name beside it, no state line (`nameLines` may be its message).
    public let glyphAndName: Bool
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
    /// The tiles as drawn, row by row.
    public let tileRows: [[PanelPlannedTile]]
    public var tiles: [PanelPlannedTile] { tileRows.flatMap { $0 } }
    /// Tiles left out: those past the grid, and any dropped (step 5).
    public let hiddenCount: Int
    /// "+N more" has its line under the rows; false: no row fits beside it, so it is only spoken.
    public let drawsMore: Bool
    public let moreLineHeight: CGFloat

    private var hiddenLabel: String? { hiddenCount > 0 ? "+\(hiddenCount) more" : nil }
    /// The line drawn under the rows; nil when nothing is hidden or no row fits with it (F-106h).
    public var moreLabel: String? { drawsMore ? hiddenLabel : nil }
    /// The hidden count VoiceOver says when the line is not drawn.
    public var spokenMoreLabel: String? { drawsMore ? nil : hiddenLabel }
    /// What VoiceOver reads for a tile: its whole name and state, and after the last one the hidden
    /// count when no line shows it.
    public func spokenLabel(_ planned: PanelPlannedTile) -> String {
        let more = planned.tile.id == tiles.last?.tile.id ? spokenMoreLabel : nil
        return [planned.tile.accessibilityLabel, more].compactMap { $0 }.joined(separator: ", ")
    }
    /// How much a plan shows, to choose between two: its tiles, then whether they say their state.
    var worth: Int { 2 * tiles.count - (tiles.contains(where: \.glyphAndName) ? 1 : 0) }
    /// Everything the plan draws, top to bottom: the rows, their gaps and "+N more".
    public func drawnHeight(gap: CGFloat, moreGap: CGFloat) -> CGFloat {
        CGFloat(rows) * rowHeight + CGFloat(max(0, rows - 1)) * gap + (moreLabel == nil ? 0 : moreGap + moreLineHeight)
    }
}

/// The plan for `tiles` (in the owner's order) in a body of `size`. `keepsRows`: a large card keeps
/// every row of its grid (tiles stay tile-sized); a medium one lets a short page's rows take the body.
/// `countShown`: the header can draw how many tiles there are (`panelCountedTitle`).
/// `hyphens`: where a word may break (`panelSystemHyphens`), given the word and its whole name.
public func panelTilePlan(_ tiles: [PanelTile], grids: [PanelTileGrid], size: CGSize, geometry: PanelTileGeometry,
                          measure: PanelTileMeasure, readingScales: [CGFloat], keepsRows: Bool, countShown: Bool = true,
                          hyphens: @escaping (String, String) -> [String.Index] = { panelSystemHyphens($0, name: $1) })
    -> PanelTilePlan {
    let tapped = Set(tiles.filter(\.showsTap).map(\.id))
    let page = PanelPageInput(total: tiles.count, size: size, geometry: geometry, measure: measure,
                              readingScales: readingScales, keepsRows: keepsRows, countShown: countShown, hyphens: hyphens, messageOnly: [])
    let plan = panelFullestPlan(tiles, grids: grids, page: page)
    guard !tapped.isEmpty else { return plan }
    // The tapped tiles this card has room for: those drawn when they have nothing to say but their names.
    let quiet = panelFullestPlan(tiles.map { tapped.contains($0.id) ? $0.quiet : $0 }, grids: grids, page: page)
    let owed = tapped.intersection(quiet.tiles.map(\.tile.id))
    func keepsAll(_ plan: PanelTilePlan) -> Bool { owed.isSubset(of: plan.tiles.map(\.tile.id)) }
    if keepsAll(plan) { return plan }
    let brief = page.with(messageOnly: tapped)
    for shown in [tiles, tiles.filter { owed.contains($0.id) }] {
        let plan = panelFullestPlan(shown, grids: grids, page: brief)
        if keepsAll(plan) { return plan }
    }
    return tiles.lazy.filter { owed.contains($0.id) }.compactMap { panelGlyphAndNamePlan($0, page: page) }.first ?? plan
}

private extension PanelTile {
    /// The same tile with no message.
    var quiet: PanelTile {
        PanelTile(id: id, name: name, reading: "", icon: icon, lit: lit, live: live, turnOn: turnOn, accentARGB: accentARGB)
    }
}

/// Of the grids, the plan that shows the most of `tiles`; of two alike, the first grid's.
private func panelFullestPlan(_ tiles: [PanelTile], grids: [PanelTileGrid], page: PanelPageInput) -> PanelTilePlan {
    let single = PanelTileGrid(columns: 1, rows: 1)
    // The names that fit no tile of this card, not even one alone in one column, are left out.
    let fitting = tiles.filter { panelGridPlan([$0], grid: single, page: page, drawsMore: false) != nil }
    // But the first is never passed over while it fits the card with its glyph and name alone.
    if let first = tiles.first, fitting.first?.id != first.id, let alone = panelGlyphAndNamePlan(first, page: page) { return alone }
    let order = Dictionary(tiles.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
    func places(_ plan: PanelTilePlan) -> [Int] { plan.tiles.compactMap { order[$0.tile.id] }.sorted() }
    func fullest(drawsMore: Bool) -> PanelTilePlan? {
        var best: PanelTilePlan?
        for grid in grids where grid.capacity >= best?.tiles.count ?? 0 {
            guard let plan = panelGridPlan(fitting, grid: grid, page: page, drawsMore: drawsMore) else { continue }
            guard let now = best else { best = plan; continue }
            if plan.tiles.count > now.tiles.count { best = plan }
        }
        return best
    }
    // "+N more" gives up its line only when less than a row of tiles would be left beside it, or when
    // the line would pass over a tile for a later one and the header can show the count instead.
    let withLine = fullest(drawsMore: true), without = fullest(drawsMore: false)
    if let withLine, withLine.tiles.count >= min(PanelLimits.tileColumns, fitting.count) {
        guard page.countShown, let without, without.tiles.count >= withLine.tiles.count,
              places(without).lexicographicallyPrecedes(places(withLine)) else { return withLine }
        return without
    }
    if let without, without.tiles.count > withLine?.tiles.count ?? 0 { return without }
    if let withLine { return withLine }
    if let last = tiles.lazy.compactMap({ panelGlyphAndNamePlan($0, page: page) }).first { return last }
    return PanelTilePlan(grid: single, rows: 0, rowHeight: 0, columnWidth: 0, nameStep: .full,
                         readingScale: page.readingScales.first ?? 1, tileRows: [], hiddenCount: page.total,
                         drawsMore: false, moreLineHeight: page.measure.moreLineHeight)
}

/// The card's body, the same for every grid tried.
private struct PanelPageInput {
    /// Every tile of the card, shown or not.
    let total: Int
    let size: CGSize
    let geometry: PanelTileGeometry
    let measure: PanelTileMeasure
    let readingScales: [CGFloat]
    let keepsRows: Bool
    let countShown: Bool
    let hyphens: (String, String) -> [String.Index]
    /// The tiles that draw their message in the name's place, with no state line.
    let messageOnly: Set<String>

    func with(messageOnly: Set<String>) -> PanelPageInput {
        PanelPageInput(total: total, size: size, geometry: geometry, measure: measure, readingScales: readingScales,
                       keepsRows: keepsRows, countShown: countShown, hyphens: hyphens, messageOnly: messageOnly)
    }

    /// A tile's words, best first: its message where that stands for its name, else its name.
    func words(_ tile: PanelTile, firstWord: Bool, fits: (String) -> Bool) -> [PanelNameForm] {
        messageOnly.contains(tile.id) ? panelMessageForms(tile.messageLines, fits: fits)
            : panelNameCandidates(tile.name, firstWord: firstWord, fits: fits)
    }
}

/// The first tiles that fill `grid`, when they fit it; nil: try another grid. A tile that fits no half
/// of a row takes a whole one. In one column, a tile that fits alone but not beside the first one
/// gives its slot to the next (step 5); the first tile is never given up that way.
private func panelGridPlan(_ tiles: [PanelTile], grid: PanelTileGrid, page: PanelPageInput,
                           drawsMore: Bool) -> PanelTilePlan? {
    var pool = tiles
    var fullWidth: Set<String> = []
    while let first = pool.first {
        let rows = panelPackedRows(pool, grid: grid, fullWidth: fullWidth)
        switch panelPageFit(rows, grid: grid, fullWidth: fullWidth, page: page, drawsMore: drawsMore) {
        case .fits(let plan): return plan
        case .tooWide(let ids) where grid.columns > 1 && ids.isDisjoint(with: fullWidth): fullWidth.formUnion(ids)
        case .tooWide(let ids), .tooTall(let ids):
            guard grid.columns == 1, !ids.isEmpty, !ids.contains(first.id) else { return nil }
            pool = pool.filter { !ids.contains($0.id) }
        }
    }
    return nil
}

/// The rows of `grid`, filled in the owner's order: a tile takes the next free half of a row, a
/// full-width one a row of its own. One that finds no room left is passed over for the next that does
/// (F-108e), never for a later one while it fits its own place.
private func panelPackedRows(_ pool: [PanelTile], grid: PanelTileGrid, fullWidth: Set<String>) -> [[PanelTile]] {
    var rows: [[PanelTile]] = []
    var open: Int?   // the row with a free half
    for tile in pool {
        if grid.columns > 1, !fullWidth.contains(tile.id), let row = open {
            rows[row].append(tile)
            open = rows[row].count < grid.columns ? row : nil
        } else if rows.count < grid.rows {
            rows.append([tile])
            if grid.columns > 1, !fullWidth.contains(tile.id) { open = rows.count - 1 }
        }
        if rows.count == grid.rows, open == nil { break }
    }
    return rows
}

private enum PanelPageFit {
    case fits(PanelTilePlan)
    /// These tiles need more width than their place has (or would read like another's).
    case tooWide(Set<String>)
    /// The rows are too low for these; empty: the grid holds no tile.
    case tooTall(Set<String>)
}

/// One tile's place: its row's height, and the width inside its paddings.
private struct PanelCell {
    let height: CGFloat
    let inner: CGFloat
    let fullWidth: Bool
}

/// `tileRows` in `grid` at the first name step that fits them all; a name that fits at neither step
/// then gives way on its own (`panelOwnName`), the others staying as they are.
private func panelPageFit(_ tileRows: [[PanelTile]], grid: PanelTileGrid, fullWidth: Set<String>, page: PanelPageInput,
                          drawsMore: Bool) -> PanelPageFit {
    let g = page.geometry, measure = page.measure
    let shown = panelShownTiles(tileRows.flatMap { $0 })
    let hidden = page.total - shown.count
    let rows = page.keepsRows ? grid.rows : max(1, tileRows.count)
    let more = hidden > 0 && drawsMore ? g.moreGap + measure.moreLineHeight : 0
    let rowHeight = (page.size.height - more - g.gap * CGFloat(rows - 1)) / CGFloat(rows)
    let columnWidth = (page.size.width - g.gap * CGFloat(grid.columns - 1)) / CGFloat(grid.columns)
    let glyphWidth = g.glyph + g.glyphGap
    let narrow = PanelCell(height: rowHeight, inner: columnWidth - 2 * g.horizontalPadding, fullWidth: false)
    let wide = PanelCell(height: rowHeight, inner: page.size.width - 2 * g.horizontalPadding, fullWidth: true)
    guard rowHeight > 0, narrow.inner > glyphWidth else { return .tooTall([]) }
    let cells = shown.map { fullWidth.contains($0.id) ? wide : narrow }
    // The state lines share one size, fitted beside the glyph (the narrower slot), so each fits either
    // form; one that can't fit even at the smallest size would end in "…": the tile doesn't fit.
    let readings = panelReadingPlan(shown.map { page.messageOnly.contains($0.id) ? [] : $0.readingLines }, slotWidth: (cells.map(\.inner).min() ?? 0) - glyphWidth,
                                    scales: page.readingScales, measure: measure.reading)
    let cut = shown.indices.filter {
        !readings.lines[$0].isEmpty && measure.reading(readings.lines[$0], readings.scale) > cells[$0].inner - glyphWidth
    }
    guard cut.isEmpty else { return .tooWide(Set(cut.map { shown[$0].id })) }

    func plan(_ tiles: [PanelPlannedTile], _ step: PanelTileNameStep) -> PanelPageFit {
        let byID = Dictionary(tiles.map { ($0.tile.id, $0) }, uniquingKeysWith: { first, _ in first })
        return .fits(PanelTilePlan(grid: grid, rows: rows, rowHeight: rowHeight, columnWidth: columnWidth, nameStep: step,
                                   readingScale: readings.scale, tileRows: tileRows.map { $0.compactMap { byID[$0.id] } },
                                   hiddenCount: hidden, drawsMore: drawsMore, moreLineHeight: measure.moreLineHeight))
    }
    var placed: [PanelPlannedTile?] = []
    var alike: Set<String> = []
    for (step, firstWord) in [(PanelTileNameStep.full, false), (.stepped, false), (.stepped, true)] {
        let font = PanelTileNameFont(step)
        placed = shown.indices.map { index in
            let names = page.words(shown[index], firstWord: firstWord) { measure.name($0, font) <= cells[index].inner }
            return panelPlacedTile(shown[index], names: names, font: font, compactReading: readings.lines[index],
                                   readingScale: readings.scale, cell: cells[index], page: page)
        }
        alike = panelAlikeShortenedNames(placed.compactMap { $0 })
        if alike.isEmpty, !placed.contains(where: { $0 == nil }) { return plan(placed.compactMap { $0 }, step) }
    }
    // Only a name too wide for its tile gives way on its own; any other left over needs a taller row.
    let stepped = PanelTileNameFont(.stepped)
    let tooTall = shown.indices.filter { index in
        placed[index] == nil && !page.words(shown[index], firstWord: true) {
            measure.name($0, stepped) <= cells[index].inner
        }.isEmpty
    }
    guard tooTall.isEmpty else { return .tooTall(Set(tooTall.map { shown[$0].id })) }
    let final = shown.indices.map { index -> PanelPlannedTile? in
        let isAlike = alike.contains(shown[index].id)
        if let fits = placed[index], !isAlike { return fits }
        return panelOwnName(shown[index], mayShorten: !isAlike, compactReading: readings.lines[index],
                            readingScale: readings.scale, cell: cells[index], page: page)
    }
    let failing = Set(shown.indices.filter { final[$0] == nil }.map { shown[$0].id })
        .union(panelAlikeShortenedNames(final.compactMap { $0 }))
    return failing.isEmpty ? plan(final.compactMap { $0 }, .stepped) : .tooWide(failing)
}

/// The tile with the first of `names` that fits its row: stacked if that fits, else compact. A tile
/// with a row to itself is always compact.
private func panelPlacedTile(_ tile: PanelTile, names: [PanelNameForm], font: PanelTileNameFont, compactReading: String,
                             readingScale: CGFloat, cell: PanelCell, page: PanelPageInput) -> PanelPlannedTile? {
    let g = page.geometry, measure = page.measure
    // A stacked tile's state line takes the tile's full width: its most complete line at the page's size.
    let stackedReading = page.messageOnly.contains(tile.id) ? "" : tile.readingLines.first { measure.reading($0, readingScale) <= cell.inner } ?? compactReading
    func readingHeight(_ line: String) -> CGFloat { line.isEmpty ? 0 : measure.readingHeight(line, readingScale) }
    for form in names {
        let nameHeight = measure.nameHeight(form.lines, font)
        func planned(stacked: Bool, height: CGFloat) -> PanelPlannedTile {
            let reading = stacked ? stackedReading : compactReading
            return PanelPlannedTile(tile: tile, nameLines: form.lines, nameScale: font.scale, fullWidth: cell.fullWidth, glyphAndName: false,
                                    reading: reading, stacked: stacked, shortened: form.shortened, nameHeight: nameHeight,
                                    readingHeight: readingHeight(reading), height: height)
        }
        let stacked = 2 * g.verticalPadding + g.glyph + g.glyphBottomGap + g.lineGap + nameHeight
            + (stackedReading.isEmpty ? 0 : g.lineGap + readingHeight(stackedReading))
        if stacked <= cell.height, !cell.fullWidth { return planned(stacked: true, height: stacked) }
        let compact = 2 * g.verticalPadding + max(g.glyph, readingHeight(compactReading)) + g.lineGap + nameHeight
        if compact <= cell.height { return planned(stacked: false, height: compact) }
    }
    return nil
}

/// Step 4: one name that fits its tile at neither step, on its own: smaller down to the floor, then
/// broken at a syllable at the largest size that fits. nil: it needs a wider tile, or a taller row.
private func panelOwnName(_ tile: PanelTile, mayShorten: Bool, compactReading: String, readingScale: CGFloat,
                          cell: PanelCell, page: PanelPageInput) -> PanelPlannedTile? {
    func place(_ names: @escaping (_ fits: (String) -> Bool) -> [PanelNameForm]) -> PanelPlannedTile? {
        PanelTileNameFont.ownScales.lazy.compactMap { scale in
            let font = PanelTileNameFont(.stepped, scale: scale)
            return panelPlacedTile(tile, names: names { page.measure.name($0, font) <= cell.inner }, font: font,
                                   compactReading: compactReading, readingScale: readingScale, cell: cell, page: page)
        }.first
    }
    if let smaller = place({ page.words(tile, firstWord: mayShorten, fits: $0) }) { return smaller }
    guard !page.messageOnly.contains(tile.id), let word = mayShorten ? panelFirstWord(tile.name) : tile.name else { return nil }
    let halves = panelHyphenated(word, at: page.hyphens(word, tile.name))
    return place { fits in
        halves.filter { $0.allSatisfy(fits) }.map { PanelNameForm(lines: $0, shortened: word != tile.name) }
    }
}

/// The last resort (F-108e): `tile` alone, its glyph and its name (or its message) on one row, giving way
/// as a name does. nil: not even that fits.
private func panelGlyphAndNamePlan(_ tile: PanelTile, page: PanelPageInput) -> PanelTilePlan? {
    let g = page.geometry, measure = page.measure
    let inner = page.size.width - 2 * g.horizontalPadding - g.glyph - g.glyphGap
    let messages = tile.messageLines
    let fonts = [PanelTileNameFont(.full)] + PanelTileNameFont.ownScales.map { PanelTileNameFont(.stepped, scale: $0) }
    let word = messages.last ?? panelFirstWord(tile.name) ?? tile.name
    let halves = panelHyphenated(word, at: page.hyphens(word, tile.name))
    func height(_ lines: [String], _ font: PanelTileNameFont) -> CGFloat {
        2 * g.verticalPadding + max(g.glyph, measure.nameHeight(lines, font))
    }
    func forms(_ font: PanelTileNameFont, broken: Bool) -> [PanelNameForm] {
        let fits: (String) -> Bool = { measure.name($0, font) <= inner }
        if broken { return halves.filter { $0.allSatisfy(fits) }.map { PanelNameForm(lines: $0, shortened: word != tile.name) } }
        return messages.isEmpty ? panelNameCandidates(tile.name, firstWord: true, fits: fits)
            : panelMessageForms(messages, fits: fits)
    }
    for broken in [false, true] {
        for font in fonts {
            guard let form = forms(font, broken: broken).first(where: { height($0.lines, font) <= page.size.height }) else { continue }
            let drawn = PanelPlannedTile(tile: tile, nameLines: form.lines, nameScale: font.scale, fullWidth: true,
                                         glyphAndName: true, reading: "", stacked: false, shortened: form.shortened,
                                         nameHeight: measure.nameHeight(form.lines, font), readingHeight: 0,
                                         height: height(form.lines, font))
            return PanelTilePlan(grid: PanelTileGrid(columns: 1, rows: 1), rows: 1, rowHeight: page.size.height,
                                 columnWidth: page.size.width, nameStep: font.step, readingScale: page.readingScales.first ?? 1,
                                 tileRows: [[drawn]], hiddenCount: page.total - 1, drawsMore: false,
                                 moreLineHeight: measure.moreLineHeight)
        }
    }
    return nil
}

/// `word` in two lines at each of its syllable `breaks`, the most even pair first. A hyphen it already
/// has there is not doubled.
private func panelHyphenated(_ word: String, at breaks: [String.Index]) -> [[String]] {
    breaks.filter { $0 > word.startIndex && $0 < word.endIndex }
        .map { index -> [String] in
            let head = String(word[..<index])
            return [head.hasSuffix("-") ? head : head + "-", String(word[index...])]
        }
        .filter { $0.allSatisfy(panelHasLetters) }
        .reversed()   // of two equally even pairs, the longer start ("Dehumid-")
        .sorted { max($0[0].count, $0[1].count) < max($1[0].count, $1[1].count) }
}

/// One way to draw a name.
private struct PanelNameForm {
    let lines: [String]
    let shortened: Bool
}

/// A message's drawn forms, most complete first, each on at most two lines of whole words; the "·"
/// between two parts is not drawn where the line ends ("Not sent" / "Try again").
private func panelMessageForms(_ messages: [String], fits: (String) -> Bool) -> [PanelNameForm] {
    messages.compactMap { panelWholeWordLines($0, lines: PanelTileLimits.nameLines, fits: fits) }.map { lines in
        PanelNameForm(lines: lines.map { $0.hasSuffix(" ·") ? String($0.dropLast(2)) : $0 }, shortened: false)
    }
}

/// A name's drawn forms, best first: its whole words in at most two lines, then (step 3) its first
/// word. Lines break at `panelBreakPieces`.
private func panelNameCandidates(_ name: String, firstWord: Bool,
                                 fits: (String) -> Bool) -> [PanelNameForm] {
    var candidates: [PanelNameForm] = []
    if let whole = panelWholeWordLines(name, lines: PanelTileLimits.nameLines, fits: fits) {
        candidates.append(PanelNameForm(lines: whole, shortened: false))
    }
    if firstWord, let first = panelFirstWord(name), fits(first), candidates.first?.lines != [first] {
        candidates.append(PanelNameForm(lines: [first], shortened: true))
    }
    return candidates
}

public enum PanelTileLimits {
    /// A tile's name takes at most two lines of whole words.
    public static let nameLines = 2
}

/// `text` split where a line may break: at its spaces, each piece a word with the space after it.
/// Hyphens, slashes and symbols never break a word ("Wi-Fi", "A/C"). Only inside a piece written in
/// Chinese, Japanese or Thai, which have no spaces, does the system's word segmentation add breaks.
/// A leading piece with no letters (an emoji, a number) stays with the word after it, so a name
/// never breaks or shortens to a lone "🛋️".
public func panelBreakPieces(_ text: String) -> [String] {
    let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
    var pieces = words.enumerated().flatMap { index, word -> [String] in
        let parts = panelUnspacedParts(word)
        guard index < words.count - 1, let last = parts.last else { return parts }
        return parts.dropLast() + [last + " "]
    }
    while pieces.count > 1, !panelHasLetters(pieces[0]) {
        pieces = [pieces[0] + pieces[1]] + pieces.dropFirst(2)
    }
    return pieces
}

/// A word with no spaces in it, split at the system's word bounds where Chinese, Japanese or Thai
/// meets them; whole in any other script. An opening bracket stays with what it opens.
private func panelUnspacedParts(_ word: String) -> [String] {
    guard word.contains(where: panelIsUnspacedScript) else { return [word] }
    var starts = [word.startIndex]
    word.enumerateSubstrings(in: word.startIndex..<word.endIndex, options: [.byWords, .substringNotRequired]) { _, range, _, _ in
        var start = range.lowerBound
        guard start > word.startIndex,
              panelIsUnspacedScript(word[start]) || panelIsUnspacedScript(word[word.index(before: start)]) else { return }
        while start > word.startIndex, panelOpensBracket(word[word.index(before: start)]) { start = word.index(before: start) }
        if let last = starts.last, start > last { starts.append(start) }
    }
    return zip(starts, starts.dropFirst() + [word.endIndex]).map { String(word[$0..<$1]) }
}

/// Han, kana, Bopomofo and Thai: scripts written without spaces between words.
private let panelUnspacedScripts: [ClosedRange<UInt32>] = [
    0x0E00...0x0E7F, 0x3005...0x3007, 0x3040...0x30FF, 0x3100...0x312F, 0x31F0...0x31FF, 0x3400...0x4DBF,
    0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF66...0xFF9F, 0x20000...0x3FFFF,
]

private func panelIsUnspacedScript(_ character: Character) -> Bool {
    character.unicodeScalars.first.map { scalar in panelUnspacedScripts.contains { $0.contains(scalar.value) } } ?? false
}

private func panelOpensBracket(_ character: Character) -> Bool {
    character.unicodeScalars.first.map { $0.properties.generalCategory == .openPunctuation } ?? false
}

/// Letters of any script (CJK and Thai included), never an emoji's variation selector, which
/// `CharacterSet.letters` counts as a mark.
private func panelHasLetters(_ text: String) -> Bool { text.unicodeScalars.contains { $0.properties.isAlphabetic } }

/// The first word a name shortens to (F-95a): its first break piece, a lone emoji kept with its
/// word, without the symbols it ends in ("Porch," is "Porch"); nil with no letters at all.
public func panelFirstWord(_ name: String) -> String? {
    guard let piece = panelBreakPieces(name).first else { return nil }
    let first = panelTrimmingTrailingSymbols(piece)
    return panelHasLetters(first) ? first : nil
}

/// `text` up to its last letter or number; a bracket that closes one opened in it stays ("(Den)").
private func panelTrimmingTrailingSymbols(_ text: String) -> String {
    var end = text.endIndex
    while end > text.startIndex {
        let last = text[text.index(before: end)]
        if last.isLetter || last.isNumber { break }
        let isClosing = last.unicodeScalars.first?.properties.generalCategory == .closePunctuation
        if isClosing, text[..<end].contains(where: panelOpensBracket) { break }
        end = text.index(before: end)
    }
    return String(text[..<end])
}

/// The point size at which a glyph fits a box `box` wide, by its measured `width` at a point size:
/// never enlarged, so a glyph that fits keeps its designed size (F-108: the plan measures that box).
/// Measured again after each step down: symbol widths don't shrink evenly with the point size
/// ("fan.fill" is 16 pt wide at 12 and still 15 at 10.5). Stops at a quarter of the designed size.
public func panelGlyphPointSize(designed: CGFloat, box: CGFloat, width: (CGFloat) -> CGFloat) -> CGFloat {
    var size = designed
    var drawn = width(size)
    while drawn > box, size > designed / 4 {
        size = max(min(size * box / drawn, size - designed / 24), designed / 4)
        drawn = width(size)
    }
    return size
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
