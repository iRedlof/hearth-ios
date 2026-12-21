import CoreGraphics
import Foundation
import Testing
@testable import HearthKit

/// QA-116 / F-108 fit audit for the Favourites and Quick actions tiles: layout first (stacked only
/// if it fits at the drawn line heights), then the names step down together, then a name takes its
/// first word, then fewer tiles, then a tile is dropped. Never clipped, never "…", never a tile
/// without its name. Measured with a fixed-width font, so every width and height is exact.
@Suite("Favourites / Quick tiles: F-108's measured fit and drop order")
struct PanelTilePlanTests {
    /// The medium card's metrics (PanelMetrics), at growth 1.
    static let geometry = PanelTileGeometry(gap: 6, horizontalPadding: 8, verticalPadding: 3, glyph: 14, glyphGap: 4,
                                            glyphBottomGap: 1, lineGap: 1, moreGap: 2)
    /// 6 pt a letter as designed, 5 pt one step down; lines 15 / 14 pt; state lines 13 pt at scale 1.
    static let measure = PanelTileMeasure(
        name: { text, step in CGFloat(text.count) * (step == .full ? 6 : 5) },
        nameHeight: { lines, step in CGFloat(lines.count) * (step == .full ? 15 : 14) },
        reading: { text, scale in CGFloat(text.count) * 5 * scale },
        readingHeight: { _, scale in (13 * scale).rounded(.up) },
        moreLineHeight: 13)
    static let scales: [CGFloat] = [1, 0.9, 0.8]

    static func tile(_ name: String, reading: String = "On", id: String? = nil, tieBreaker: String? = nil) -> PanelTile {
        PanelTile(id: id ?? "switch.\(name.lowercased().replacingOccurrences(of: " ", with: "_"))", name: name,
                  reading: reading, icon: "power", lit: true, live: true, turnOn: false, tieBreaker: tieBreaker)
    }

    static func plan(_ tiles: [PanelTile], width: CGFloat = 200, height: CGFloat = 120,
                     size: PanelSize = .medium) -> PanelTilePlan {
        panelTilePlan(tiles, grids: size.tileGrids, size: CGSize(width: width, height: height), geometry: geometry,
                      measure: measure, readingScales: scales, keepsRows: size == .large)
    }

