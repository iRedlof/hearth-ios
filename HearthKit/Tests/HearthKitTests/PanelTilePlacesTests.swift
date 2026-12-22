import CoreGraphics
import Foundation
import Testing
@testable import HearthKit

/// #304 review (P1): no tile of Favourites or Quick actions moves, grows or goes because of what a tile says
/// or because a notice comes or goes. A second tap in the same spot must reach the same tile: another tile's
/// tap is a new one, and its command would go out (#307 lets each drawing of one tile send once).
@Suite("Favourites / Quick tiles: a tile's place never depends on what it says (F-108e, #304 P1)")
struct PanelTilePlacesTests {
    typealias T = PanelTilePlanTests

    /// The body of each medium card (292, 329, 338, 364), and of the large one.
    static let bodies: [(size: PanelSize, width: CGFloat, height: CGFloat)] = [
        (.medium, 158, 95), (.medium, 181, 109), (.medium, 187, 112), (.medium, 204, 124), (.large, 204, 330)]
    static let nameSets: [[String]] = [
        ["Coffee maker", "Bedroom fan", "Corner lamp", "Guest mode"], ["Fan", "Dehumidifier", "Lamp", "Desk"],
        ["Dehumidifier", "Fan", "Lamp", "Desk"], ["Fan", "Lamp", "Desk", "Wohnzimmerbeleuchtung"],
        ["Bathroom", "Kitchen", "TV"], ["Fan", "Lamp"], ["Fan"],
        ["Coffee maker", "Bedroom fan", "Corner lamp", "Guest mode", "Porch light", "Desk lamp", "Heater", "Tree lights", "TV"]]
    /// Everything a tap can make a tile say (`tileRunLook`), most complete form first.
    static let messages: [[String]] = [
        ["Turning on…"], ["Turning off…"], ["Running…", "Running"], ["Not confirmed"],
        ["Not sent · Try again", "Not sent · Retry", "Not sent"], ["Didn't run · Try again", "Didn't run · Retry", "Didn't run"],
        ["No answer · Check again", "No answer · Check", "No answer"]]

    /// The fixed-width font of `PanelTilePlanTests`, enlarged.
    static func measure(_ text: CGFloat) -> PanelTileMeasure {
        let base = T.measure
        return PanelTileMeasure(name: { base.name($0, $1) * text }, nameHeight: { base.nameHeight($0, $1) * text },
                                reading: { base.reading($0, $1) * text }, readingHeight: { base.readingHeight($0, $1) * text },
                                moreLineHeight: base.moreLineHeight * text)
    }

    /// One card to plan: its body, its names and its text.
    struct Card {
        let size: PanelSize, width: CGFloat, height: CGFloat, names: [String], measure: PanelTileMeasure, text: CGFloat
        var hyphens: (String, String) -> [String.Index] = T.hyphens

        var calm: [PanelTile] { names.enumerated().map { T.tile($1, reading: $0.isMultiple(of: 2) ? "On" : "Off", id: "t\($0)") } }

        func tile(_ index: Int, saying lines: [String], live: Bool = true) -> PanelTile {
            PanelTile(id: "t\(index)", name: names[index], reading: lines[0], icon: "power", lit: true, live: live, turnOn: true,
                      shortReadings: Array(lines.dropFirst()), showsTap: live)
        }

        func plan(_ tiles: [PanelTile], notice: CGFloat = 0) -> PanelTilePlan {
            panelTilePlan(tiles, grids: size.tileGrids, size: CGSize(width: width, height: height), geometry: T.geometry,
                          measure: measure, readingScales: T.scales, keepsRows: size == .large, notice: notice, hyphens: hyphens)
        }

        /// Each drawn tile's frame in the body, as the view stacks the rows.
        func frames(_ plan: PanelTilePlan) -> [String: CGRect] {
            var frames: [String: CGRect] = [:]
            for (row, tiles) in plan.tileRows.enumerated() {
                for (column, drawn) in tiles.enumerated() {
                    frames[drawn.tile.id] = CGRect(x: CGFloat(column) * (plan.columnWidth + T.geometry.gap),
                                                   y: CGFloat(row) * (plan.rowHeight + T.geometry.gap),
                                                   width: drawn.fullWidth ? width : plan.columnWidth, height: plan.height(ofRow: row))
                }
            }
            return frames
        }
        var label: String { "\(names.joined(separator: "|")) \(Int(width))x\(Int(height)) at \(text)x" }
    }

    static func cards(_ texts: [CGFloat] = [1, 1.3, 1.6, 2, 3.4], sets: [[String]] = nameSets,
                      measure: (CGFloat) -> PanelTileMeasure = measure) -> [Card] {
        texts.flatMap { text in
            let measure = measure(text)
            return bodies.flatMap { body in
                sets.map { Card(size: body.size, width: body.width, height: body.height, names: $0, measure: measure, text: text) }
            }
        }
    }

