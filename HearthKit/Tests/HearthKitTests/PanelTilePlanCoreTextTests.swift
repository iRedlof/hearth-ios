import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import HearthKit

/// QA-116 with the real measurer (`PanelCoreText`, the bundled Roboto Flex and CoreText's font
/// fallback): emoji, CJK and Thai names, and an accessibility text size. Each plan must hold the
/// never-clipped rules against the actual strings' widths and heights.
@Suite("Favourites / Quick tiles with real text: emoji, CJK, Thai, AX sizes")
struct PanelTilePlanCoreTextTests {
    typealias T = PanelTilePlanTests

    /// The tile's fonts at `textScale` (the AX sizes are about twice the designed size).
    static func measure(_ textScale: CGFloat = 1) -> PanelTileMeasure {
        let name: @Sendable (PanelTileNameStep) -> CTFont = {
            PanelCoreText.robotoFlex(size: ($0 == .full ? 12 : 11) * textScale, weight: 0.4)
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
                             geometry: T.geometry, measure: measure(textScale), readingScales: T.scales, keepsRows: false)
    }

    /// Every drawn line fits its tile's width, every tile its row, and the name's frame is the
    /// actual lines' height in the actual font.
    static func expectDrawnAsMeasured(_ plan: PanelTilePlan, textScale: CGFloat = 1,
                                      sourceLocation: SourceLocation = #_sourceLocation) {
        let m = measure(textScale)
        let inner = plan.columnWidth - 2 * T.geometry.horizontalPadding
        for drawn in plan.tiles {
            #expect(!drawn.nameLines.isEmpty && !drawn.name.contains("…"), sourceLocation: sourceLocation)
            for line in drawn.nameLines {
                #expect(m.name(line, plan.nameStep) <= inner, "\(line)", sourceLocation: sourceLocation)
            }
            #expect(drawn.nameHeight == m.nameHeight(drawn.nameLines, plan.nameStep), sourceLocation: sourceLocation)
            #expect(drawn.height <= plan.rowHeight, "\(drawn.name)", sourceLocation: sourceLocation)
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
}
