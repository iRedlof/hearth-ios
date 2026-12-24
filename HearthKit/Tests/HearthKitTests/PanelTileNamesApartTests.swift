import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import HearthKit

/// QA-397: a tile's shortened name never leaves open which of the card's tiles it is. "Garage" for "Garage open" doesn't
/// say that it opens the garage, least of all when "Garage close" is only counted in "+N more".
@Suite("Favourites / Quick tiles: a shortened name never fits another tile's name (QA-397)", .takesTurns)
struct PanelTileNamesApartTests {
    typealias T = PanelTilePlanTests
    typealias C = PanelTilePlanCoreTextTests

    struct Card: CustomTestStringConvertible, Sendable {
        let testDescription: String
        let names: [String]
        init(_ what: String, _ names: [String]) { testDescription = what; self.names = names }
    }

    static let cards = [
        Card("open, then close", ["Garage open", "Garage close", "Fan", "Lamp"]),
        Card("close, then open", ["Garage close", "Garage open", "Fan", "Lamp"]),
        Card("the second in +N more", ["Garage open", "Fan", "Lamp", "Desk", "Garage close"]),
        Card("the first of the two in +N more", ["Garage close", "Fan", "Lamp", "Desk", "Garage open"]),
        Card("three alike", ["Garage open", "Garage close", "Garage light", "Fan"]),
        Card("the same name twice", ["Garage door left side", "Garage door left side", "Fan", "Lamp"]),
        Card("other capitals", ["Garage open", "Fan", "Lamp", "Desk", "GARAGE CLOSE"]),
        Card("a hyphen", ["Garage open", "Fan", "Lamp", "Desk", "Garage-close"]),
        Card("the word alone", ["Garage open", "Fan", "Lamp", "Desk", "Garage"]),
        Card("one emoji", ["Garage open", "🚗 Garage close", "Fan", "Lamp"]),
        Card("one emoji, the other way round", ["🚗 Garage close", "Garage open", "Fan", "Lamp"]),
        Card("two different emoji", ["🚗 Garage open", "🚙 Garage close", "Fan", "Lamp"]),
        Card("an emoji without a space", ["🚗Garage open", "Garage close", "Fan", "Lamp"]),
        Card("a bracket", ["(Garage) open", "Garage close", "Fan", "Lamp"]),
        Card("a bracket, the other way round", ["Garage close", "(Garage) open", "Fan", "Lamp"]),
        Card("a quote", ["Garage open", "Fan", "Lamp", "Desk", "“Garage” close"]),
    ]

    /// The bodies of the 292 and 329 cards, by text size.
    static let bodies: [(card: Int, text: CGFloat, width: CGFloat, height: CGFloat)] = [
        (292, 1, 158, 95), (292, 1.2, 158, 95), (292, 1.3, 158, 95), (292, 2, 158, 95), (292, 3.4, 158, 95),
        (329, 1, 181, 109), (329, 1.2, 181, 102), (329, 1.3, 181, 102), (329, 2, 181, 109), (329, 3.4, 181, 109),
    ]

    static func plan(_ names: [String], text: CGFloat, width: CGFloat, height: CGFloat, notice: CGFloat = 0) -> PanelTilePlan {
        panelTilePlan(names.enumerated().map { T.tile($1, id: "fav.\($0)") }, grids: PanelSize.medium.tileGrids,
                      size: CGSize(width: width, height: height), geometry: T.geometry, measure: C.keptMeasure(text),
                      readingScales: C.scales, keepsRows: false, notice: notice, hyphens: C.hyphens)
    }

    /// The words a tile draws, without the hyphen of a name broken at a syllable.
    static func words(_ drawn: PanelPlannedTile) -> String {
        let lines = drawn.nameLines
        if lines.count == 2, lines[0].hasSuffix("-") { return lines[0].dropLast() + lines[1] }
        return lines.joined(separator: " ")
    }

    /// Its letters, numbers and spaces only: an emoji or a bracket doesn't tell two names apart.
    static func bare(_ text: String) -> String {
        String(text.lowercased().filter { $0.isLetter || $0.isNumber || $0 == " " }).trimmingCharacters(in: .whitespaces)
    }

    /// Every tile whose words are the start of another tile's name shows its own whole name.
    static func expectTold(_ plan: PanelTilePlan, _ names: [String], _ label: Comment, sourceLocation: SourceLocation = #_sourceLocation) {
        for drawn in plan.tiles {
            let said = bare(words(drawn)), own = drawn.tile.name
            guard said != bare(own) else { continue }
            let others = names.enumerated().filter { "fav.\($0)" != drawn.tile.id && bare($1).hasPrefix(said) }.map(\.element)
            #expect(others.isEmpty, "\(label): \"\(own)\" reads \"\(words(drawn))\", as \(others) could", sourceLocation: sourceLocation)
        }
        #expect(plan.tiles.count + plan.hiddenCount == names.count, label, sourceLocation: sourceLocation)
    }

