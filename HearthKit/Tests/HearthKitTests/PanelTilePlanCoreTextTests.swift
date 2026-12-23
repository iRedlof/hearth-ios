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

    /// The state line's sizes in the app (`PanelMetrics.readingScales`).
    static let scales: [CGFloat] = [1, 0.95, 0.9, 0.85, 0.8, 0.75]

    /// What was measured once, kept: the same few strings are asked for thousands of times.
    private final class Kept<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: Value] = [:]
        func value(_ key: String, _ make: () -> Value) -> Value {
            if let known = lock.withLock({ values[key] }) { return known }
            let made = make()
            lock.withLock { values[key] = made }
            return made
        }
    }
    private static let keptHyphens = Kept<[String.Index]>()
    static func hyphens(_ word: String, _ name: String) -> [String.Index] {
        keptHyphens.value("\(word)|\(name)") { panelSystemHyphens(word, name: name, languages: ["en-US"]) }
    }

    /// `measure`, each string measured once per font.
    static func keptMeasure(_ textScale: CGFloat = 1) -> PanelTileMeasure {
        let real = measure(textScale), kept = Kept<CGFloat>()
        return PanelTileMeasure(
            name: { text, font in kept.value("n\(font)\(text)") { real.name(text, font) } },
            nameHeight: { lines, font in kept.value("h\(font)\(lines)") { real.nameHeight(lines, font) } },
            reading: { text, scale in kept.value("r\(scale)\(text)") { real.reading(text, scale) } },
            readingHeight: { text, scale in kept.value("s\(scale)\(text)") { real.readingHeight(text, scale) } },
            moreLineHeight: real.moreLineHeight)
    }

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
                             geometry: T.geometry, measure: measure(textScale), readingScales: scales, keepsRows: false,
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
        for var card in P.cards([1, 1.3, 2, 3.4], sets: sets, measure: Self.keptMeasure) {
            card.hyphens = Self.hyphens
            card.scales = Self.scales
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

    /// Which tiles draw when their script last ran, name by name, with four actions at normal text (known loss, the
    /// coordinator's choice, 2026-12-22). 364 always does; 329 and 338 leave it off a name on two lines where the time
    /// has no room beside the glyph. Drawn whole or not at all; VoiceOver always says it.
    @Test func whichTilesShowWhenAScriptLastRan() {
        let short = "Last: 9:05 PM", long = ["Last: 10:05 AM", "Last: 11:11 AM", "Last: 12:58 PM"]
        let coffee = ["Coffee maker", "Bedroom fan", "Corner lamp", "Guest mode"]
        let morning = ["Good morning", "Good night", "Leaving home", "Arriving home"]
        let movie = ["Movie time", "Good night", "All lights off", "Clean floor"]
        // Names, then for the 329, 338 and 364 cards the tiles that show a short time, and a long one.
        let table: [(names: [String], short: [[String]], long: [[String]])] = [
            (coffee, [["Guest mode"], coffee, coffee], [["Guest mode"], ["Corner lamp", "Guest mode"], coffee]),
            (morning, [["Good night"], morning, morning], [["Good night"], ["Good night"], morning]),
            (movie, [movie, movie, movie], [movie, movie, movie]),
        ]
        let bodies: [(card: Int, width: CGFloat, height: CGFloat)] = [(329, 181, 109), (338, 187, 112), (364, 204, 124)]
        for row in table {
            for (index, body) in bodies.enumerated() {
                for (line, expected) in [(short, row.short[index])] + long.map({ ($0, row.long[index]) }) {
                    let plan = Self.lastRunPlan(row.names, line, body.width, body.height)
                    let label: Comment = "\(line) on \(body.card)"
                    #expect(plan.tiles.map(\.tile.name) == row.names, label)
                    #expect(plan.tiles.filter { !$0.reading.isEmpty }.map(\.tile.name) == expected, label)
                    for drawn in plan.tiles {
                        #expect(drawn.reading.isEmpty || drawn.reading == line, label)
                        #expect(plan.spokenLabel(drawn).contains(line), label)
                    }
                    Self.expectDrawnAsMeasured(plan)
                }
            }
            #expect(Self.lastRunPlan(row.names, short, 158, 95).tiles.count == row.names.count, "\(row.names) at 292")
        }
    }

    /// Other sets of actions keep "Last: 9:05 PM" on every tile of the three larger cards; on 292 four tiles go before it.
    @Test func lastRunStaysUnderNamesThatFitOneLine() {
        for names in [["Fan", "Dehumidifier", "Lamp", "Desk"], ["Goodnight", "Movie Time", "Vacuum"], ["Goodnight"], ["Movie", "Goodnight"]] {
            for (width, height) in [(CGFloat(181), CGFloat(109)), (187, 112), (204, 124)] {
                let plan = Self.lastRunPlan(names, "Last: 9:05 PM", width, height)
                #expect(plan.tiles.count == names.count && plan.tiles.allSatisfy { $0.reading == "Last: 9:05 PM" }, "\(names) at \(width)")
            }
            #expect(Self.lastRunPlan(names, "Last: 9:05 PM", 158, 95).tiles.count == names.count, "\(names) at 292")
        }
    }

    private static func lastRunPlan(_ names: [String], _ line: String, _ width: CGFloat, _ height: CGFloat) -> PanelTilePlan {
        panelTilePlan(names.enumerated().map { T.tile($1, reading: line, id: "script.\($0)") }, grids: PanelSize.medium.tileGrids,
                      size: CGSize(width: width, height: height), geometry: T.geometry, measure: measure(), readingScales: scales,
                      keepsRows: false, hyphens: hyphens)
    }

    /// "Not confirmed" warns that a script may already have run: at normal text it is never under 9 pt. On the 292 card
    /// with "+N more" it needs 65 of 60 pt, so its line alone takes smaller side margins.
    @Test func notConfirmedKeepsNinePointsOnTheNarrowestCard() {
        typealias P = PanelTilePlacesTests
        for (names, shown, more) in [(P.nameSets[3], 3, "+1 more"), (P.nameSets[7], 4, "+5 more")] {
            for body in P.bodies where body.size == .medium {
                var card = P.Card(size: body.size, width: body.width, height: body.height, names: names,
                                  measure: Self.keptMeasure(), text: 1)
                card.hyphens = Self.hyphens; card.scales = Self.scales
                let calm = card.plan(card.calm), narrowest = body.width == 158, label: Comment = "\(card.label)"
                if narrowest { #expect(calm.tiles.count == shown && calm.moreLabel == more, label) }
                for index in 0..<shown {
                    let plan = card.plan(card.calm.enumerated().map { $0 == index ? card.tile(index, saying: ["Not confirmed"]) : $1 })
                    guard let drawn = plan.tiles.first(where: { $0.tile.id == "t\(index)" }) else {
                        #expect(!narrowest && !calm.tiles.contains { $0.tile.id == "t\(index)" }, label)
                        continue
                    }
                    #expect(card.frames(plan) == card.frames(calm), label)
                    #expect(!drawn.reading.isEmpty || plan.nameStep.points * drawn.nameScale >= 9, label)
                    #expect(drawn.tightSides == narrowest, label)
                    if narrowest { #expect(drawn.nameLines == ["Not confirmed"] && drawn.stacked, label) }
                    #expect(plan.tiles.filter { $0.tile.id != "t\(index)" }.allSatisfy { !$0.tightSides }, label)
                }
                // Every other message at normal text keeps the designed side margins.
                for lines in P.messages + [["Unavailable"]] where lines != ["Not confirmed"] {
                    let plan = card.plan(card.calm.indices.map { card.tile($0, saying: lines, live: lines != ["Unavailable"]) })
                    #expect(plan.tiles.allSatisfy { !$0.tightSides }, "\(lines[0]): \(card.label)")
                }
            }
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
