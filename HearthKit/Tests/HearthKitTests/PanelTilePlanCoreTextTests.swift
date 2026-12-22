import CoreGraphics
import CoreText
import Foundation
import Testing
#if canImport(AppKit)
import AppKit
#endif
@testable import HearthKit

/// QA-116 with the real measurer (`PanelCoreText`, the bundled Roboto Flex and CoreText's font
/// fallback): emoji, CJK and Thai names, and an accessibility text size. Each plan must hold the
/// never-clipped rules against the actual strings' widths and heights.
@Suite("Favourites / Quick tiles with real text: emoji, CJK, Thai, AX sizes")
struct PanelTilePlanCoreTextTests {
    typealias T = PanelTilePlanTests

    /// The tile's fonts at `textScale` (the AX sizes are about twice the designed size).
    static func measure(_ textScale: CGFloat = 1) -> PanelTileMeasure {
        let name: @Sendable (PanelTileNameFont) -> CTFont = {
            PanelCoreText.robotoFlex(size: ($0.step == .full ? 12 : 11) * $0.scale * textScale, weight: 0.4)
        }
        let caption: @Sendable (CGFloat) -> CTFont = { PanelCoreText.robotoFlex(size: 11 * textScale * $0, weight: 0) }
        return PanelTileMeasure(
            name: { PanelCoreText.width($0, font: name($1)) + 1 },
            nameHeight: { PanelCoreText.height($0, font: name($1)) },
            reading: { PanelCoreText.width($0, font: caption($1)) + 1 },
            readingHeight: { PanelCoreText.height([$0], font: caption($1)) },
            moreLineHeight: PanelCoreText.height(["+9 more"], font: caption(1)))
    }

    static let emoji = ["🛋️ Living room lamp", "🎄 Tree lights", "☕️ Coffee maker", "🌙 Night light"]
    static let cjk = ["客厅灯", "主卧室床头阅读灯", "キッチンの照明", "ไฟห้องนั่งเล่น"]

    static func plan(_ names: [String], width: CGFloat, height: CGFloat, textScale: CGFloat = 1) -> PanelTilePlan {
        let tiles = names.enumerated().map { T.tile($1, reading: $0.isMultiple(of: 2) ? "On" : "Off", id: "fav.\($0)") }
        return panelTilePlan(tiles, grids: PanelSize.medium.tileGrids, size: CGSize(width: width, height: height),
                             geometry: T.geometry, measure: measure(textScale), readingScales: T.scales, keepsRows: false,
                             hyphens: { panelSystemHyphens($0, name: $1, languages: ["en-US"]) })
    }

    /// Every drawn line fits its tile's width, every tile its row, and the name's frame is the
    /// actual lines' height in the actual font.
    static func expectDrawnAsMeasured(_ plan: PanelTilePlan, textScale: CGFloat = 1,
                                      sourceLocation: SourceLocation = #_sourceLocation) {
        let m = measure(textScale)
        for drawn in plan.tiles {
            let gridWidth = CGFloat(plan.grid.columns) * plan.columnWidth + CGFloat(plan.grid.columns - 1) * T.geometry.gap
            let inner = (drawn.fullWidth ? gridWidth : plan.columnWidth) - 2 * T.geometry.horizontalPadding
            let font = PanelTileNameFont(plan.nameStep, scale: drawn.nameScale)
            #expect(!drawn.nameLines.isEmpty && !drawn.name.contains("…"), sourceLocation: sourceLocation)
            for line in drawn.nameLines {
                #expect(m.name(line, font) <= inner, "\(line)", sourceLocation: sourceLocation)
            }
            #expect(drawn.nameHeight == m.nameHeight(drawn.nameLines, font), sourceLocation: sourceLocation)
            #expect(drawn.height <= plan.rowHeight, "\(drawn.name)", sourceLocation: sourceLocation)
        }
    }

    /// #304 P1 in the bundled font, with the system's own hyphenation: what a tile says, or a notice, moves no tile.
    @Test func whatATileSaysOrANoticeMovesNothing() {
        typealias P = PanelTilePlacesTests
        let sets = [P.nameSets[0], P.nameSets[1], P.nameSets[3], Self.emoji]
        for var card in P.cards([1, 1.3, 2, 3.4], sets: sets, measure: Self.measure) {
            card.hyphens = { panelSystemHyphens($0, name: $1, languages: ["en-US"]) }
            P.expectSamePlaces(card, messages: [P.messages[0], P.messages[3], P.messages[4], P.messages[6]])
            P.expectNoticeMovesNothing(card)
        }
    }