    @Test("With the real font, on the 292 and 329 cards at every text size", arguments: cards)
    func withTheRealFont(_ card: Card) async {
        for body in Self.bodies {
            await Task.yield()
            let plan = Self.plan(card.names, text: body.text, width: body.width, height: body.height)
            Self.expectTold(plan, card.names, "\(body.card) at \(Double(body.text))x")
            C.expectDrawnAsMeasured(plan, textScale: body.text)
        }
    }

    /// A notice leaves the lowest row lower, where a name may give way once more.
    @Test("With a notice over the lowest tiles", arguments: cards)
    func withANotice(_ card: Card) async {
        for body in Self.bodies {
            for notice: CGFloat in stride(from: 10, through: 80, by: 10) {
                await Task.yield()
                let plan = Self.plan(card.names, text: body.text, width: body.width, height: body.height, notice: notice)
                Self.expectTold(plan, card.names, "\(body.card) at \(Double(body.text))x, notice \(Double(notice))")
            }
        }
    }

    /// Every width and height a small card meets, and never clipped.
    @Test("At every size, never clipped", arguments: cards)
    func atEverySize(_ card: Card) async {
        let tiles = card.names.enumerated().map { T.tile($1, id: "fav.\($0)") }
        for width: CGFloat in stride(from: 80, through: 260, by: 12) {
            await Task.yield()
            for height: CGFloat in stride(from: 150, through: 14, by: -8) {
                let plan = T.plan(tiles, width: width, height: height)
                Self.expectTold(plan, card.names, "\(Double(width)) x \(Double(height))")
                T.expectNeverClipped(plan, of: tiles, width: width, height: height)
            }
        }
    }

    /// Only names that share their first word stay whole. The others still shorten.
    @Test func aNameOfItsOwnStillShortens() {
        // Rows of 37 hold one line: 81 pt, 16 letters at 5 pt.
        for other in ["Garages by the road", "Gar", "Fan", "My garage", "🚗", "🚗🚙", "(!)"] {
            let plan = T.plan(["Garage door by the hallway", other, "Lamp", "Desk"].map { T.tile($0) }, height: 80)
            #expect(plan.tiles.first?.nameLines == ["Garage"] && plan.tiles.first?.shortened == true, "beside \(other)")
        }
    }

    /// A number before the word does tell them apart.
    @Test func aNumberInFrontTellsNamesApart() {
        let plan = T.plan(["1 Garage door by the hallway", "2 Garage door by the hallway", "Lamp", "Desk"].map { T.tile($0) }, height: 80)
        #expect(plan.tiles.prefix(2).map(\.nameLines) == [["1 Garage"], ["2 Garage"]])
    }

    /// Chinese, Japanese and Thai show no word ends: the first word inside another name counts as its start.
    @Test func namesWithoutSpacesStayApartToo() async throws {
        let names = ["客厅灯打开所有的灯光", "客厅灯关闭所有的灯光"]
        let first = try #require(panelFirstWord(names[0]))
        #expect(names[1].hasPrefix(first), "the case is about a shared first word: \(first)")
        for width: CGFloat in stride(from: 60, through: 200, by: 10) {
            await Task.yield()
            for height: CGFloat in [40, 60, 90, 120] {
                let plan = Self.plan(names, text: 1, width: width, height: height)
                for drawn in plan.tiles { #expect(!drawn.shortened, "\(drawn.nameLines) at \(Double(width)) x \(Double(height))") }
            }
        }
    }

    /// A name that must stay whole gets smaller to fit the width, never to fit a row too low for one line of any name.
    @Test func aRowTooLowForALineDoesntShrinkTheName() {
        // 68 - 16 = 52 pt: "Garage open" (55 pt at 5 pt a letter) takes two lines, or one a little smaller.
        let tiles = ["Garage open", "Garage close"].map { T.tile($0) }
        // One line needs a row of 35.
        let fits = T.plan(tiles, width: 68, height: 36)
        #expect(fits.tiles.map(\.nameLines) == [["Garage open"]] && fits.tiles.first?.glyphAndName == false)
        let low = T.plan(tiles, width: 68, height: 34)
        #expect(low.tiles.count == 1 && low.tiles.first?.glyphAndName == true, "\(low.tiles.map(\.nameLines))")
        #expect(low.tiles.first.map(Self.words) == "Garage open" && low.hiddenCount == 1)
        T.expectNeverClipped(low, of: tiles, width: 68, height: 34)
    }

    /// No room for either whole name, only for "Garage": no tile is drawn, and both are counted. The card then has its "Open Hearth" key.
    @Test func withNoRoomForAWholeNameNoTileIsDrawn() {
        // One line beside the glyph: 100 - 16 - 18 = 66 pt, 13 letters at 5 pt.
        let short = T.plan([T.tile("Garage door by the hallway"), T.tile("Fan")], width: 100, height: 22)
        #expect(short.tiles.map(\.nameLines) == [["Garage"]])
        let alike = T.plan([T.tile("Garage door by the hallway"), T.tile("Garage door by the street")], width: 100, height: 22)
        #expect(alike.tiles.isEmpty && alike.hiddenCount == 2, "\(alike.tiles.map(\.nameLines))")
    }
}
