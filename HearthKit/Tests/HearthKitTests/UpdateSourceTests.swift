import Testing
import Foundation
@testable import HearthKit

@Suite("Where updates come from")
struct UpdateSourceTests {
    @Test("A TestFlight build can check for updates in TestFlight")
    func testFlight() {
        let source = hearthUpdateSource(receiptName: "sandboxReceipt", hasEmbeddedProfile: false)
        #expect(source == .testFlight)
        #expect(source.url == URL(string: "itms-beta://"))
    }

    @Test("A build installed from a Mac, an App Store build or an unknown one offers nothing")
    func nothingToCheck() {
        #expect(hearthUpdateSource(receiptName: "sandboxReceipt", hasEmbeddedProfile: true) == .none)
        #expect(hearthUpdateSource(receiptName: "receipt", hasEmbeddedProfile: false) == .none)
        #expect(hearthUpdateSource(receiptName: nil, hasEmbeddedProfile: false) == .none)
        #expect(HearthUpdateSource.none.url == nil)
    }
}