    @Test func anEmojiLineMeasuresAsTallAsItDraws() {
        let font = PanelCoreText.robotoFlex(size: 12, weight: 0.4)
        #expect(PanelCoreText.height(["🛋️ Living"], font: font) >= PanelCoreText.height(["Living"], font: font))
        #expect(PanelCoreText.height(["Living"], font: font) >= PanelCoreText.lineHeight(font).rounded(.down))
        #expect(PanelCoreText.height(["a", "b"], font: font) > PanelCoreText.height(["a"], font: font))
    }

    @Test func emojiNamesNeverShortenToTheEmojiAlone() {
        for (width, height) in [(CGFloat(292), CGFloat(110)), (200, 80), (160, 60), (364, 140)] {
            let plan = Self.plan(Self.emoji, width: width, height: height)
            Self.expectDrawnAsMeasured(plan)
            for drawn in plan.tiles where drawn.shortened {
                #expect(drawn.name.unicodeScalars.contains { $0.properties.isAlphabetic }, "\(drawn.name)")
            }
        }
    }

    /// CJK and Thai have no spaces: they break at the system's word bounds, never as one long word
    /// that can't fit, and never cut.
    @Test func cjkAndThaiBreakAtWordBounds() {
        #expect(panelBreakPieces("主卧室床头阅读灯").count > 1)
        #expect(panelBreakPieces("ไฟห้องนั่งเล่น").count > 1)
        for (width, height) in [(CGFloat(292), CGFloat(110)), (200, 80), (160, 60), (364, 140)] {
            let plan = Self.plan(Self.cjk, width: width, height: height)
            Self.expectDrawnAsMeasured(plan)
            for drawn in plan.tiles where !drawn.shortened {
                #expect(drawn.nameLines.joined() == drawn.tile.name.replacingOccurrences(of: " ", with: ""),
                        "\(drawn.nameLines) are the whole name")
            }
        }
        // At a tile's width the long Chinese name takes two lines rather than being dropped.
        let wide = Self.plan(Self.cjk, width: 200, height: 140)
        #expect(wide.tiles.contains { $0.tile.name == "主卧室床头阅读灯" })
    }

    /// Mixed names: only the CJK part breaks inside a word, never the Latin one.
    @Test func aLatinWordInsideACJKNameStaysWhole() {
        let pieces = panelBreakPieces("客厅Wi-Fi灯")
        #expect(pieces.joined() == "客厅Wi-Fi灯")
        #expect(pieces.contains { $0.contains("Wi-Fi") }, "\(pieces)")
        #expect(panelFirstWord("客厅（灯）") == "客厅")
    }

    /// An accessibility text size (about twice the designed size): fewer, wider tiles or drops, but
    /// every tile still drawn as measured, never clipped.
    @Test func atAnAccessibilitySizeNothingClips() {
        for names in [Self.emoji, Self.cjk, ["Coffee maker", "Bedroom fan", "Corner lamp", "Guest mode"]] {
            for (width, height) in [(CGFloat(292), CGFloat(110)), (338, 130), (364, 140)] {
                let plan = Self.plan(names, width: width, height: height, textScale: 2)
                Self.expectDrawnAsMeasured(plan, textScale: 2)
                #expect(plan.tiles.count + plan.hiddenCount == names.count)
            }
        }
    }

    /// The system's syllables: in the name's own language when that is sure ("Wohn-zim-mer", never the
    /// English "Wohnz-im-mer"), else in the phone's; none for a word it can't break.
    @Test func theSystemBreaksANameOnlyBetweenItsSyllables() {
        func parts(_ word: String, _ languages: [String] = ["en-US"]) -> String {
            var text = word
            for index in panelSystemHyphens(word, name: word, languages: languages).reversed() { text.insert("-", at: index) }
            return text
        }
        #expect(parts("Bathroom") == "Bath-room")
        #expect(parts("Dehumidifier") == "De-hu-mid-i-fi-er")
        #expect(parts("Wohnzimmerbeleuchtung") == "Wohn-zim-mer-be-leuch-tung")
        #expect(parts("WLED") == "WLED")
        #expect(parts("Bathroom", ["ja-JP"]) == "Bathroom", "no rules for the phone's language: no break")
    }

    /// F-108e's measured table (four favourites, the long name first, on the four medium cards'
    /// bodies): tiles shown at normal, 1.3x and 2x text. The first favourite stays first even where it leaves one tile.
    @Test func aLongFirstNameLeavesAsManyTilesAsMeasured() {
        let bodies: [CGFloat: [(CGFloat, CGFloat)]] = [1: [(158, 95), (181, 109), (187, 112), (204, 124)],
                                                       1.3: [(158, 95), (181, 102), (187, 105), (204, 117)],
                                                       2: [(158, 95), (181, 109), (187, 112), (204, 99)]]
        let shown: [String: [CGFloat: [Int]]] = [
            "Bathroom": [1: [4, 4, 4, 4], 1.3: [4, 4, 4, 4], 2: [2, 2, 2, 2]],
            "Dehumidifier": [1: [4, 4, 4, 4], 1.3: [2, 2, 4, 4], 2: [1, 2, 2, 2]],
            "Wohnzimmerbeleuchtung": [1: [3, 4, 4, 4], 1.3: [1, 3, 3, 4], 2: [1, 1, 1, 1]],
        ]
        for (name, scales) in shown {
            for (scale, counts) in scales {
                let plans = (bodies[scale] ?? []).map { Self.plan([name, "Fan", "Lamp", "Desk"], width: $0, height: $1, textScale: scale) }
                #expect(plans.map(\.tiles.count) == counts, "\(name) at \(scale)")
                for plan in plans { Self.expectDrawnAsMeasured(plan, textScale: scale) }
            }
        }
    }

    /// The 329, 338 and 364 cards keep "Last: 9:05 PM" under every name, as the released app does. On 321 and 292 four
    /// tiles go before that line (the coordinator's choice, 2026-12-22); it is then spoken.
    @Test func lastRunStaysOnTheThreeLargerMediumCards() {
        let sets = [["Movie time", "Good night", "All lights off", "Clean floor"], ["Fan", "Dehumidifier", "Lamp", "Desk"],
                    ["Goodnight", "Movie Time", "Vacuum"], ["Goodnight"], ["Movie", "Goodnight"],
                    ["Coffee maker", "Bedroom fan", "Corner lamp", "Guest mode"], ["Good morning", "Good night", "Leaving home", "Arriving home"]]
        func plan(_ names: [String], _ width: CGFloat, _ height: CGFloat) -> PanelTilePlan {
            panelTilePlan(names.enumerated().map { T.tile($1, reading: "Last: 9:05 PM", id: "script.\($0)") }, grids: PanelSize.medium.tileGrids,
                          size: CGSize(width: width, height: height), geometry: T.geometry, measure: Self.measure(), readingScales: T.scales,
                          keepsRows: false, hyphens: { panelSystemHyphens($0, name: $1, languages: ["en-US"]) })
        }
        for names in sets {
            for (width, height) in [(CGFloat(181), CGFloat(109)), (187, 112), (204, 124)] {
                let plan = plan(names, width, height)
                #expect(plan.tiles.count == names.count && plan.tiles.allSatisfy { $0.reading == "Last: 9:05 PM" }, "\(names) at \(width)")
            }
            #expect(plan(names, 158, 95).tiles.count == names.count, "\(names) at 292")
        }
    }

    #if canImport(AppKit)
    /// Quick's real glyphs at the tile's size (12 pt semibold, a 14 pt box): the TV is wider than the
    /// box as designed, and every one fits it as drawn.
    @Test func everyQuickGlyphFitsTheBoxThePlanAllows() throws {
        func width(_ symbol: String, _ size: CGFloat) -> CGFloat {
            NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: .semibold))?.size.width ?? .infinity
        }
        #expect(width("tv.fill", 12) > 14, "the glyph that cut its state line")
        for name in ["TV time", "Bedroom fan", "Power down", "Night light", "Clean floor", "Heat up", "Movie time"] {
            let symbol = quickActionIcon(name)
            for growth: CGFloat in [1, 1.3, 2] {
                let size = panelGlyphPointSize(designed: 12 * growth, box: 14 * growth) { width(symbol, $0) }
                #expect(width(symbol, size) <= 14 * growth, "\(symbol) at \(size)")
                #expect(size > 6 * growth, "\(symbol) stays readable: \(size)")
            }
        }
    }
    #endif
}
