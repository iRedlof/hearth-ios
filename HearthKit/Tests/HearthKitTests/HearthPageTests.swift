import Testing
import SwiftUI
@testable import HearthKit

@Suite("HearthPage")
struct HearthPageTests {
    @Test("Every page title carries the identifier UI tests look for")
    func titleIdentifier() {
        #expect(HearthPageTitle<EmptyView>.accessibilityID == "hearth.pageTitle")
    }

    @Test("The page title is the large title token, as on Home")
    func titleToken() {
        #expect(HearthFont.spec(.largeTitle).size == 34)
    }
}
