import Testing
import CoreGraphics
@testable import HearthKit

@Suite("Widget placeholder skeleton layout")
struct WidgetPlaceholderLayoutTests {
    /// The smallest medium card (329×155) less the rail's and the body's vertical padding (12 + 12),
    /// the Lock Screen rectangle's height (72 on the smallest phones), the small square less padding.
    @Test("Every bar set fits its smallest slot", arguments: [
        (WidgetPlaceholderLayout.railRows, CGFloat(155 - 24)),
        (WidgetPlaceholderLayout.bodyRows, CGFloat(155 - 24)),
        (WidgetPlaceholderLayout.squareRows, CGFloat(141 - 26)),
        (WidgetPlaceholderLayout.lockRows, CGFloat(72)),
    ])
    func barsFit(_ rows: [WidgetPlaceholderLayout.Row], slotHeight: CGFloat) {
        #expect(!rows.isEmpty)
        #expect(WidgetPlaceholderLayout.height(rows) <= slotHeight)
        #expect(rows.allSatisfy { $0.widthFraction > 0 && $0.widthFraction <= 1 && $0.height > 0 })
    }

    @Test("The height counts every bar and the gaps between them")
    func heightCountsGaps() {
        let rows = [WidgetPlaceholderLayout.Row(widthFraction: 1, height: 10), .init(widthFraction: 1, height: 20)]
        #expect(WidgetPlaceholderLayout.height(rows) == 30 + WidgetPlaceholderLayout.rowGap)
        #expect(WidgetPlaceholderLayout.height([]) == 0)
    }
}
