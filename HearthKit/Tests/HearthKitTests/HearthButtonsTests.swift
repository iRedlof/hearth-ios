import CoreGraphics
import Testing
@testable import HearthKit

@Suite("HearthButtons Tests")
struct HearthButtonsTests {
    @Test("Button heights from metrics") @MainActor
    func buttonHeightsFromMetrics() {
        #expect(InkButtonStyle.height == HearthMetrics.buttonH)
        #expect(InlineRowButtonStyle.height == HearthMetrics.buttonHSmall)
    }

    @Test("The in-row primary button is the secondary button's height") @MainActor
    func smallInkMatchesInline() {
        #expect(InkButtonStyle.smallHeight == InlineRowButtonStyle.height)
        #expect(InkButtonStyle.Size.small.height == HearthMetrics.buttonHSmall)
        #expect(InkButtonStyle.Size.regular.height == InkButtonStyle.height)
    }

    @Test("A drawn 32 or 40 pt button still has a 44 pt tap area") @MainActor
    func tapAreaReachesTheMinimum() {
        for drawn in [InkButtonStyle.height, InkButtonStyle.smallHeight, InlineRowButtonStyle.height] {
            #expect(drawn + 2 * hearthTapOutset(drawnHeight: drawn) == HearthMetrics.minTapTarget)
        }
        #expect(hearthTapOutset(drawnHeight: 60) == 0)
    }

    @Test("A destructive button is a full tap target") @MainActor
    func destructiveIsAFullTapTarget() {
        #expect(DestructiveButtonStyle.height == HearthMetrics.minTapTarget)
        #expect(DestructiveButtonStyle.height >= 44)
    }
}
