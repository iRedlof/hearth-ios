import Testing
import CoreGraphics
@testable import HearthKit

/// The tile grid's text is fitted in code, once per layout, instead of by offering SwiftUI every
/// shorter cut and every state-line size (`ViewThatFits`). That fan-out took the Lights widget's
/// extension past 100 MB with real lights (Release, Simulator) and iOS ended it on the iPhone,
/// so the widget drew plain white (TestFlight 80).
@Suite("Tile text is fitted in code")
struct PanelTextPlanTests {
    /// 6 pt per character at scale 1.
    private func width(_ text: String) -> CGFloat { CGFloat(text.count) * 6 }
    private func width(_ text: String, _ scale: CGFloat) -> CGFloat { CGFloat(text.count) * 6 * scale }

    @Test("A name that fits one line stays one line")
    func oneLine() {
        #expect(panelFittedText("Kitchen", width: 60, lines: 2, measure: width) == "Kitchen")
    }

    @Test("A longer name wraps between words into its two lines")
    func wraps() {
        #expect(panelFittedText("Guest Bathroom Lights", width: 90, lines: 2, measure: width) == "Guest Bathroom\nLights")
    }

    @Test("A name too long for two lines ends in a tight cut that fits")
    func cut() {
        let fitted = panelFittedText("Upstairs primary bedroom reading lamp", width: 60, lines: 2, measure: width)
        let lines = fitted.split(separator: "\n").map(String.init)
        #expect(lines.count == 2)
        #expect(lines.allSatisfy { width($0) <= 60 })
        #expect(fitted.hasSuffix("…"))
        #expect(fitted.hasPrefix("Upstairs"))
    }

    @Test("Wrapping keeps whole words and refuses a word wider than the line")
    func wrapping() {
        #expect(panelWrappedLines("Front Porch Lights", width: 66, lines: 2, measure: width) == ["Front Porch", "Lights"])
        // A word longer than a line breaks mid-word into the lines left free (as text wraps).
        #expect(panelWrappedLines("Supercalifragilistic", width: 60, lines: 2, measure: width) == ["Supercalif", "ragilistic"])
        #expect(panelWrappedLines("Supercalifragilisticexpialidocious", width: 60, lines: 2, measure: width) == nil)
        #expect(panelWrappedLines("One two three four", width: 30, lines: 2, measure: width) == nil)
    }

    @Test("The page takes the largest state-line size at which every tile's shortest line fits")
    func pageScale() {
        let plan = panelReadingPlan([["On · 80% · Fixture 3", "On · Fixture 3", "Fixture 3"], ["On · 80%", "On"]],
                                    slotWidth: 60, scales: [1, 0.9, 0.8], measure: width)
        #expect(plan.scale == 1)
        // At that size each tile shows its most complete line that fits.
        #expect(plan.lines == ["Fixture 3", "On · 80%"])
    }

    @Test("A page whose shortest line is too wide steps down together, to the smallest size at most")
    func pageShrinks() {
        let plan = panelReadingPlan([["Unavailable"], ["Off"]], slotWidth: 60, scales: [1, 0.9, 0.8], measure: width)
        #expect(plan.scale == 0.9)
        let tight = panelReadingPlan([["Unavailable now"], ["Off"]], slotWidth: 40, scales: [1, 0.8], measure: width)
        #expect(tight.scale == 0.8)
        #expect(tight.lines == ["Unavailable now", "Off"])
    }

    @Test("A tile without a state line draws none")
    func noLines() {
        let plan = panelReadingPlan([[], ["On"]], slotWidth: 60, scales: [1], measure: width)
        #expect(plan.lines == ["", "On"])
    }

    @Test("A long single-word name uses both lines before it is cut")
    func longWord() {
        #expect(panelFittedText("Supercalifragilistic", width: 60, lines: 2, measure: width) == "Supercalif\nragilistic")
        let cut = panelFittedText("Supercalifragilisticexpialidocious", width: 60, lines: 2, measure: width)
        #expect(cut.split(separator: "\n").count == 2)
        #expect(cut.hasSuffix("…"))
    }
}
