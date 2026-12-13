import Testing
import CoreGraphics
@testable import HearthKit

/// A large two-panel card (Lights, Favourites, Activity) is a real layout, not the medium card
/// stretched: it holds more tiles or rows, and its type, glyphs and gaps grow with the slot.
@Suite("Two-panel cards grow with their slot")
struct PanelSizeTests {
    @Test("A medium card keeps exactly today's choices and sizes")
    func mediumIsUnchanged() {
        #expect(PanelSize.medium.growth == 1)
        #expect(PanelSize.medium.tileChoices == PanelTileFit.choices)
        #expect(PanelSize.medium.rowChoices == PanelRowFit.choices)
    }

    @Test("A large tile grid offers three or more rows first, never a stretched 2×2")
    func largeTilesShowMore() throws {
        let first = try #require(PanelSize.large.tileChoices.first)
        #expect(first.rows >= 3)
        #expect(first.tileLimit > PanelLimits.maxTiles)
        // Larger text or long names still fall back to the medium layouts, so nothing overflows.
        #expect(PanelSize.large.tileChoices.suffix(PanelTileFit.choices.count) == PanelTileFit.choices[...])
    }

    @Test("A large list offers more rows than a medium one")
    func largeRowsShowMore() throws {
        let first = try #require(PanelSize.large.rowChoices.first)
        #expect(first > PanelLimits.maxRows)
        #expect(PanelSize.large.rowChoices == Array((1...first).reversed()))
    }

    @Test("A large card's type grows, within Android's collection-type cap")
    func largeGrowth() {
        #expect(PanelSize.large.growth > 1)
        #expect(PanelSize.large.growth <= 1.12)
    }

    @Test("Every large tile choice is a distinct layout, largest first")
    func largeChoicesOrdered() {
        let limits = PanelSize.large.tileChoices.map(\.tileLimit)
        #expect(limits == limits.sorted(by: >))
        #expect(Set(PanelSize.large.tileChoices).count == PanelSize.large.tileChoices.count)
    }
}
