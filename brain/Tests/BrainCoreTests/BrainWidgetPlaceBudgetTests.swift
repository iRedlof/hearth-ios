import Foundation
import Testing
@testable import BrainCore

/// The place-only widget push budget (0.3.23, `WidgetPlacePolicy`), on its own.
@Suite struct BrainWidgetPlaceBudgetTests {
    @Test func theBudgetMathFitsWidgetKitsDay() {
        // Apple: about 40 to 70 widget reloads a day. A charging day's moments (join, offer, held,
        // charging, done, Auto, a snooze and back, twice) are about 20; 16 place pushes leave room.
        #expect(WidgetPlacePolicy.gap == 15 * 60)
        #expect(WidgetPlacePolicy.perDay == 16)
        #expect(WidgetPlacePolicy.window == 24 * 3600)
        #expect(WidgetPlacePolicy.perDay + 20 <= 40)
    }

    @Test func theBudgetRulesAreItsOwn() {
        var budget = WidgetPlaceBudget()
        #expect(budget.allows(at: t0))
        budget = budget.spent(at: t0)
        #expect(!budget.allows(at: t0 + 899), "within the gap")
        #expect(budget.allows(at: t0 + 900))
        for n in 1..<16 { budget = budget.spent(at: t0 + Double(n) * 900) }
        #expect(!budget.allows(at: t0 + 16 * 900), "16 in the window")
        #expect(!budget.allows(at: t0 + 24 * 3600 - 1))
        #expect(budget.allows(at: t0 + 24 * 3600), "the first one left the window")
        // A clock stepped back never stalls it: a push "in the future" no longer counts.
        #expect(WidgetPlaceBudget().spent(at: t0 + 3600).allows(at: t0))
    }
}
