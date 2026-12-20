import Foundation
import Testing
import HearthCore
@testable import HearthKit

/// F-102 (owner, 2026-12-20): the tracker's done milestones keep the run colour once they happen.
@Suite("ChargePoint tracker node colours")
struct CpTrackerPaletteTests {
    static let accent = BeaconTone.orange.fillARGB
    static let running: [CpTrackerState] = [
        CpTrackerState(current: .yourTurn, marker: nil),
        CpTrackerState(current: .plugIn, marker: .attention),
        CpTrackerState(current: .charging, marker: .warning),
        CpTrackerState(current: .done, marker: nil),
        CpTrackerState(current: .done, marker: .overdue),
    ]

    @Test("A passed milestone fills with the run colour, on every stage", arguments: running)
    func doneFillsWithAccent(state: CpTrackerState) {
        let passed = CpTrackerMilestone.allCases.filter { $0.rawValue < state.current!.rawValue }
        #expect(!passed.isEmpty)
        for milestone in passed {
            #expect(CpTrackerNode(milestone, in: state) == .done)
            #expect(CpTrackerPalette.fillARGB(milestone, in: state, accentARGB: Self.accent) == Self.accent)
        }
    }

    @Test("Overdue: only the current Done node is red, the passed ones stay the run colour")
    func overdueCurrentRedDoneAccent() {
        let state = CpTrackerState(current: .done, marker: .overdue)
        #expect(CpTrackerPalette.fillARGB(.done, in: state, accentARGB: Self.accent) == CpTrackerPalette.overdueARGB)
        for milestone in [CpTrackerMilestone.inLine, .yourTurn, .plugIn, .charging] {
            #expect(CpTrackerPalette.fillARGB(milestone, in: state, accentARGB: Self.accent) == Self.accent)
        }
    }

    @Test("At Done every node is the run colour")
    func doneRunAllAccent() {
        let state = CpTrackerState(current: .done, marker: nil)
        for milestone in CpTrackerMilestone.allCases {
            #expect(CpTrackerPalette.fillARGB(milestone, in: state, accentARGB: Self.accent) == Self.accent)
        }
    }

    @Test("Milestones still to come have no fill; not started has none at all")
    func aheadUnfilled() {
        let state = CpTrackerState(current: .plugIn, marker: nil)
        #expect(CpTrackerPalette.fillARGB(.charging, in: state, accentARGB: Self.accent) == nil)
        #expect(CpTrackerPalette.fillARGB(.done, in: state, accentARGB: Self.accent) == nil)
        for milestone in CpTrackerMilestone.allCases {
            #expect(CpTrackerNode(milestone, in: cpTrackerNotJoined) == .ahead)
            #expect(CpTrackerPalette.fillARGB(milestone, in: cpTrackerNotJoined, accentARGB: Self.accent) == nil)
        }
    }

    @Test("A done node and the current node share one fill and one glyph on the run colour", arguments: running)
    func doneAndCurrentShareGlyph(state: CpTrackerState) {
        let current = state.current!
        for milestone in CpTrackerMilestone.allCases where milestone.rawValue < current.rawValue {
            if state.marker != .overdue {
                #expect(CpTrackerPalette.fillARGB(milestone, in: state, accentARGB: Self.accent)
                    == CpTrackerPalette.fillARGB(current, in: state, accentARGB: Self.accent))
            }
            #expect(CpTrackerPalette.glyphARGB(milestone, in: state) == CpTrackerPalette.glyphARGB(current, in: state))
        }
        #expect(CpTrackerPalette.glyphARGB(current, in: state) == 0xFFFFFFFF)
    }

    @Test("A milestone still to come has no filled-node glyph (it draws the card's ink, outlined)")
    func aheadHasNoFilledGlyph() {
        let state = CpTrackerState(current: .yourTurn, marker: nil)
        for milestone in [CpTrackerMilestone.plugIn, .charging, .done] {
            #expect(CpTrackerPalette.glyphARGB(milestone, in: state) == nil)
        }
        for milestone in CpTrackerMilestone.allCases {
            #expect(CpTrackerPalette.glyphARGB(milestone, in: cpTrackerNotJoined) == nil)
        }
    }

    @Test("The overdue red keeps the white glyph at 3:1 or more")
    func overdueGlyphContrast() {
        let state = CpTrackerState(current: .done, marker: .overdue)
        let glyph = CpTrackerPalette.glyphARGB(.done, in: state) ?? 0
        let fill = CpTrackerPalette.fillARGB(.done, in: state, accentARGB: Self.accent) ?? 0
        #expect(WcagContrast.ratio(glyph, fill) >= 3)
    }

    @Test("WCAG contrast: the known pairs")
    func wcagKnownPairs() {
        #expect(abs(WcagContrast.ratio(0xFFFFFFFF, 0xFF000000) - 21) < 0.001)
        #expect(WcagContrast.ratio(0xFF777777, 0xFF777777) == 1)
        #expect(WcagContrast.ratio(0xFFFFFFFF, 0xFF000000) == WcagContrast.ratio(0xFF000000, 0xFFFFFFFF))
        // White on the run's orange (QA-88) and on the overdue red, as reported on #283.
        #expect(abs(WcagContrast.ratio(0xFFFFFFFF, Self.accent) - 2.45) < 0.01)
        #expect(abs(WcagContrast.ratio(0xFFFFFFFF, CpTrackerPalette.overdueARGB) - 3.08) < 0.01)
    }
}
