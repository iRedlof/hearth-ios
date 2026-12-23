import CoreGraphics
import Testing
@testable import HearthKit

/// F-106b (#290 re-review): a partial read's footer (its notice above its fix key) never spills
/// onto or overlaps the key. Short of height the notice shortens first ("Not found"), then tile
/// rows drop, down to none; the footer always fits. Measured, never `ViewThatFits` (F-100/F-111b).
@Suite("A partial read's footer: shorten the notice, then drop tile rows (F-106b)")
struct PanelFooterFitTests {
    @Test("The notice's short form is its first words, before the colon or the dot")
    func shortNotice() {
        #expect(panelShortNotice("Not found: check the entity") == "Not found")
        #expect(panelShortNotice("Signed out: sign in again") == "Signed out")
        // QA-154: the unreachable and unavailable notices take their one-word forms.
        #expect(panelShortNotice("Can't reach Home Assistant · last checked 8:00 AM") == "Offline")
        #expect(panelShortNotice("Home Assistant unavailable") == "Unavailable")
    }

    /// Grid heights per fit (rows, roomy) and the footer's per notice step, in points, as a view
    /// would measure them: step 0 the full notice (two lines), 1–3 the short form at smaller type,
    /// nil no notice (the key alone, 34 pt). A step that can't be drawn (the short form on one line)
    /// measures nil.
    private let fits = PanelTileFit.choices
    private func grid(_ fit: PanelTileFit) -> CGFloat {
        CGFloat(fit.rows) * (fit.roomy ? 40 : 30) + CGFloat(fit.rows - 1) * 6
    }
    private func footer(_ step: Int?) -> CGFloat? {
        guard let step else { return 34 }
        return [28, 14, 12, 10][step] + 4 + 34
    }
    private func plan(_ available: CGFloat, footer: @escaping (Int?) -> CGFloat? = { _ in nil }) -> PanelTileFooterFit {
        panelTileFooterFit(available: available, fits: fits, gap: 5, noticeSteps: 4, gridHeight: grid,
                           footerHeight: footer)
    }

    @Test("With room: the full notice and the fullest grid")
    func roomy() {
        #expect(plan(200, footer: footer) == PanelTileFooterFit(tiles: fits[0], notice: 0))
    }

    @Test("A little short: the notice shortens, step by step, before any row goes")
    func noticeFirst() {
        // Full footer 66 + fullest grid 86 + gap 5 = 157; the short form at its steps: 143, 141, 139.
        #expect(plan(150, footer: footer) == PanelTileFooterFit(tiles: fits[0], notice: 1))
        #expect(plan(141, footer: footer) == PanelTileFooterFit(tiles: fits[0], notice: 2))
        #expect(plan(139, footer: footer) == PanelTileFooterFit(tiles: fits[0], notice: 3))
    }

    @Test("Shorter: rows give way in the grid's own order, the notice at its smallest")
    func rowsNext() {
        // Four compact 66 + 5 + 48 = 119; one roomy row 40 + 5 + 48 = 93; one compact row 30 + 5 + 48 = 83.
        #expect(plan(120, footer: footer) == PanelTileFooterFit(tiles: fits[1], notice: 3))
        #expect(plan(95, footer: footer) == PanelTileFooterFit(tiles: fits[2], notice: 3))
        #expect(plan(85, footer: footer) == PanelTileFooterFit(tiles: fits[3], notice: 3))
    }

    @Test("No room for any row: the notice above its key; then the key alone, never cut")
    func zeroRows() {
        #expect(plan(60, footer: footer) == PanelTileFooterFit(tiles: nil, notice: 3))
        #expect(plan(40, footer: footer) == PanelTileFooterFit(tiles: nil, notice: nil))
    }

    @Test("A notice step that can't be drawn on its lines (the short form wrapping) is skipped")
    func undrawableSteps() {
        // Only the smallest short step fits one line (AX5 in a narrow body).
        let ax5: (Int?) -> CGFloat? = { step in step == nil ? 34 : step == 3 ? 10 + 4 + 34 : nil }
        #expect(plan(200, footer: ax5) == PanelTileFooterFit(tiles: fits[0], notice: 3))
        #expect(plan(40, footer: ax5) == PanelTileFooterFit(tiles: nil, notice: nil))
    }

    @Test("With no notice, the grid steps down to the key alone")
    func noNotice() {
        let none = panelTileFooterFit(available: 200, fits: fits, gap: 5, noticeSteps: 0, gridHeight: grid,
                                      footerHeight: { $0 == nil ? 34 : nil })
        #expect(none == PanelTileFooterFit(tiles: fits[0], notice: nil))
    }

    @Test("Each plan fits its height while the key alone does")
    func alwaysFits() {
        for available in stride(from: CGFloat(34), through: 220, by: 1) {
            let chosen = plan(available, footer: footer)
            let used = (chosen.tiles.map { grid($0) + 5 } ?? 0) + (footer(chosen.notice) ?? 0)
            #expect(used <= available, "\(available)")
        }
    }

    @Test("Without a footer: the first grid that fits, else the barest (no ViewThatFits)")
    func plainGrid() {
        #expect(panelTileFit(available: 200, fits: fits, gridHeight: grid) == fits[0])
        #expect(panelTileFit(available: 70, fits: fits, gridHeight: grid) == fits[1])
        #expect(panelTileFit(available: 10, fits: fits, gridHeight: grid) == fits.last)
    }
}

/// F-109e (#290 re-review): at AX5 the Car summary's state word is never lost for sighted users.
@Suite("Car's AX5 summary: the state word moves into the Readings link")
struct CarSummaryWordTests {
    @Test("The word goes beside Readings in the largest of its size steps that fits the link")
    func wordStep() {
        // A width per point of type: "Open · Readings" at 1 = 160 pt.
        let measure: (String, CGFloat) -> CGFloat = { text, scale in CGFloat(text.count) * 10.7 * scale }
        #expect(carSummaryLinkScale("Open · Readings", width: 200, measure: measure) == 1)
        #expect(carSummaryLinkScale("Open · Readings", width: 140, measure: measure) == 0.85)
        #expect(carSummaryLinkScale("Check tires · Readings", width: 170, measure: measure) == 0.7)
        // Never smaller than the last step: the label then shrinks on one line as its last guard.
        #expect(carSummaryLinkScale("Check tires · Readings", width: 60, measure: measure) == 0.7)
    }

    @Test("The title row is kept only when every row fits the card as drawn")
    func titleRow() {
        #expect(carSummaryTitleRowFits(height: 178, padding: 4, gap: 4, title: 50, link: 56, keys: 56))   // 8 + 50 + 4 + 56 + 4 + 56
        #expect(!carSummaryTitleRowFits(height: 141, padding: 4, gap: 4, title: 50, link: 56, keys: 56))
    }
}
