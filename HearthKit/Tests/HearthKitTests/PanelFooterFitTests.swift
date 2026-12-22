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

    /// The footer per notice step, in points, as a view would measure it: step 0 the full notice (two
    /// lines), 1–3 the short form at smaller type, nil no notice (the key alone, 34 pt).
    private func footer(_ step: Int?) -> CGFloat? {
        guard let step else { return 34 }
        return [28, 14, 12, 10][step] + 4 + 34
    }
    private let tiles = ["Fan", "Lamp", "Guest", "Desk"].map { PanelTilePlanTests.tile($0) }
    /// Rows of 36 (compact) with 6 between: 78 for four tiles, 36 for two, 20 for the glyph and name alone.
    private func body(_ available: CGFloat, noticeSteps: Int = 4, hasKey: Bool = true,
                      footer: @escaping (Int?) -> CGFloat?) -> PanelTileBody {
        panelTileBody(available: available, gap: 5, noticeSteps: noticeSteps, hasKey: hasKey, footerHeight: footer) {
            PanelTilePlanTests.plan(tiles, height: available, notice: $0)
        }
    }

    @Test("With room: the full notice and every tile")
    func roomy() {
        let all = body(220, footer: footer)
        #expect(all.plan.tiles.count == 4 && all.notice == 0 && !all.opensHearth)
    }

    @Test("A little short: the notice shortens, step by step, before any tile goes")
    func noticeFirst() {
        // The second row keeps its place, half the body down, and 36 pt above the gap (5) and a footer of 66, 52, 50, 48.
        for (available, step) in [(CGFloat(220), 0), (219, 1), (192, 1), (188, 2), (184, 3)] {
            let chosen = body(available, footer: footer)
            #expect(chosen.plan.tiles.count == 4 && chosen.notice == step, "\(available)")
        }
    }

    @Test("Shorter: tiles go only when no shorter notice would keep them")
    func tilesNext() {
        let two = body(115, footer: footer)
        #expect(two.plan.tiles.count == 2 && two.notice == 0, "the full notice again: a shorter one shows no more tiles")
        // 20 pt are left above the shorter notice: both keep their places, glyph and name only.
        let low = body(75, footer: footer)
        #expect(low.plan.tiles.count == 2 && low.plan.tiles.allSatisfy(\.glyphAndName) && low.notice == 2)
    }

    @Test("No room for any tile: the notice above its key; then the key alone, never cut")
    func noTiles() {
        let notice = body(60, footer: footer), key = body(40, footer: footer)
        #expect(notice.plan.tiles.isEmpty && notice.notice == 3 && !notice.opensHearth)
        #expect(key.plan.tiles.isEmpty && key.notice == nil && !key.opensHearth, "the fix key is the card's one key")
    }

    @Test("A notice step that can't be drawn on its lines (the short form wrapping) is skipped")
    func undrawableSteps() {
        // Only the smallest short step fits one line (AX5 in a narrow body).
        let ax5: (Int?) -> CGFloat? = { step in step == nil ? 34 : step == 3 ? 10 + 4 + 34 : nil }
        #expect(body(200, footer: ax5).notice == 3)
        #expect(body(40, footer: ax5).notice == nil)
    }

    @Test("Nothing fits and nothing else is drawn: \"Open Hearth\", never a blank body (F-108e)")
    func neverBlank() {
        let bare: (Int?) -> CGFloat? = { $0 == nil ? 0 : nil }
        #expect(body(15, noticeSteps: 0, hasKey: false, footer: bare).opensHearth)
        for available in stride(from: CGFloat(20), through: 220, by: 1) {
            let chosen = body(available, noticeSteps: 0, hasKey: false, footer: bare)
            #expect(!chosen.opensHearth && !chosen.plan.tiles.isEmpty, "\(available)")
        }
        #expect(PanelAction.openHearth.label == "Open Hearth" && !PanelAction.openHearth.reconnect)
    }

    @Test("Each body fits its height while the key alone does")
    func alwaysFits() {
        for available in stride(from: CGFloat(34), through: 220, by: 1) {
            let chosen = body(available, footer: footer)
            let grid = chosen.plan.tiles.isEmpty ? 0 : chosen.plan.drawnHeight(gap: 6, moreGap: 2) + 5
            #expect(grid + (footer(chosen.notice) ?? 0) <= available + 0.001, "\(available)")
        }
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
