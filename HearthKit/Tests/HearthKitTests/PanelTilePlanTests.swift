import CoreGraphics
import Foundation
import Testing
@testable import HearthKit

/// QA-116 / F-108 fit audit for the Favourites and Quick actions tiles: layout first (stacked only
/// if it fits at the drawn line heights), then the names step down together, then a name takes its
/// first word, then that name alone gets smaller, breaks at a syllable or takes a full row (F-108e),
/// and fewer tiles only when the height runs out. Never clipped, never "…", never a tile
/// without its name. Measured with a fixed-width font, so every width and height is exact.
@Suite("Favourites / Quick tiles: F-108's measured fit and drop order", .takesTurns)
struct PanelTilePlanTests {
    /// The medium card's metrics (PanelMetrics), at growth 1.
    static let geometry = PanelTileGeometry(gap: 6, horizontalPadding: 8, verticalPadding: 3, glyph: 14, glyphGap: 4,
                                            glyphBottomGap: 1, lineGap: 1, moreGap: 2)
    /// 6 pt a letter as designed, 5 pt one step down; lines 15 / 14 pt; state lines 13 pt at scale 1.
    static let measure = PanelTileMeasure(
        name: { text, font in CGFloat(text.count) * (font.step == .full ? 6 : 5) * font.scale },
        nameHeight: { lines, font in CGFloat(lines.count) * (font.step == .full ? 15 : 14) * font.scale },
        reading: { text, scale in CGFloat(text.count) * 5 * scale },
        readingHeight: { _, scale in (13 * scale).rounded(.up) },
        moreLineHeight: 13)
    static let scales: [CGFloat] = [1, 0.9, 0.8]

    static func tile(_ name: String, reading: String = "On", id: String? = nil, tieBreaker: String? = nil) -> PanelTile {
        PanelTile(id: id ?? "switch.\(name.lowercased().replacingOccurrences(of: " ", with: "_"))", name: name,
                  reading: reading, icon: "power", lit: true, live: true, turnOn: false, tieBreaker: tieBreaker)
    }

    /// Where the words of these tests break; any other word has no break.
    static func hyphens(_ word: String, _ name: String) -> [String.Index] {
        let syllables = ["Dehumidifier": ["De", "hu", "mid", "i", "fi", "er"], "Bathroom": ["Bath", "room"],
                         "Wohnzimmerbeleuchtung": ["Wohnzimmer", "beleuchtung"]][word] ?? []
        return syllables.indices.dropFirst().map { word.index(word.startIndex, offsetBy: syllables[..<$0].joined().count) }
    }

    static func plan(_ tiles: [PanelTile], width: CGFloat = 200, height: CGFloat = 120, size: PanelSize = .medium, countShown: Bool = true, notice: CGFloat = 0,
                     hyphens: @escaping (String, String) -> [String.Index] = hyphens) -> PanelTilePlan {
        panelTilePlan(tiles, grids: size.tileGrids, size: CGSize(width: width, height: height), geometry: geometry,
                      measure: measure, readingScales: scales, keepsRows: size == .large, countShown: countShown,
                      notice: notice, hyphens: hyphens)
    }

