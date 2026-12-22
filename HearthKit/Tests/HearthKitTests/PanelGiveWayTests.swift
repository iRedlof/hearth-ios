import CoreGraphics
import Testing
@testable import HearthKit

/// F-108d (#290): at large Dynamic Type a widget's header, its fix key and its rail give way whole,
/// lowest priority first, measured as drawn; nothing is pushed out of view and nothing ends in "…".
/// Widths here are 10 pt per character at scale 1 (a step or scale multiplies it).
@Suite("Headers, fix keys and rails give way whole (F-108b/c/d)")
struct PanelGiveWayTests {
    private func chars(_ text: String, _ factor: CGFloat = 1) -> CGFloat { CGFloat(text.count) * 10 * factor }
    /// Title steps 1, 0.9, 0.8 as the header's.
    private let steps: [CGFloat] = [1, 0.9, 0.8]
    private func title(_ text: String, _ step: Int) -> CGFloat { chars(text, steps[step]) }

    // MARK: The header (F-108d)

    @Test("Room for everything: the full title, the stamp and ↻")
    func headerFits() {
        let fit = panelHeaderFit(title: "Quick actions", width: 300, titleSteps: 3, stampRoom: 100, reloadRoom: 26,
                                 gap: 6, titleTrailing: 0, titleWidth: title)
        #expect(fit == PanelHeaderFit(showsStamp: true, titleStep: 0, titleLines: ["Quick actions"]))
    }

    @Test("A title shrinks a step before anything drops")
    func headerShrinksFirst() {
        // 130 at step 0, 117 at step 1; 230 - 100 - 6 = 124.
        let fit = panelHeaderFit(title: "Quick actions", width: 230, titleSteps: 3, stampRoom: 100, reloadRoom: 26,
                                 gap: 6, titleTrailing: 0, titleWidth: title)
        #expect(fit == PanelHeaderFit(showsStamp: true, titleStep: 1, titleLines: ["Quick actions"]))
    }

    @Test("The stamp drops before the title is cut, and ↻ stays")
    func headerDropsTheStamp() {
        // With the stamp: 170 - 100 - 6 = 64, no step fits. Without: 170 - 26 - 6 = 138.
        let fit = panelHeaderFit(title: "Quick actions", width: 170, titleSteps: 3, stampRoom: 100, reloadRoom: 26,
                                 gap: 6, titleTrailing: 0, titleWidth: title)
        #expect(fit == PanelHeaderFit(showsStamp: false, titleStep: 0, titleLines: ["Quick actions"]))
    }

    @Test("Still too wide: the title wraps whole words onto two lines, never \"…\"")
    func headerWraps() {
        // 13 chars at step 0.8 is 104 > 90 - 26 - 6 = 58; "Quick" 50, "actions" 70 at step 0... 56 at 0.8.
        let fit = panelHeaderFit(title: "Quick actions", width: 90, titleSteps: 3, stampRoom: 100, reloadRoom: 26,
                                 gap: 6, titleTrailing: 0, titleWidth: title)
        #expect(fit == PanelHeaderFit(showsStamp: false, titleStep: 2, titleLines: ["Quick", "actions"]))
    }

    @Test("A title link's chevron takes its room beside the title")
    func headerChevron() {
        // Without the chevron "Quick actions" fits 130 <= 300 - 100 - 6; with 80 pt more it doesn't.
        let fit = panelHeaderFit(title: "Quick actions", width: 300, titleSteps: 3, stampRoom: 100, reloadRoom: 26,
                                 gap: 6, titleTrailing: 80, titleWidth: title)
        #expect(fit.showsStamp == true && fit.titleStep == 2)
    }

    @Test("No stamp to show (no check time, small print off): only ↻ is beside the title")
    func headerWithoutAStamp() {
        let fit = panelHeaderFit(title: "Quick actions", width: 170, titleSteps: 3, stampRoom: nil, reloadRoom: 26,
                                 gap: 6, titleTrailing: 0, titleWidth: title)
        #expect(fit == PanelHeaderFit(showsStamp: false, titleStep: 0, titleLines: ["Quick actions"]))
    }

