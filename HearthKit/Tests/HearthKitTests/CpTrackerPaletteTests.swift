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

    @Test("A done node and the current node share one fill and one glyph on the run colour")
    func doneAndCurrentShareGlyph() {
        let state = CpTrackerState(current: .charging, marker: nil)
        let done = CpTrackerPalette.fillARGB(.plugIn, in: state, accentARGB: Self.accent)
        let current = CpTrackerPalette.fillARGB(.charging, in: state, accentARGB: Self.accent)
        #expect(done == current)
        #expect(CpTrackerPalette.filledGlyphARGB == 0xFFFFFFFF)
    }

    @Test("The overdue red keeps the white glyph at 3:1 or more")
    func overdueGlyphContrast() {
        #expect(Self.contrast(CpTrackerPalette.filledGlyphARGB, CpTrackerPalette.overdueARGB) >= 3)
    }

    /// WCAG contrast of two opaque colours: (lighter + 0.05) / (darker + 0.05).
    static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        func luminance(_ argb: UInt32) -> Double {
            func channel(_ shift: UInt32) -> Double {
                let c = Double((argb >> shift) & 0xFF) / 255
                return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
        }
        let (x, y) = (luminance(a), luminance(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
}