    /// What every plan must hold, whatever it chose.
    static func expectNeverClipped(_ plan: PanelTilePlan, of tiles: [PanelTile], width: CGFloat, height: CGFloat,
                                   sourceLocation: SourceLocation = #_sourceLocation) {
        let g = geometry
        let inner = plan.columnWidth - 2 * g.horizontalPadding
        for drawn in plan.tiles {
            #expect(!drawn.nameLines.isEmpty, "never a tile without its name", sourceLocation: sourceLocation)
            #expect(drawn.nameLines.count <= PanelTileLimits.nameLines, sourceLocation: sourceLocation)
            #expect(!drawn.name.contains("…"), "never …", sourceLocation: sourceLocation)
            for line in drawn.nameLines {
                #expect(measure.name(line, plan.nameStep) <= inner, "\(line) fits its line", sourceLocation: sourceLocation)
            }
            #expect(drawn.height <= plan.rowHeight, "\(drawn.tile.name) fits its row", sourceLocation: sourceLocation)
            #expect(drawn.nameHeight == measure.nameHeight(drawn.nameLines, plan.nameStep), "measured as drawn",
                    sourceLocation: sourceLocation)
            // The state line fits whole where it is drawn: never "…".
            let slot = drawn.stacked ? inner : inner - g.glyph - g.glyphGap
            #expect(drawn.reading.isEmpty || measure.reading(drawn.reading, plan.readingScale) <= slot,
                    "\(drawn.reading) fits", sourceLocation: sourceLocation)
            // Its words are the tile's own, in order: the whole name or its first word.
            let words = drawn.name.replacingOccurrences(of: "\n", with: " ")
            #expect(words == drawn.tile.name || words == drawn.tile.name.split(separator: " ").first.map(String.init),
                    sourceLocation: sourceLocation)
        }
        #expect(plan.drawnHeight(gap: g.gap, moreGap: g.moreGap) <= height + 0.001, "the grid fits the body",
                sourceLocation: sourceLocation)
        #expect(plan.tiles.count + plan.hiddenCount == tiles.count, "every tile is shown or counted",
                sourceLocation: sourceLocation)
        // The owner's order: shown tiles keep their order (a dropped one only leaves a gap in it);
        // with none left out, they are the tiles themselves.
        let positions = plan.tiles.compactMap { drawn in tiles.firstIndex { $0.id == drawn.tile.id } }
        #expect(positions.count == plan.tiles.count && positions == positions.sorted() && Set(positions).count == positions.count,
                "the owner's order", sourceLocation: sourceLocation)
        if plan.hiddenCount == 0 {
            #expect(plan.tiles.map(\.tile.id) == tiles.map(\.id), sourceLocation: sourceLocation)
        }
    }

    @Test func roomEnoughEveryTileIsStackedWithItsWholeName() {
        let tiles = ["Coffee", "Fan", "Lamp", "Guest"].map { Self.tile($0) }
        let plan = Self.plan(tiles)
        #expect(plan.grid == PanelTileGrid(columns: 2, rows: 2))
        #expect(plan.nameStep == .full)
        #expect(plan.tiles.allSatisfy { $0.stacked && !$0.shortened })
        #expect(plan.tiles.map(\.name) == ["Coffee", "Fan", "Lamp", "Guest"])
        Self.expectNeverClipped(plan, of: tiles, width: 200, height: 120)
    }

    /// Layout first: too short for stacked, so compact at the drawn heights, before any name gives way.
    @Test func tooShortForStackedTheTilesAreCompactFirst() {
        let tiles = ["Coffee", "Fan", "Lamp", "Guest"].map { Self.tile($0) }
        // A row of 33: compact (3+14+1+15+3 = 36) doesn't fit either, so 2 rows can't; at 80 a row is 37.
        let plan = Self.plan(tiles, height: 80)
        #expect(plan.grid == PanelTileGrid(columns: 2, rows: 2))
        #expect(plan.nameStep == .full, "the names keep their size")
        #expect(plan.tiles.allSatisfy { !$0.stacked }, "compact: the state beside the glyph")
        Self.expectNeverClipped(plan, of: tiles, width: 200, height: 80)
    }

    /// Measured, not estimated: a tile is stacked exactly when its drawn height fits the row.
    @Test func stackedExactlyWhenTheDrawnHeightFits() {
        let tiles = [Self.tile("Coffee"), Self.tile("Fan")]
        // One row of two (≤2 tiles take the body): stacked = 3+14+1+1+15+1+13+3 = 51.
        #expect(Self.plan(tiles, height: 51).tiles.allSatisfy { $0.stacked })
        #expect(Self.plan(tiles, height: 50.9).tiles.allSatisfy { !$0.stacked })
    }

    /// Step 2: a name too long at its size makes every name step down together, one step.
    @Test func aLongNameStepsEveryNameDownTogether() {
        // Inner width 81: "Kitchen pendants" is 16 letters, 96 pt at 6, 80 pt at 5 (one line).
        let tiles = [Self.tile("Kitchen pendants"), Self.tile("Fan"), Self.tile("Lamp"), Self.tile("Guest")]
        let plan = Self.plan(tiles, height: 120)
        // At 6 pt it wraps to two lines ("Kitchen" / "pendants", each ≤ 81): whole, so no step needed.
        #expect(plan.nameStep == .full)
        #expect(plan.tiles[0].nameLines == ["Kitchen", "pendants"])
        let threeWords = [Self.tile("Big kitchen pendants"), Self.tile("Fan"), Self.tile("Lamp"), Self.tile("Guest")]
        // 6 pt: "Big kitchen" 66, "pendants" 48 → 2 lines; fine. At height 80 two lines don't fit compact.
        let short = Self.plan(threeWords, height: 80)
        #expect(short.nameStep == .stepped, "every name one step down together")
        Self.expectNeverClipped(short, of: threeWords, width: 200, height: 80)
    }

    /// Step 3: a name that still doesn't fit takes its first word; only that name.
    @Test func aNameThatStillDoesntFitTakesItsFirstWordAlone() {
        let tiles = [Self.tile("Downstairs hallway ceiling"), Self.tile("Fan"), Self.tile("Lamp"), Self.tile("Guest")]
        // Height 80: rows of 37 hold one line of name only (compact 36 at 6 pt, 35 at 5 pt).
        let plan = Self.plan(tiles, height: 80)
        #expect(plan.nameStep == .stepped)
        #expect(plan.tiles[0].nameLines == ["Downstairs"] && plan.tiles[0].shortened)
        #expect(plan.tiles.dropFirst().allSatisfy { !$0.shortened }, "the others keep their whole names")
        Self.expectNeverClipped(plan, of: tiles, width: 200, height: 80)
    }

    /// Step 4: a name that can't fit a half-width tile even as its first word, one step down, is
    /// dropped from this grid: its slot goes to the next tile, and the card keeps its grid.
    @Test func aNameTooWideForItsTileIsDroppedNotTheCard() {
        let tiles = [Self.tile("Dehumidifier-basement"), Self.tile("Fan"), Self.tile("Lamp"), Self.tile("Guest")]
        // 21 letters: 105 pt at 5 pt, wider than a half tile (81).
        let plan = Self.plan(tiles, height: 120)
        #expect(plan.grid == PanelTileGrid(columns: 2, rows: 2))
        #expect(plan.tiles.map(\.name) == ["Fan", "Lamp", "Guest"])
        #expect(plan.moreLabel == "+1 more")
        Self.expectNeverClipped(plan, of: tiles, width: 200, height: 120)
    }

    /// The reviewer's case: one giant name with three ordinary ones keeps the other three, "+1 more".
    @Test func aTileThatNeverFitsIsDroppedAndItsSlotFilled() {
        let giant = Self.tile(String(repeating: "W", count: 60))
        let tiles = [giant, Self.tile("Fan"), Self.tile("Lamp"), Self.tile("Guest")]
        let plan = Self.plan(tiles, height: 120)
        #expect(plan.grid == PanelTileGrid(columns: 2, rows: 2))
        #expect(plan.tiles.map(\.name) == ["Fan", "Lamp", "Guest"])
        #expect(plan.moreLabel == "+1 more")
        Self.expectNeverClipped(plan, of: tiles, width: 200, height: 120)
    }

    /// Step 5: fewer, wider tiles only when the grid itself can't hold them: here every state line
    /// is too wide for a half tile even at its smallest size, so one column, never a "…".
    @Test func aStateLineTooWideForHalfATileMeansFewerWiderTiles() {
        let reading = "Unavailable since 9:05 PM"   // 125 pt, 100 pt at 0.8: wider than the 63 pt slot
        let tiles = ["Fan", "Lamp", "Guest"].map { Self.tile($0, reading: reading) }
        let plan = Self.plan(tiles, height: 120)
        #expect(plan.grid.columns == 1)
        #expect(plan.tiles.allSatisfy { $0.reading == reading })
        Self.expectNeverClipped(plan, of: tiles, width: 200, height: 120)
    }

    /// A stacked tile's state line takes the tile's full width (as on main): its fuller line shows.
    @Test func aStackedStateLineUsesTheFullTileWidth() {
        let tiles = [Self.tile("Fixture", reading: "On · 80%", id: "light.a", tieBreaker: "Fixture 1"),
                     Self.tile("Fixture", reading: "On · 80%", id: "light.b", tieBreaker: "Fixture 2")]
        let plan = Self.plan(tiles, height: 120)
        #expect(plan.tiles.allSatisfy { $0.stacked })
        // Beside the glyph (63 pt) only "Fixture 1" fits; across the tile (81 pt) "On · Fixture 1" does.
        #expect(plan.tiles.map(\.reading) == ["On · Fixture 1", "On · Fixture 2"])
        Self.expectNeverClipped(plan, of: tiles, width: 200, height: 120)
    }

    /// Word segmentation: an emoji never stands alone as a "first word".
    @Test func anEmojiStaysWithItsWord() {
        #expect(panelFirstWord("🛋️ Living room") == "🛋️ Living")
        #expect(panelFirstWord("Coffee maker") == "Coffee")
        #expect(panelFirstWord("🎄🎄") == nil, "no letters: no word to shorten to")
        #expect(panelBreakPieces("🛋️ Living room").map { $0.trimmingCharacters(in: .whitespaces) } == ["🛋️ Living", "room"])
    }

    /// Two names that would both shorten to "Kitchen" can't be told apart: never drawn alike.
    @Test func shortenedNamesNeverReadAlike() {
        let tiles = [Self.tile("Kitchen ceiling lights over island"), Self.tile("Kitchen pendant lights over sink")]
        for height: CGFloat in [40, 60, 120] {
            let plan = Self.plan(tiles, width: 120, height: height)
            let names = plan.tiles.map(\.name)
            #expect(Set(names).count == names.count, "\(names)")
            Self.expectNeverClipped(plan, of: tiles, width: 120, height: height)
        }
    }

    /// More than the grid holds: the first four in the owner's order, and "+N more" fits below.
    @Test func moreThanTheGridHoldsShowsTheFirstAndCountsTheRest() {
        let tiles = (1...7).map { Self.tile("Tile \($0)") }
        let plan = Self.plan(tiles, height: 120)
        #expect(plan.tiles.map(\.tile.name) == ["Tile 1", "Tile 2", "Tile 3", "Tile 4"])
        #expect(plan.moreLabel == "+3 more")
        Self.expectNeverClipped(plan, of: tiles, width: 200, height: 120)
    }

    /// A large card keeps every row of its grid, so a few tiles stay tile-sized.
    @Test func aLargeCardKeepsItsRows() {
        let tiles = [Self.tile("Coffee"), Self.tile("Fan")]
        let plan = Self.plan(tiles, height: 260, size: .large)
        #expect(plan.rows == plan.grid.rows && plan.grid.rows > 1)
        Self.expectNeverClipped(plan, of: tiles, width: 200, height: 260)
    }

    /// The sweep: every width and height a small card meets, with long, short and odd names. Each
    /// plan holds the never-clipped rules; a shorter body never shows more tiles.
    @Test func theSweepNeverClips() {
        let names = ["Coffee maker", "Bedroom fan", "Corner lamp", "Guest mode", "Movie time", "Downstairs hallway ceiling",
                     "Dehumidifier-basement", "TV", "Porch light by the front door"]
        let tiles = names.enumerated().map { Self.tile($1, reading: $0 % 3 == 0 ? "" : "Last: 9:05 PM", id: "fav.\($0)") }
        for width: CGFloat in stride(from: 110, through: 260, by: 15) {
            var previous = Int.max
            for height: CGFloat in stride(from: 150, through: 20, by: -10) {
                let plan = Self.plan(tiles, width: width, height: height)
                Self.expectNeverClipped(plan, of: tiles, width: width, height: height)
                #expect(plan.tiles.count <= previous, "w \(width) h \(height)")
                previous = plan.tiles.count
            }
        }
    }

    @Test func theGridOrderIsF108s() {
        #expect(PanelSize.medium.tileGrids == [PanelTileGrid(columns: 2, rows: 2), PanelTileGrid(columns: 2, rows: 1),
                                               PanelTileGrid(columns: 1, rows: 2), PanelTileGrid(columns: 1, rows: 1)])
        #expect(PanelSize.large.tileGrids.first == PanelTileGrid(columns: 2, rows: 4))
        #expect(PanelSize.large.tileGrids.suffix(2) == [PanelTileGrid(columns: 1, rows: 2), PanelTileGrid(columns: 1, rows: 1)])
    }

    @Test func wholeWordLinesNeverCutAWord() {
        let fits: (String) -> Bool = { $0.count <= 8 }
        #expect(panelWholeWordLines("Bedroom fan", lines: 2, fits: fits) == ["Bedroom", "fan"])
        #expect(panelWholeWordLines("Dehumidifier", lines: 2, fits: fits) == nil)
        #expect(panelWholeWordLines("a b c d e f g h i j k", lines: 2, fits: { $0.count <= 3 }) == nil)
    }

    /// F-100 for tiles: the widget view plans the grid in code and offers `ViewThatFits` nothing.
    @Test func theTileViewHasNoViewThatFits() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        for file in ["Shared/Panels/BeaconTilePanelView.swift", "Shared/Panels/BeaconPanelTile.swift"] {
            let text = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
            #expect(!text.contains("ViewThatFits("), "\(file)")
            #expect(!text.contains("panelFittedText(") && !text.contains("TightEllipsis"), "\(file): no … cuts")
        }
        let view = try String(contentsOf: root.appendingPathComponent("Shared/Panels/BeaconTilePanelView.swift"), encoding: .utf8)
        #expect(view.contains("panelTilePlan("))
    }
}
