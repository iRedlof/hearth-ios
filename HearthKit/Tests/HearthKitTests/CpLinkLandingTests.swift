import Foundation
import Testing
@testable import HearthKit

/// QA-101 (F-104: a label lands where it says): the ChargePoint card's Hearth links.
@Suite("ChargePoint card links land where they say (QA-101)")
struct CpLinkLandingTests {
    /// DL-BRAIN: with an address, the brain page; with none, where the address is set.
    @Test func openHearthBrainOpensThePageOrWhereTheAddressIsSet() {
        let page = cpBrainPageLanding(baseUrl: "https://home.example.com", homeShown: true)
        #expect(page == .open(URL(string: "https://home.example.com/dashboard/brain")!))
        #expect(cpBrainPageLanding(baseUrl: nil, homeShown: true) == .homeAssistantPage)
        #expect(cpBrainPageLanding(baseUrl: "", homeShown: true) == .homeAssistantPage)
        #expect(cpBrainPageLanding(baseUrl: "not a url", homeShown: true) == .homeAssistantPage)
        #expect(cpBrainPageLanding(baseUrl: nil, homeShown: false) == .stay, "the sign-in is already on screen")
    }

    /// DL-HOME: the sign-in card's key, the sign-in; the not-linked card's, the ChargePoint page.
    @Test func openHearthLandsOnTheSignInOrTheChargePointPage() {
        #expect(cpHearthHomeLanding(homeShown: true, ha: .connected, signInRefused: false) == .chargePointPage)
        #expect(cpHearthHomeLanding(homeShown: true, ha: .needsSignIn, signInRefused: false) == .homeAssistantPage)
        #expect(cpHearthHomeLanding(homeShown: true, ha: .notSetUp, signInRefused: false) == .homeAssistantPage)
        #expect(cpHearthHomeLanding(homeShown: true, ha: nil, signInRefused: false) == .homeAssistantPage)
        #expect(cpHearthHomeLanding(homeShown: false, ha: .connected, signInRefused: false) == .stay)
        #expect(cpIsHearthHomeLink(URL(string: "hearth://home")!))
        #expect(!cpIsHearthHomeLink(URL(string: "hearth://home/x")!))
        #expect(!cpIsHearthHomeLink(cpBrainPageLink))
    }

    /// Home Assistant refused the saved login: the refresh token is still stored, so the connection
    /// reads "connected", and the sign-in card's key must still open the sign-in.
    @Test func openHearthOpensTheSignInWhenHomeAssistantRefusedTheSavedLogin() {
        let config = HaConfig(baseUrl: "https://home.example.com", token: "", entityId: "", refreshToken: "made-up-refresh")
        #expect(haConnectionStatus(config) == .connected, "the stored token alone hides the refusal")
        #expect(cpHearthHomeLanding(homeShown: true, ha: haConnectionStatus(config), signInRefused: true)
                == .homeAssistantSignIn)
        #expect(cpHearthHomeLanding(homeShown: false, ha: .connected, signInRefused: true) == .stay,
                "the sign-in is already on screen")
    }

    /// Both cards whose key is "Open Hearth" link to `hearth://home`.
    @Test func theOpenHearthCardsUseTheHomeLink() {
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        for card in [CpBrainNotice.notLinked(from: nil, checkedAt: at), CpBrainNotice.haSignIn(from: nil, checkedAt: at)] {
            #expect(cpPrimaryKeyRoute(card, origin: "", brainMode: true) == .openHearth)
        }
    }

    /// DL-CONFIRM: a refused or failed send says why; done, still running and the phone's own path
    /// say nothing here (the card shows them).
    @Test func theLegacyConfirmSheetSaysWhyASendFailed() {
        #expect(cpConfirmSheetFailureLine(.failed(CpBrainCommandText.offerChanged)) == CpBrainCommandText.offerChanged)
        #expect(cpConfirmSheetFailureLine(.done) == nil)
        #expect(cpConfirmSheetFailureLine(.stillRunning) == nil)
        #expect(cpConfirmSheetFailureLine(nil) == nil)
    }

    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    /// The app routes the links through the rules and keeps the legacy sheet's result.
    @Test func theAppIsWiredToTheRules() throws {
        let app = try String(contentsOf: Self.root.appendingPathComponent("Hearth/HearthApp.swift"), encoding: .utf8)
        #expect(app.contains("land(cpBrainPageLanding(baseUrl:"))
        #expect(app.contains("if cpIsHearthHomeLink(url) {"))
        #expect(app.contains("land(cpHearthHomeLanding(homeShown:"))
        #expect(app.contains("signInRefused: CpBrainModeCache.status()?.verdict.haSignInNeeded == true"))
        let signIn = try #require(app.range(of: "case .homeAssistantSignIn:"))
        #expect(app[signIn.upperBound...].prefix(200).contains("presentedSheet = .reconnect(UUID(), returningTo: nil)"))
        #expect(app.contains("let result = await CpCardSource.send(step, origin: request.origin, via: .widget)"))
        #expect(app.contains("cpConfirmSheetFailureLine(result)"))
        #expect(!app.contains("Task { await CpCardSource.send(step, origin: request.origin, via: .widget) }"))
    }
}