    @Test("Nothing to check yet: the title has the whole width")
    func headerWithoutFreshness() {
        let fit = panelHeaderFit(title: "Quick actions", width: 130, titleSteps: 3, stampRoom: nil, reloadRoom: nil,
                                 gap: 6, titleTrailing: 0, titleWidth: title)
        #expect(fit == PanelHeaderFit(showsStamp: false, titleStep: 0, titleLines: ["Quick actions"]))
    }

    // MARK: The Lights header (F-108d)

    @Test("The Lights header gives way whole: the stamp, then the count; \"Lights ›\" and ↻ stay")
    func lightsHeader() {
        func fit(_ width: CGFloat) -> LightsHeaderFit {
            lightsHeaderFit(width: width, title: 60, count: 80, stampRoom: 100, reloadRoom: 26, gap: 6, minimumGap: 4)
        }
        // Everything: 60 + 6 + 80 + 4 + 100 = 250.
        #expect(fit(250) == LightsHeaderFit(showsStamp: true, showsCount: true))
        // No stamp: 60 + 6 + 80 + 4 + 26 = 176.
        #expect(fit(200) == LightsHeaderFit(showsStamp: false, showsCount: true))
        // Neither: the title and ↻ alone.
        #expect(fit(120) == LightsHeaderFit(showsStamp: false, showsCount: false))
        // No count to show (a prompt stands in): the stamp needs only the title's room.
        #expect(lightsHeaderFit(width: 170, title: 60, count: nil, stampRoom: 100, reloadRoom: 26, gap: 6, minimumGap: 4)
            == LightsHeaderFit(showsStamp: true, showsCount: false))
    }

    // MARK: The fix key (F-108d)

    @Test("A fix key's labels: its own, then its short form")
    func keyForms() {
        #expect(PanelAction.openSettings.labelForms == ["Open Settings", "Settings"])
        #expect(PanelAction.signIn.labelForms == ["Sign in"])
        #expect(PanelAction.connect.labelForms == ["Connect"])
        #expect(PanelAction.choose("Choose favourites").labelForms == ["Choose favourites"])
        #expect(PanelAction.openSettings.distinctShortLabel == "Settings")
        #expect(PanelAction.signIn.distinctShortLabel == nil)
    }

    @Test("The key keeps its words before its arrow, and its short label before it shrinks")
    func keyGivesWay() {
        let forms = PanelAction.openSettings.labelForms
        func fit(_ room: CGFloat) -> PanelKeyFit {
            panelFixKeyFit(forms: forms, room: room, iconRoom: 20, height: 34, lineHeight: { 20 * CGFloat($0) }) {
                chars($0, CGFloat($1))
            }
        }
        #expect(fit(200) == PanelKeyFit(text: "Open Settings", scale: 1, icon: true))
        #expect(fit(140) == PanelKeyFit(text: "Open Settings", scale: 1, icon: false))
        #expect(fit(110) == PanelKeyFit(text: "Settings", scale: 1, icon: true))
        #expect(fit(85) == PanelKeyFit(text: "Settings", scale: 1, icon: false))
        let shrunk = fit(70)
        #expect(shrunk.text == "Settings" && !shrunk.icon && shrunk.scale < 1 && shrunk.scale >= CP_KEY_FLOOR)
        #expect(chars("Settings", CGFloat(shrunk.scale)) <= 70)
        // Too narrow even at the floor: the short label at the floor, never "…".
        #expect(fit(20) == PanelKeyFit(text: "Settings", scale: CP_KEY_FLOOR, icon: false))
    }

    @Test("At large type the key's words fit its height too: smaller, without the arrow, never past the key")
    func keyFitsItsHeight() {
        // A 44 pt line at scale 1 (AX5) in a 34 pt key: 0.75 is the first step at or under 34 (33).
        func fit(_ room: CGFloat) -> PanelKeyFit {
            panelFixKeyFit(forms: PanelAction.openSettings.labelForms, room: room, iconRoom: 20, height: 34,
                           lineHeight: { 44 * CGFloat($0) }) { chars($0, CGFloat($1)) }
        }
        // "Open Settings" at 0.75 is 97.5 wide: the full label stays when the width allows it.
        #expect(fit(200) == PanelKeyFit(text: "Open Settings", scale: 0.75, icon: false))
        // Narrower: the short label at the same size, never the full label smaller still.
        #expect(fit(80) == PanelKeyFit(text: "Settings", scale: 0.75, icon: false))
    }

    // MARK: The rail (F-108b/c)

    @Test("A headline's short form (F-108c)")
    func railShortWords() {
        #expect(panelRailShortWord("No actions") == "None")
        #expect(panelRailShortWord("No batteries") == "None")
        #expect(panelRailShortWord("None yet") == "None")
        #expect(panelRailShortWord("No reading") == "Waiting")
        #expect(panelRailShortWord("Can't read") == "Offline")
        #expect(panelRailShortWord("4 unavailable") == "4")
        #expect(panelRailShortWord("Checking…") == nil)
        #expect(panelRailShortWord("Set up") == nil)
    }

    /// A rail 100 wide and `height` tall: glyphs as tall as their size, word lines 1.2× their size,
    /// detail lines 20 pt at scale 1 and 10 pt per character.
    private func rail(word: String = "4 actions", details: [String], width: CGFloat = 100,
                      height: CGFloat) -> PanelRailPlan {
        panelRailPlan(word: word, wordLines: 1, longWord: false, details: details, width: width, height: height,
                      textScale: 1, measure: PanelRailMeasure(
                          glyphHeight: { $0 },
                          wordWidth: { text, size in CGFloat(text.count) * size * 0.5 },
                          wordLineHeight: { $0 * 1.2 },
                          detailWidth: { text, scale in CGFloat(text.count) * 10 * scale },
                          detailLineHeight: { 20 * $0 }))
    }

    @Test("Room enough: the largest glyph and headline, with every detail line")
    func railFits() {
        let plan = rail(details: ["Ready to run"], width: 200, height: 400)
        #expect(plan.fit == PanelRailFit.choices[0])
        #expect(plan.word == ["4 actions"])
        #expect(plan.details == [PanelRailDetailPlan(lines: ["Ready to run"], scale: 1)])
    }

    @Test("A detail line that can't be drawn whole gives way whole, never \"Rea…\" (F-108b)")
    func railDropsAnUnfitDetail() {
        // "Ready" alone is 50 pt; at AX5's width of 40 not even one word fits a line.
        let plan = rail(details: ["Ready to run"], width: 40, height: 400)
        #expect(plan.details.isEmpty)
        #expect(plan.word != nil)
    }

    @Test("A detail line wraps whole words before it gives way")
    func railWrapsADetail() {
        let plan = rail(details: ["Ready to run"], width: 70, height: 400)
        #expect(plan.details == [PanelRailDetailPlan(lines: ["Ready", "to run"], scale: 1)])
    }

    @Test("Short of height the tertiary line goes before the detail line, and both before the headline")
    func railDropOrder() {
        let tall = rail(details: ["of 4 actions", "Choose"], width: 200, height: 400)
        #expect(tall.details.count == 2)
        // Glyph 20 + gap 4 + word 19.2 + gap 3 + one detail 20 + padding 24 ≈ 90.2: one detail.
        let one = rail(details: ["of 4 actions", "Choose"], width: 200, height: 92)
        #expect(one.details.map(\.lines) == [["of 4 actions"]])
        let none = rail(details: ["of 4 actions", "Choose"], width: 200, height: 70)
        #expect(none.details.isEmpty && none.word == ["4 actions"])
    }

    @Test("A headline too wide takes its short form before it shrinks, never \"…\" (F-108c)")
    func railShortHeadline() {
        // "4 unavailable" is 13 × 8 = 104 at 16 pt, wider than 90; "4" fits.
        let plan = rail(word: "4 unavailable", details: [], width: 90, height: 400)
        #expect(plan.word == ["4"])
    }

    @Test("A headline without a short form shrinks to fit, not below the floor")
    func railShrinksHeadline() {
        let plan = rail(word: "Checking…", details: [], width: 60, height: 400)
        #expect(plan.word == ["Checking…"])
        let size = plan.fit.wordSize * plan.wordScale
        #expect(size >= 9)
        #expect(CGFloat(9) * size * 0.5 <= 60)
    }
}
