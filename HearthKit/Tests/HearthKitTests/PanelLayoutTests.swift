import Foundation
import Testing
@testable import HearthKit

/// The anatomy all nine cards share: one body inset, one section gap, one key, and one way back
/// into the app when only the person can put a card right.
@Suite("Every card: shared anatomy")
struct PanelLayoutTests {
    @Test("A header, a prompt well and a key fit the smallest medium card")
    func promptFitsSmallestCard() {
        let smallest = homeScreenWidgetSize(screenWidth: 320).height
        let fixed = PanelLayout.bodyTopPadding + PanelLayout.bodyBottomPadding
            + PanelLayout.reloadButtonSize + PanelLayout.keyHeight
        #expect(smallest - fixed >= 2 * PanelLayout.sectionGap + PanelLayout.keyHeight)
    }

    @Test("The compact card is the 155pt one, not the 170pt one")
    func compactHeight() {
        #expect(155 < PanelLayout.compactHeight)
        #expect(170 >= PanelLayout.compactHeight)
    }

    @Test("The reload button sits inside a key's height")
    func reloadButton() {
        #expect(PanelLayout.reloadButtonSize < PanelLayout.keyHeight)
    }

    @Test("Sign in again comes first, then Connect when nothing is set up, else Settings")
    func recoveryAction() {
        #expect(panelRecoveryAction(setup: true, needsSignIn: false) == .connect)
        #expect(panelRecoveryAction(setup: false, needsSignIn: false) == .openSettings)
        #expect(panelRecoveryAction(setup: false, needsSignIn: true) == .signIn)
        #expect(panelRecoveryAction(setup: true, needsSignIn: true) == .signIn)
        #expect(panelRecoveryAction(setup: false, needsSignIn: true).reconnect)
        #expect(!panelRecoveryAction(setup: true, needsSignIn: false).reconnect)
    }

    @Test("The car needs setting up only when nothing is connected, not when a refresh failed")
    func carNeedsSetup() {
        #expect(CarFetchResult(cache: nil, setup: true).snapshot().needsSetup)
        #expect(!CarFetchResult(cache: nil, error: "Can't reach Home Assistant").snapshot().needsSetup)
        #expect(!CarFetchResult(cache: nil, error: "Signed out: sign in again").snapshot().needsSetup)
        #expect(!CarFetchResult(cache: nil, error: "Check the entity in Settings").snapshot().needsSetup)
        #expect(!CarSnapshot.sample.needsSetup)
    }
}
