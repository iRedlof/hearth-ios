import Foundation
import Testing
@testable import HearthKit

/// QA-73 / F-100: which parking levels the card draws, from the room the fit measured. Every level
/// by name while all fit (roomy rows, then tight, then compact; the label while it fits), else the
/// most free levels that fit with one "+N more levels" line, else none: a level row is never cut,
/// the levels are dropped whole (VoiceOver still reads them).
@Suite("ChargePoint card: the level rows")
struct CpCardFloorPlanTests {
    /// Roomy, tight, compact rows; the "+N more levels" line; the label over them.
    static let tiers: [Double] = [16, 14, 12]
    static let more = 13.0
    static let label = 15.0

    static func plan(_ free: [Int], room: Double, label: Double? = Self.label) -> CpCardFloorPlan {
        cpCardFloorPlan(free: free, tiers: tiers, moreHeight: more, room: room, labelHeight: label)
    }

    @Test("All fit roomy with the label: every level by name")
    func allRoomy() {
        let plan = Self.plan([3, 12, 17, 15], room: 4 * 16 + 15)
        #expect(plan == CpCardFloorPlan(order: [0, 1, 2, 3], more: 0, tier: 0, showsLabel: true))
    }

    @Test("The label gives way before the rows tighten")
    func labelFirst() {
        #expect(Self.plan([3, 12, 17, 15], room: 4 * 16) == CpCardFloorPlan(order: [0, 1, 2, 3], more: 0, tier: 0, showsLabel: false))
    }

    @Test("Then the rows tighten: tight, then compact")
    func tighten() {
        #expect(Self.plan([3, 12, 17, 15], room: 4 * 14).tier == 1)
        #expect(Self.plan([3, 12, 17, 15], room: 4 * 12) == CpCardFloorPlan(order: [0, 1, 2, 3], more: 0, tier: 2, showsLabel: false))
    }

    @Test("Too many for any row size: the most free that fit, with +N more, ties by name")
    func mostFree() {
        let plan = Self.plan([3, 12, 17, 15, 22, 10], room: 3 * 12 + 13)
        #expect(plan == CpCardFloorPlan(order: [4, 2, 3], more: 3, tier: 2, showsLabel: false))
        #expect(Self.plan([5, 5, 5, 5], room: 2 * 12 + 13).order == [0, 1], "equal free: the first by name")
    }

    @Test("Not even one row and its +N more line fit: no level rows at all, never a cut one")
    func dropWhole() {
        #expect(Self.plan([3, 12, 17, 15, 22, 10], room: 12 + 13 - 0.5) == .none)
        #expect(Self.plan([3, 12], room: 10) == .none)
    }

    @Test("One level: drawn while its row fits, else none")
    func oneLevel() {
        #expect(Self.plan([4], room: 12) == CpCardFloorPlan(order: [0], more: 0, tier: 2, showsLabel: false))
        #expect(Self.plan([4], room: 11.5) == .none)
    }

    @Test("No label to show: never a label")
    func noLabel() {
        #expect(Self.plan([3, 12], room: 2 * 16 + 15, label: nil) == CpCardFloorPlan(order: [0, 1], more: 0, tier: 0, showsLabel: false))
    }

    @Test("No levels: nothing")
    func empty() {
        #expect(Self.plan([], room: 100) == .none)
    }

    @Test("The rows' height, for the room left under them")
    func height() {
        #expect(Self.plan([3, 12, 17, 15, 22, 10], room: 3 * 12 + 13).height(tiers: Self.tiers, moreHeight: Self.more) == 3 * 12 + 13)
        #expect(CpCardFloorPlan.none.height(tiers: Self.tiers, moreHeight: Self.more) == 0)
    }
}