    /// What every plan must hold, whatever it chose.
    static func expectNeverClipped(_ plan: PanelTilePlan, of tiles: [PanelTile], width: CGFloat, height: CGFloat,
                                   sourceLocation: SourceLocation = #_sourceLocation) {
        let g = geometry
        #expect(plan.tileRows.count <= plan.rows, sourceLocation: sourceLocation)
        for row in plan.tileRows {
            let columns = row.contains { $0.fullWidth } ? 1 : plan.grid.columns
            #expect(row.count <= columns, "a full-width tile has its row to itself", sourceLocation: sourceLocation)
        }
        for drawn in plan.tiles {
            let inner = (drawn.fullWidth ? width : plan.columnWidth) - 2 * g.horizontalPadding
            let font = PanelTileNameFont(plan.nameStep, scale: drawn.nameScale)
            #expect((drawn.nameScale >= 9.0 / 11 || !drawn.tile.messageLines.isEmpty) && drawn.nameScale <= 1, "a name is never under 9 pt", sourceLocation: sourceLocation)
            #expect(!drawn.nameLines.isEmpty, "never a tile without its name", sourceLocation: sourceLocation)
            #expect(drawn.nameLines.count <= PanelTileLimits.nameLines, sourceLocation: sourceLocation)
            #expect(!drawn.name.contains("…") || drawn.tile.messageLines.contains { $0.contains("…") }, "never …",
                    sourceLocation: sourceLocation)
            for line in drawn.nameLines {
                #expect(measure.name(line, font) <= inner, "\(line) fits its line", sourceLocation: sourceLocation)
            }
            #expect(drawn.height <= plan.rowHeight, "\(drawn.tile.name) fits its row", sourceLocation: sourceLocation)
            #expect(drawn.nameHeight == measure.nameHeight(drawn.nameLines, font), "measured as drawn",
                    sourceLocation: sourceLocation)
            // The state line fits whole where it is drawn: never "…".
            let slot = drawn.stacked ? inner : inner - g.glyph - g.glyphGap
            #expect(drawn.reading.isEmpty || measure.reading(drawn.reading, drawn.readingScale) <= slot,
                    "\(drawn.reading) fits", sourceLocation: sourceLocation)
            // The last resort's name stands beside its glyph, alone in its row; its words may be its message.
            #expect(!drawn.glyphAndName || (plan.tiles.count == 1 && drawn.fullWidth && drawn.reading.isEmpty),
                    sourceLocation: sourceLocation)
            // A message in the name's place is one of the tile's own.
            let message = drawn.name.replacingOccurrences(of: "\n", with: " ")
            if drawn.reading.isEmpty, !drawn.tile.messageLines.isEmpty {
                #expect(drawn.tile.messageLines.contains { $0.replacingOccurrences(of: " ·", with: "") == message.replacingOccurrences(of: " ·", with: "") }
                        || message.contains("- "), "\(message)", sourceLocation: sourceLocation)
                continue
            }
            // Its words are the tile's own, in order: the whole name or its first word, or that word
            // broken at one of its syllables.
            let broken = drawn.nameLines.first?.hasSuffix("-") == true && drawn.nameLines.count == 2
            let words = broken ? drawn.nameLines[0].dropLast() + drawn.nameLines[1]
                : drawn.name.replacingOccurrences(of: "\n", with: " ")
            #expect(words == drawn.tile.name || (drawn.shortened && words == panelFirstWord(drawn.tile.name)),
                    "\(words)", sourceLocation: sourceLocation)
        }
        #expect(plan.drawnHeight(gap: g.gap, moreGap: g.moreGap) <= height + 0.001, "the grid fits the body",
                sourceLocation: sourceLocation)
        // F-106h: "+N more" only ever under a row; a count that isn't drawn is spoken.
        #expect(plan.moreLabel == nil || plan.rows > 0, "never a lone +N more", sourceLocation: sourceLocation)
        #expect(plan.hiddenCount == 0 || (plan.moreLabel == nil) != (plan.spokenMoreLabel == nil),
                "a hidden count is drawn or spoken", sourceLocation: sourceLocation)
        #expect(plan.tiles.count + plan.hiddenCount == tiles.count, "every tile is shown or counted",
                sourceLocation: sourceLocation)
        // The owner's order: shown tiles keep their order (a dropped one only leaves a gap in it);
        // with none left out, they are the tiles themselves.
        // (a full row in the middle of a pair lets the pair's second tile move up beside the first).
        let positions = plan.tileRows.map { row in row.compactMap { drawn in tiles.firstIndex { $0.id == drawn.tile.id } } }
        let firsts = positions.compactMap(\.first), all = positions.flatMap { $0 }
        #expect(all.count == plan.tiles.count && Set(all).count == all.count && firsts == firsts.sorted()
                && positions.allSatisfy { $0 == $0.sorted() }, "the owner's order", sourceLocation: sourceLocation)
        if plan.hiddenCount == 0, plan.tiles.allSatisfy { !$0.fullWidth } {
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

    /// Step 5: a name that fits no tile of this card, not even one column wide, is dropped: its slot
    /// goes to the next tile, and the card keeps its grid.
    @Test func aNameTooWideForItsTileIsDroppedNotTheCard() {
        let tiles = [Self.tile("Dehumidifier-basement-north"), Self.tile("Fan"), Self.tile("Lamp"), Self.tile("Guest")]
        // 27 letters, no break: 110 pt at the floor, wider than this card's one column (110 - 16 = 94).
        let plan = Self.plan(tiles, width: 110, height: 120)
        #expect(plan.grid == PanelTileGrid(columns: 2, rows: 2))
        #expect(plan.tiles.map(\.name) == ["Fan", "Lamp", "Guest"])
        #expect(plan.moreLabel == "+1 more")
        Self.expectNeverClipped(plan, of: tiles, width: 110, height: 120)
    }

    /// F-108e step 3: only the name that doesn't fit gets smaller; the other tiles don't change.
    @Test func onlyTheNameThatDoesntFitGetsSmaller() {
        let tiles = [Self.tile("Dehumidifier"), Self.tile("Fan"), Self.tile("Lamp"), Self.tile("Guest")]
        // Half a row of 140 leaves 51 pt: 60 pt one step down, 49 pt at the 9 pt floor.
        let plan = Self.plan(tiles, width: 140)
        #expect(plan.tiles.map(\.name) == ["Dehumidifier", "Fan", "Lamp", "Guest"] && plan.nameStep == .stepped)
        #expect(plan.tiles.map(\.nameScale) == [9.0 / 11, 1, 1, 1])
        #expect(plan.tiles.allSatisfy { !$0.fullWidth })
        Self.expectNeverClipped(plan, of: tiles, width: 140, height: 120)
        // "Hall Dehumidifier": its first word fits, so nothing gets smaller.
        #expect(Self.plan([Self.tile("Hall Dehumidifier")] + tiles.dropFirst(), width: 140).tiles[0].name == "Hall")
    }

    /// F-108e step 4: still too wide at the floor, it breaks at a syllable, at the largest size that
    /// fits, and VoiceOver reads the whole name. No tile leaves the card.
    @Test func aNameTooWideAtTheFloorBreaksAtASyllable() {
        let tiles = [Self.tile("Dehumidifier"), Self.tile("Fan"), Self.tile("Lamp"), Self.tile("Guest")]
        let plan = Self.plan(tiles, width: 120)   // 41 pt: 49 at the floor; "Dehumid-" is 40 at the stepped size
        #expect(plan.tiles.map(\.nameLines) == [["Dehumid-", "ifier"], ["Fan"], ["Lamp"], ["Guest"]])
        #expect(plan.tiles[0].nameScale == 1 && plan.hiddenCount == 0)
        #expect(plan.spokenLabel(plan.tiles[0]) == "Dehumidifier, On")
        Self.expectNeverClipped(plan, of: tiles, width: 120, height: 120)
    }

    /// F-108e: with no break, that one tile takes a full row in its own place, compact, and the others
    /// stay half a row. Last of four, the three before it fill the rows: it is counted, never them.
    @Test func aNameWithNoBreakTakesAFullRowBesideTheOthers() {
        let names = ["Fan", "Lamp", "Guest"]
        let last = names.map { Self.tile($0) } + [Self.tile("Dehumidifier-basement")]
        #expect(Self.plan(last).tileRows.map { $0.map(\.name) } == [["Fan", "Lamp"], ["Guest"]])
        #expect(Self.plan(last).moreLabel == "+1 more")
        Self.expectNeverClipped(Self.plan(last), of: last, width: 200, height: 120)
        for index in 0...2 {
            var tiles = names.map { Self.tile($0) }
            tiles.insert(Self.tile("Dehumidifier-basement"), at: index)
            let plan = Self.plan(tiles)
            #expect(plan.grid == PanelTileGrid(columns: 2, rows: 2) && plan.moreLabel == "+1 more", "\(index)")
            let wide = plan.tiles.filter(\.fullWidth)
            #expect(wide.map(\.name) == ["Dehumidifier-basement"] && wide.allSatisfy { !$0.stacked }, "\(index)")
            #expect(plan.tiles.filter { !$0.fullWidth }.map(\.name) == ["Fan", "Lamp"], "\(index)")
            #expect(plan.tiles.filter { !$0.fullWidth }.allSatisfy { $0.nameScale == 1 }, "\(index)")
            Self.expectNeverClipped(plan, of: tiles, width: 200, height: 120)
        }
    }

    /// F-108e: the owner's order wins. On a card with one row a long name first is drawn, alone if it
    /// must be; in the middle or last it finds no row of its own, so the next that fits is drawn and it
    /// is counted.
    @Test func aLongNameIsNeverPassedOverWhileItFitsItsPlace() {
        func drawn(_ names: [String], width: CGFloat = 200, height: CGFloat) -> PanelTilePlan {
            Self.plan(names.map { Self.tile($0) }, width: width, height: height)
        }
        let long = "Dehumidifier-basement"
        for height: CGFloat in [36, 52] {
            #expect(drawn([long, "Fan", "Lamp"], height: height).tiles.map(\.name) == [long], "h \(height)")
            let middle = drawn(["Fan", long, "Lamp"], height: height), last = drawn(["Fan", "Lamp", long], height: height)
            #expect(middle.tiles.map(\.name) == ["Fan", "Lamp"] && middle.hiddenCount == 1, "h \(height)")
            #expect(last.tiles.map(\.name) == ["Fan", "Lamp"] && last.hiddenCount == 1, "h \(height)")
            for plan in [middle, last] { #expect((plan.moreLabel ?? plan.spokenMoreLabel) == "+1 more", "counted") }
        }
        // Too low for its tile with a state line (49 on two lines), the first is still not passed over: its glyph and name.
        let first = drawn(["Wohnzimmerbeleuchtung", "Fan"], width: 90, height: 36)
        #expect(first.tiles.map(\.name) == ["Wohnzimmer-\nbeleuchtung"] && first.tiles[0].glyphAndName, "\(first.tiles.map(\.name))")
        // A name that fits nothing at all gives its place to the next, and is counted.
        let never = drawn([String(repeating: "W", count: 60), "Fan", "Lamp"], height: 36)
        #expect(never.tiles.map(\.name) == ["Fan", "Lamp"] && never.hiddenCount == 1)
    }

    /// F-108e: what a tap came to is never lost, whatever the size, the names, or the tile's place:
    /// a tapped tile the card has room for is drawn with its message, on the state line or in the
    /// name's place, down to the last resort.
    @Test func aTapsMessageIsNeverLost() async {
        let forms = [["Not sent · Try again", "Not sent · Retry", "Not sent"],
                     ["No answer · Check again", "No answer · Check", "No answer"], ["Not confirmed"], ["Running…", "Running"]]
        let names = ["Coffee maker", "Fan", "Dehumidifier", "Lamp", "Porch light by the front door"]
        for lines in forms {
            for place in names.indices {
                let tiles = names.enumerated().map { index, name -> PanelTile in
                    index == place ? PanelTile(id: "t\(index)", name: name, reading: lines[0], icon: "power", lit: true, live: true,
                                               turnOn: true, tieBreaker: "Fixture 3", shortReadings: Array(lines.dropFirst()),
                                               showsTap: true) : Self.tile(name, id: "t\(index)")
                }
                for width: CGFloat in stride(from: 90, through: 260, by: 34) {
                    await Task.yield()
                    for height: CGFloat in stride(from: 150, through: 36, by: -12) {
                        let plan = Self.plan(tiles, width: width, height: height)
                        Self.expectNeverClipped(plan, of: tiles, width: width, height: height)
                        let plain = tiles.map { $0.id == "t\(place)" ? Self.tile($0.name, reading: "", id: $0.id) : $0 }
                        guard Self.plan(plain, width: width, height: height).tiles.contains(where: { $0.tile.id == "t\(place)" }) else { continue }
                        let drawn = plan.tiles.first { $0.tile.id == "t\(place)" }
                        let words = ((drawn?.reading ?? "") + " " + (drawn?.name ?? "")).replacingOccurrences(of: "\n", with: " ")
                        #expect(words.contains(lines.last ?? "?"), "\(lines[0]) in place \(place), \(width)x\(height): \(words)")
                    }
                }
            }
        }
    }

    /// A message too long for the state line takes its own tile's name place; the other
    /// tiles stay: on a large card at the largest text it never empties the card.
    @Test func aMessageInTheNamesPlaceLeavesTheOtherTiles() async {
        let tapped = PanelTile(id: "a", name: "Fan", reading: "Not confirmed", icon: "power", lit: true, live: true,
                               turnOn: true, showsTap: true)
        var beside = 0
        for width: CGFloat in stride(from: 50, through: 120, by: 5) {
            await Task.yield()
            for height: CGFloat in stride(from: 100, through: 300, by: 50) {
                let plan = Self.plan([tapped, Self.tile("Lamp"), Self.tile("Desk")], width: width, height: height, size: .large)
                guard let drawn = plan.tiles.first(where: { $0.tile.id == "a" }), drawn.reading.isEmpty else { continue }
                #expect(drawn.name.replacingOccurrences(of: "\n", with: " ") == "Not confirmed", "\(width)x\(height)")
                if plan.tiles.count > 1 { beside += 1 }
            }
        }
        #expect(beside > 0, "no size draws the message in the name's place beside another tile")
    }

    /// The same down to the last resort, and VoiceOver still names the tile.
    @Test func theLastResortDrawsATapsMessage() {
        let tile = PanelTile(id: "a", name: "Fan", reading: "No answer · Check again", icon: "power", lit: true, live: true,
                             turnOn: true, shortReadings: ["No answer · Check", "No answer"], showsTap: true)
        let plan = Self.plan([tile, Self.tile("Lamp")], height: 34)
        #expect(plan.tiles.count == 1 && plan.tiles[0].glyphAndName && plan.tiles[0].name.hasPrefix("No answer"))
        #expect(plan.spokenLabel(plan.tiles[0]) == "Fan, No answer · Check again, +1 more")
        #expect(Self.plan([tile], width: 100, height: 34).tiles.map(\.nameLines) == [["No answer"]])
    }

    /// F-108e step 5: a row too low is not a reason to shrink a name; only the height takes tiles away,
    /// and "+N more" gives up its line before the card shows less than a row of tiles.
    @Test func aLowRowNeverShrinksAName() {
        let tiles = ["Fan", "Lamp", "Guest", "Desk"].map { Self.tile($0) }
        for height: CGFloat in stride(from: 120, through: 36, by: -2) {
            let plan = Self.plan(tiles, height: height)
            #expect(plan.tiles.allSatisfy { $0.nameScale == 1 && !$0.fullWidth }, "h \(height)")
            #expect(plan.tiles.count >= 2, "h \(height)")
        }
    }

    /// F-108e: "+N more" gives up its line rather than leave one tile where two fit; with room for both
    /// it stays.
    @Test func theMoreLineNeverCostsTheSecondTile() {
        let tiles = [Self.tile("Dehumidifier"), Self.tile("Fan"), Self.tile("Lamp"), Self.tile("Guest")]
        // The broken name's tile is 49 tall: with the line (15) only 37 is left, one full-width tile.
        let plan = Self.plan(tiles, width: 120, height: 52)
        #expect(plan.tiles.map(\.nameLines) == [["Dehumid-", "ifier"], ["Fan"]])
        #expect(plan.moreLabel == nil && plan.spokenMoreLabel == "+2 more")
        #expect(Self.plan(tiles, width: 120, height: 64).moreLabel == "+2 more")
        Self.expectNeverClipped(plan, of: tiles, width: 120, height: 52)
    }

    /// F-108e: the line never passes over a long name for a later tile: beside it only [Fan, Lamp] fit
    /// (37 pt), without it the broken name (49) does, in the owner's order.
    @Test func theMoreLineNeverPassesOverALongName() {
        let tiles = [Self.tile("Fan"), Self.tile("Dehumidifier"), Self.tile("Lamp"), Self.tile("Guest")]
        let plan = Self.plan(tiles, width: 120, height: 52)
        #expect(plan.tiles.map(\.name) == ["Fan", "Dehumid-\nifier"] && plan.moreLabel == nil, "\(plan.tiles.map(\.name))")
        #expect(plan.spokenMoreLabel == "+2 more")
        // A header with no room for the count keeps the line: the long name is passed over, and counted there.
        let line = Self.plan(tiles, width: 120, height: 52, countShown: false)
        #expect(line.tiles.map(\.name) == ["Fan", "Lamp"] && line.moreLabel == "+2 more", "\(line.tiles.map(\.name))")
        // Where no tile is passed over, the line stays.
        #expect(Self.plan([tiles[0], tiles[2], tiles[3], tiles[1]], width: 120, height: 52).moreLabel == "+2 more")
        Self.expectNeverClipped(plan, of: tiles, width: 120, height: 52)
    }

    /// F-108e: a name with no break fits this card's full row (184), so it is never dropped to keep
    /// four tiles.
    @Test func aNameThatFitsAFullRowIsNeverDroppedForMoreTiles() {
        let tiles = [Self.tile("Dehumidifier-basement"), Self.tile("Fan"), Self.tile("Lamp"), Self.tile("Guest")]
        let plan = Self.plan(tiles, height: 120)
        #expect(plan.tileRows.map { $0.map(\.name) } == [["Dehumidifier-basement"], ["Fan", "Lamp"]])
        #expect(plan.moreLabel == "+1 more")
        Self.expectNeverClipped(plan, of: tiles, width: 200, height: 120)
    }

    /// F-106h: with no room for a row and the line, the row wins and the count is only spoken.
    @Test func aRowWinsOverALoneMoreLine() throws {
        let tiles = (1...5).map { Self.tile("Tile \($0)") }
        for height: CGFloat in [36, 38, 40] {
            let plan = Self.plan(tiles, height: height)
            #expect(plan.tiles.map(\.name) == ["Tile 1", "Tile 2"], "h \(height)")
            #expect(plan.moreLabel == nil && plan.spokenMoreLabel == "+3 more", "h \(height)")
            #expect(plan.spokenLabel(try #require(plan.tiles.last)) == "Tile 2, On, +3 more")
            #expect(plan.spokenLabel(plan.tiles[0]) == "Tile 1, On")
            Self.expectNeverClipped(plan, of: tiles, width: 200, height: height)
        }
        // One point more than a row (36) and the line (15): both are drawn, and it is not said twice.
        let both = Self.plan(tiles, height: 52)
        #expect(both.moreLabel == "+3 more" && both.spokenMoreLabel == nil)
        #expect(both.spokenLabel(try #require(both.tiles.last)) == "Tile 2, On")
    }

    /// F-108e's last resort: no tile fits, so one is drawn across the card, its glyph and name only;
    /// VoiceOver still reads its state and the hidden count.
    @Test func whenNoTileFitsOneGlyphAndNameIsDrawn() {
        let tiles = (1...5).map { Self.tile("Tile \($0)") }
        for height: CGFloat in [34, 28, 20] {
            let plan = Self.plan(tiles, height: height)
            #expect(plan.tiles.count == 1 && plan.tiles[0].glyphAndName && plan.tiles[0].reading.isEmpty, "h \(height)")
            #expect(plan.moreLabel == nil && plan.spokenLabel(plan.tiles[0]) == "Tile 1, On, +4 more")
            Self.expectNeverClipped(plan, of: tiles, width: 200, height: height)
        }
        #expect(!Self.plan(tiles, height: 36).tiles.contains { $0.glyphAndName }, "a tile with its state whenever one fits")
        // The name gives way as in a tile: 24 pt beside the glyph holds no name, so the next one that fits is drawn.
        let narrow = [Self.tile("Dehumidifier-basement"), Self.tile("Fan")]
        #expect(Self.plan(narrow, width: 60, height: 30).tiles.map(\.name) == ["Fan"])
    }

    /// A message that matters more takes the name's place there, and VoiceOver reads both.
    @Test func aMessageTakesTheLastResortsNamesPlace() {
        let gone = PanelTile(id: "a", name: "Fan", reading: "Unavailable", icon: "power", lit: false, live: false, turnOn: false)
        let plan = Self.plan([gone, Self.tile("Lamp")], height: 24)
        #expect(plan.tiles.map(\.name) == ["Unavailable"])
        #expect(plan.spokenLabel(plan.tiles[0]) == "Fan, Unavailable, +1 more")
        // With room for a whole tile the name stays, over its state line.
        #expect(Self.plan([gone, Self.tile("Lamp")], height: 60).tiles.map(\.name) == ["Fan", "Lamp"])
        #expect(gone.messageLines == ["Unavailable"] && Self.tile("Fan").messageLines.isEmpty)
    }

    /// On and off never differ by colour alone: the filled glyph is on, its outline off.
    @Test func onAndOffHaveTheirOwnGlyphs() {
        let system: Set<String> = ["lightbulb", "lightbulb.fill", "fanblades", "fanblades.fill", "power", "power.circle",
                                   "power.circle.fill", "switch.2"]
        func pair(_ icon: String) -> [String] { [true, false].map { panelOnOffGlyph(icon, on: $0, exists: system.contains) } }
        #expect(pair("lightbulb.fill") == ["lightbulb.fill", "lightbulb"])
        #expect(pair("power") == ["power.circle.fill", "power.circle"])
        #expect(pair("switch.2") == ["circle.fill", "circle"], "no pair of its own")
    }

    /// The count goes to the header only while "+N more" has no line of its own.
    @Test func theHeaderCountsWhatTheMoreLineCannot() {
        let tiles = (1...5).map { Self.tile("Tile \($0)") }
        #expect(panelCountedTitle("Favourites", total: 5, plan: Self.plan(tiles, height: 40)) == "Favourites · 5")
        #expect(panelCountedTitle("Favourites", total: 5, plan: Self.plan(tiles, height: 120)) == nil)
        #expect(panelCountedTitle("Favourites", total: 2, plan: Self.plan(Array(tiles.prefix(2)), height: 120)) == nil)
    }

    /// A body too short for any row draws nothing, never the lone line.
    @Test func noRowAtAllDrawsNoLoneMoreLine() {
        let plan = Self.plan((1...5).map { Self.tile("Tile \($0)") }, height: 15)
        #expect(plan.tiles.isEmpty && plan.moreLabel == nil && plan.spokenMoreLabel == "+5 more")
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

    /// A state too long for its tile's place moves nothing (#304 P1): the line is left off, never cut with "…",
    /// and VoiceOver reads it.
    @Test func aStateLineTooWideForItsPlaceIsLeftOffAndSpoken() {
        let reading = "Last: yesterday 9:05 PM"   // 115 pt, 92 pt at 0.8: wider than the 81 pt tile
        let tiles = ["Fan", "Lamp", "Guest"].map { Self.tile($0, reading: reading) }
        let plan = Self.plan(tiles, height: 120), short = Self.plan(tiles.map { Self.tile($0.name) }, height: 120)
        #expect(plan.tileRows.map(\.count) == short.tileRows.map(\.count) && plan.tiles.map(\.name) == ["Fan", "Lamp", "Guest"])
        #expect(plan.tiles.allSatisfy { $0.reading.isEmpty } && plan.spokenLabel(plan.tiles[0]) == "Fan, \(reading)")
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

    /// Names shorten to a whole word a person would say, never to a piece cut at a symbol.
    @Test func hyphensSlashesAndSymbolsNeverBreakAName() {
        let firstWords = ["Wi-Fi router plug": "Wi-Fi", "A/C bedroom": "A/C", "Fan #2": "Fan",
                          "Porch & patio lights": "Porch", "Porch, back": "Porch", "Lamp (left)": "Lamp",
                          "(Den) lamp": "(Den)", "#2 fan": "#2 fan"]
        for (name, first) in firstWords { #expect(panelFirstWord(name) == first, "\(name)") }
        #expect(panelBreakPieces("Wi-Fi router plug") == ["Wi-Fi ", "router ", "plug"])
        #expect(panelBreakPieces("Dehumidifier-basement") == ["Dehumidifier-basement"])
        #expect(panelWholeWordLines("A/C bedroom", lines: 2, fits: { $0.count <= 7 }) == ["A/C", "bedroom"])
    }

    /// The same names on a card, at every size it meets.
    @Test func namesWithSymbolsNeverClip() async {
        let tiles = ["Wi-Fi router plug", "A/C bedroom", "Fan #2", "Porch & patio lights"].map { Self.tile($0) }
        for width: CGFloat in stride(from: 110, through: 260, by: 15) {
            await Task.yield()
            for height: CGFloat in stride(from: 150, through: 20, by: -10) {
                Self.expectNeverClipped(Self.plan(tiles, width: width, height: height), of: tiles, width: width, height: height)
            }
        }
        let short = Self.plan(tiles, width: 160, height: 80)
        #expect(short.tiles.map(\.name) == ["Wi-Fi", "A/C bedroom", "Fan #2", "Porch"])
    }

    /// A glyph wider than its box is drawn smaller; one that fits keeps its size.
    @Test func aWideGlyphShrinksToItsBox() {
        #expect(panelGlyphPointSize(designed: 12, box: 14) { _ in 14 } == 12)
        #expect(panelGlyphPointSize(designed: 12, box: 14) { _ in 10 } == 12)
        #expect(panelGlyphPointSize(designed: 12, box: 14) { $0 * 21 / 12 } == 8)
        // Widths that come in steps, as "fan.fill" does: 16 at 12, still 15 at 10.5, 13 at 10.
        let stepped = panelGlyphPointSize(designed: 12, box: 14) { $0 > 11 ? 16 : $0 > 10 ? 15 : 13 }
        #expect(stepped <= 10 && stepped > 9, "\(stepped)")
        // One that never fits ends at the floor rather than looping.
        #expect(panelGlyphPointSize(designed: 12, box: 14) { _ in 99 } == 3)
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
    @Test func theSweepNeverClips() async {
        let names = ["Coffee maker", "Bedroom fan", "Corner lamp", "Guest mode", "Movie time", "Downstairs hallway ceiling",
                     "Dehumidifier-basement", "TV", "Porch light by the front door"]
        let tiles = names.enumerated().map { Self.tile($1, reading: $0 % 3 == 0 ? "" : "Last: 9:05 PM", id: "fav.\($0)") }
        for width: CGFloat in stride(from: 110, through: 260, by: 15) {
            await Task.yield()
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
        #expect(view.contains("PanelTileCard("))
        #expect(view.contains("spokenLabel: plan.spokenLabel(planned)"), "the hidden count is spoken")
        #expect(view.contains("cells.first?.fullWidth == true ? 1 : plan.grid.columns"), "a full-width tile fills its row")
        // The header's count is drawn only when it fits, and VoiceOver reads the title alone.
        let body = try String(contentsOf: root.appendingPathComponent("Shared/Panels/BeaconPanelBody.swift"), encoding: .utf8)
        #expect(view.contains("countedTitle: { panelCountedTitle(") && body.contains("plain.canCount(as: counted, width: width)")
            && view.contains("countShown: canCount(width: size.width)"))
        #expect(body.contains(".spoken(as: title)"))
        // The plan allows every glyph one box: an action's is fitted into it too.
        let tile = try String(contentsOf: root.appendingPathComponent("Shared/Panels/BeaconPanelTile.swift"), encoding: .utf8)
        #expect(tile.contains("panelOnOffGlyph(tile.icon, on: tile.lit)"), "on and off without a state line")
        #expect(tile.contains("nameToken.font(scale: textScale * planned.nameScale)"), "a smaller name is drawn smaller")
        let measurer = try String(contentsOf: root.appendingPathComponent("Shared/Panels/PanelTextMeasurer.swift"), encoding: .utf8)
        #expect(measurer.contains("panelGlyphPointSize(designed: designed, box: box") && tile.contains(".font(.system(size: actionGlyphSize")
            && tile.contains("PanelActionGlyph(tile.icon, growth: growth).size"))
        #expect(tile.contains(".frame(width: PanelMetrics.tileDiskSize * growth") && tile.contains(".frame(width: planned.glyphWidth ?? PanelMetrics.tileDiskSize * growth"), "both glyphs")
        // An action's state line has the room its own glyph leaves, and the view never cuts it.
        #expect(view.contains("if shape == .chip { tileMeasure.action = measure.actionMeasure(growth: growth) }"))
        let reading = tile.components(separatedBy: "var readingText: some View").last ?? ""
        #expect(reading.contains(".fixedSize(horizontal: true, vertical: false)"))
    }

    /// Quick actions: "Last: 10:05 AM" has the room its own glyph leaves. A line that fits exactly is drawn whole, one
    /// 0.1 pt wider is left out whole, and a message never takes that room.
    @Test func anActionsStateLineFitsBesideItsOwnGlyphOrIsLeftOut() throws {
        func plan(_ line: CGFloat, glyph: CGFloat, says message: Bool = false) throws -> (PanelTilePlan, PanelPlannedTile) {
            var measure = Self.measure
            measure.action = PanelActionMeasure(glyphWidth: { _ in glyph }, line: { _, _ in line })
            let tiles = ["Fan", "Lamp", "Desk", "Vacuum"].enumerated().map {
                PanelTile(id: "script.\($0)", name: $1, reading: "Last: 10:05 AM", icon: "power", lit: true, live: true, turnOn: true,
                          showsTap: message)
            }
            let plan = panelTilePlan(tiles, grids: PanelSize.medium.tileGrids, size: CGSize(width: 181, height: 80), geometry: Self.geometry,
                                     measure: measure, readingScales: [1], keepsRows: false, hyphens: Self.hyphens)
            return (plan, try #require(plan.tiles.first))
        }
        // 87.5 wide, 8 of margin each side, 4 between glyph and line.
        for (glyph, room) in [(CGFloat(11), CGFloat(56.5)), (14, 53.5), (19, 53.5)] {
            let (page, whole) = try plan(room + 0.5, glyph: glyph)
            #expect(page.columnWidth == 87.5 && page.tiles.count == 4 && !whole.stacked)
            #expect(whole.reading == "Last: 10:05 AM" && whole.glyphWidth == min(glyph, 14))
            let (_, wide) = try plan(room + 0.6, glyph: glyph)
            #expect(wide.reading.isEmpty && wide.nameLines == ["Fan"])
            #expect(page.spokenLabel(wide).contains("Last: 10:05 AM"))
        }
        let (_, message) = try plan(1, glyph: 11, says: true)
        #expect(message.reading.isEmpty && message.glyphWidth == nil && message.nameLines.joined().contains("Last"))
    }
}
