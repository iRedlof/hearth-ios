import Foundation
import Testing
@testable import HearthKit

/// QA-105 part 2 (F-105 Q10, CPB-UPDATE-HEARTH): "Update Hearth"'s key opens TestFlight, else the
/// App Store, never the ChargePoint app.
@Suite("Update Hearth opens TestFlight or the App Store, never ChargePoint (QA-105)")
struct CpUpdateHearthKeyTests {
    typealias F = CpBrainFixture

    @Test func theNoticeSaysItsOwnKind() {
        let card = CpBrainNotice.updateHearth(from: nil, checkedAt: F.t0)
        #expect(card.primary == .updateHearth)
        #expect(card.actionLabel == CpPrimaryAction.updateHearth.label)
        #expect(CpPrimaryAction.updateHearth.label == "Update Hearth")
    }

    @Test func itsKeyRoutesToTheUpdateNeverTheChargePointApp() async throws {
        var phone = try #require(F.phoneJson(CpBrainPhoneView(state: F.offered, display: F.iPhoneDisplay(F.offered),
                                                              observedAt: F.t0)) as? [String: Any])
        phone["version"] = 2
        let unsupported = await F.read(try F.brainBody(now: F.t0, phone: phone), store: nil)
        #expect(unsupported.display.setupSentence == CpBrainText.updateHearth)
        let kept = CpBrainNotice.updateHearth(from: F.iPhoneDisplay(F.offered), checkedAt: F.t0)
        for card in [unsupported.display, kept] {
            for brainMode in [true, false] {
                let route = cpPrimaryKeyRoute(card, origin: "", brainMode: brainMode)
                #expect(route == .updateHearth)
                #expect(route != .openApp)
            }
        }
    }

    @Test func theLinkIsHearthsOwn() {
        #expect(cpUpdateHearthLink.scheme == "hearth")
        #expect(cpIsUpdateHearthLink(URL(string: "hearth://update")!))
        #expect(!cpIsUpdateHearthLink(URL(string: "chargepoint://")!))
        #expect(cpExternalOpenTargets(for: cpUpdateHearthLink) == nil, "never handed to ChargePoint")
    }

    /// TestFlight first; any other build gets Hearth's TestFlight link, never the App Store's front
    /// page (Hearth has no listing there).
    @Test func testFlightThenHearthsTestFlightLinkNeverTheAppStoreFrontPage() {
        #expect(hearthUpdateTargets(.testFlight) == [URL(string: "itms-beta://")!, hearthTestFlightInvite])
        #expect(hearthUpdateTargets(.none) == [hearthTestFlightInvite])
        for source in [HearthUpdateSource.testFlight, .none] {
            #expect(!hearthUpdateTargets(source).contains { $0.scheme == "itms-apps" }, "\(source)")
        }
        #expect(hearthTestFlightInvite.host == "testflight.apple.com")
    }

    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    /// Both card views draw the key as Hearth's update link, and the app hands it on.
    @Test func theViewsAndTheAppAreWired() throws {
        for path in ["Shared/CpBeaconView.swift", "Shared/CpCard/CpCardView.swift"] {
            let text = try String(contentsOf: Self.root.appendingPathComponent(path), encoding: .utf8)
            #expect(text.contains("case .updateHearth: Link(destination: cpUpdateHearthLink)"), "\(path)")
        }
        let app = try String(contentsOf: Self.root.appendingPathComponent("Hearth/HearthApp.swift"), encoding: .utf8)
        #expect(app.contains("if cpIsUpdateHearthLink(url) {"))
        #expect(app.contains("openFirst(hearthUpdateTargets(hearthUpdateSource("))
    }
}