    /// `tapped` says its message, fits its place, and is still readable: never under 9 pt as drawn.
    static func expectSaid(_ lines: [String], _ id: String, in plan: PanelTilePlan, of card: Card, sourceLocation: SourceLocation = #_sourceLocation) {
        guard let row = plan.tileRows.firstIndex(where: { $0.contains { $0.tile.id == id } }),
              let drawn = plan.tileRows[row].first(where: { $0.tile.id == id }) else { return }
        let g = T.geometry, inner = (drawn.fullWidth ? card.width : plan.columnWidth) - 2 * g.horizontalPadding
        let shortest = lines.last ?? ""
        #expect((drawn.reading + " " + drawn.nameLines.joined(separator: " ")).contains(shortest), "\(lines[0]) on \(id): \(card.label)",
                sourceLocation: sourceLocation)
        if drawn.reading.isEmpty {
            let font = PanelTileNameFont(plan.nameStep, scale: drawn.nameScale), room = drawn.besideGlyph ? inner - g.glyph - g.glyphGap : inner
            #expect(drawn.nameLines.allSatisfy { card.measure.name($0, font) <= room }, "\(card.label)", sourceLocation: sourceLocation)
            #expect(plan.nameStep.points * drawn.nameScale * card.text >= 9, "\(lines[0]) at \(plan.nameStep.points * drawn.nameScale) pt: \(card.label)",
                    sourceLocation: sourceLocation)
        } else {
            let slot = drawn.stacked ? inner : inner - g.glyph - g.glyphGap
            #expect(card.measure.reading(drawn.reading, drawn.readingScale) <= slot, "\(card.label)", sourceLocation: sourceLocation)
        }
        #expect(drawn.height <= plan.height(ofRow: row) + 0.001, "\(card.label)", sourceLocation: sourceLocation)
    }

    /// Before, during and after a message, and when a state word changes: the same frames, "+N more" and count.
    static func expectSamePlaces(_ card: Card, messages: [[String]] = messages, sourceLocation: SourceLocation = #_sourceLocation) {
        let calm = card.calm, before = card.plan(calm), frames = card.frames(before)
        func check(_ tiles: [PanelTile], _ what: String) -> PanelTilePlan {
            let plan = card.plan(tiles)
            #expect(card.frames(plan) == frames && plan.moreLabel == before.moreLabel && plan.spokenMoreLabel == before.spokenMoreLabel,
                    "\(what): \(card.label)", sourceLocation: sourceLocation)
            return plan
        }
        for index in card.names.indices {
            for lines in messages {
                let plan = check(calm.enumerated().map { $0 == index ? card.tile(index, saying: lines) : $1 }, "\(lines[0]) on \(index)")
                expectSaid(lines, "t\(index)", in: plan, of: card, sourceLocation: sourceLocation)
            }
            for word in ["On", "Off", "Run", "Never run", "Last: yesterday 12:58 PM"] {
                _ = check(calm.enumerated().map { $0 == index ? T.tile($1.name, reading: word, id: $1.id) : $1 }, "\(word) on \(index)")
            }
            let gone = check(calm.enumerated().map { $0 == index ? card.tile(index, saying: ["Unavailable"], live: false) : $1 }, "Unavailable on \(index)")
            expectSaid(["Unavailable"], "t\(index)", in: gone, of: card, sourceLocation: sourceLocation)
        }
    }

    @Test("Every message on every tile, and every state word: the same frames for all tiles")
    func whatATileSaysMovesNothing() {
        for card in Self.cards() { Self.expectSamePlaces(card) }
    }

    @Test("Two and three tiles tapped at once each say their own message, in their own place")
    func severalTapsAtOnce() {
        for card in Self.cards() where card.names.count >= 3 {
            let frames = card.frames(card.plan(card.calm)), shown = card.names.indices.filter { frames["t\($0)"] != nil }
            for lines in Self.messages {
                for tapped in [Array(shown.prefix(2)), Array(shown.suffix(2)), Array(shown.prefix(3))] {
                    let plan = card.plan(card.calm.enumerated().map { tapped.contains($0) ? card.tile($0, saying: lines) : $1 })
                    #expect(card.frames(plan) == frames, "\(lines[0]) on \(tapped): \(card.label)")
                    for index in tapped { Self.expectSaid(lines, "t\(index)", in: plan, of: card) }
                }
            }
        }
    }

    /// Edge by edge: Linux's `CGRect.contains` compares unions exactly and fails on rounding.
    static func holds(_ outer: CGRect, _ inner: CGRect) -> Bool {
        inner.minX >= outer.minX - 0.01 && inner.minY >= outer.minY - 0.01
            && inner.maxX <= outer.maxX + 0.01 && inner.maxY <= outer.maxY + 0.01
    }

    /// A notice, its key, or both, coming or going: no point of a tile's place ever belongs to another tile.
    static func expectNoticeMovesNothing(_ card: Card, sourceLocation: SourceLocation = #_sourceLocation) {
        let without = card.frames(card.plan(card.calm))
        for taken in stride(from: CGFloat(10), through: card.height, by: 9) {
            let plan = card.plan(card.calm, notice: taken), with = card.frames(plan)
            for (id, frame) in with {
                #expect(without[id].map { holds($0, frame) } == true, "\(id) with a notice of \(taken): \(card.label), \(frame) not in \(String(describing: without[id]))", sourceLocation: sourceLocation)
                #expect(frame.maxY <= card.height - taken + 0.001, "\(id) under the notice (\(taken)): \(card.label)", sourceLocation: sourceLocation)
            }
            #expect(plan.tiles.count + plan.hiddenCount == card.names.count, "\(card.label)", sourceLocation: sourceLocation)
            #expect(plan.tiles.isEmpty || plan.drawnHeight(gap: T.geometry.gap, moreGap: T.geometry.moreGap) <= card.height - taken + 0.001,
                    "\(card.label)", sourceLocation: sourceLocation)
            for drawn in plan.tiles {
                let row = plan.tileRows.firstIndex { $0.contains { $0.tile.id == drawn.tile.id } } ?? 0
                #expect(drawn.height <= plan.height(ofRow: row) + 0.001, "\(card.label)", sourceLocation: sourceLocation)
            }
        }
    }

    @Test("A notice or its fix key coming or going puts no other tile under the finger")
    func aNoticeMovesNothing() {
        for card in Self.cards() { Self.expectNoticeMovesNothing(card) }
    }

    // MARK: Tiles that come back where a notice or its key stood

    @Test("Exactly the tiles a notice reached wait when it goes; those above it keep their taps")
    func onlyUncoveredTilesWait() {
        for card in Self.cards() {
            let full = card.plan(card.calm), frames = card.frames(full)
            for taken in stride(from: CGFloat(10), through: card.height, by: 9) {
                let waits = panelUncoveredTiles(full, before: [card.plan(card.calm, notice: taken)])
                let reached = Set(frames.filter { $0.value.maxY > card.height - taken + 0.01 }.keys)
                #expect(waits == reached, "a notice of \(taken): \(card.label)")
            }
            #expect(panelUncoveredTiles(full, before: []).isEmpty && panelUncoveredTiles(full, before: [full]).isEmpty)
            #expect(panelUncoveredTiles(full, before: [nil]) == Set(full.tiles.map(\.tile.id)), "a prompt had the whole body")
        }
    }

    @Test("A covered tile is no key for VoiceOver either, and the hidden ones are counted")
    func coveredTilesAreCountedAloud() {
        for card in Self.cards() {
            for taken in stride(from: CGFloat(10), through: card.height, by: 9) {
                let plan = card.plan(card.calm, notice: taken), drawn = Set(plan.tiles.map(\.tile.id))
                let covered = card.names.count - drawn.count
                #expect(plan.hiddenCount == covered, "\(card.label)")
                guard covered > 0, let last = plan.tiles.last else { continue }
                let more = "+\(covered) more"
                #expect(plan.moreLabel == more || plan.spokenLabel(last).hasSuffix(more), "\(card.label)")
            }
        }
    }

    @Test("When a script last ran is drawn whole or not at all, and VoiceOver always says it")
    func lastRunIsWholeOrSpoken() {
        for card in Self.cards() {
            for line in ["Never run", "Last: 9:05 PM", "Last: Sat 9:05 PM", "Last: yesterday 9:05 PM", "Last: Aug 9"] {
                let plan = card.plan(card.names.enumerated().map { T.tile($1, reading: line, id: "t\($0)") })
                for drawn in plan.tiles {
                    let inner = (drawn.fullWidth ? card.width : plan.columnWidth) - 2 * T.geometry.horizontalPadding
                    let slot = drawn.stacked ? inner : inner - T.geometry.glyph - T.geometry.glyphGap
                    #expect(drawn.reading.isEmpty || (drawn.reading == line && card.measure.reading(line, drawn.readingScale) <= slot),
                            "\(line): \(card.label)")
                    #expect(plan.spokenLabel(drawn).contains(line), "\(line): \(card.label)")
                }
            }
        }
    }
}
