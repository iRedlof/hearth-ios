import Foundation
import Testing
@testable import HearthCore

/// A widget or Live Activity link always opens Hearth first (WidgetKit can't open another app), so
/// Hearth must hand "chargepoint://" on to ChargePoint's app, or to its App Store page.
@Suite("Open app hands off to ChargePoint")
struct CpOpenAppTests {
    @Test("A ChargePoint link is handed on: the app first, then its App Store page")
    func chargePointLinkIsForwarded() throws {
        let urls = try #require(cpExternalOpenTargets(for: URL(string: "chargepoint://")!))
        #expect(urls.map(\.absoluteString) == ["chargepoint://", "https://apps.apple.com/app/id356866743"])
    }

    @Test("The scheme is matched without regard to case and keeps its path")
    func schemeCaseAndPath() throws {
        let urls = try #require(cpExternalOpenTargets(for: URL(string: "ChargePoint://station/123")!))
        #expect(urls.first?.absoluteString == "ChargePoint://station/123")
    }

    @Test("Hearth's own links are not handed on")
    func ownLinksStay() {
        #expect(cpExternalOpenTargets(for: URL(string: "hearth://thermostat")!) == nil)
        #expect(cpExternalOpenTargets(for: URL(string: "https://example.com")!) == nil)
    }
}
