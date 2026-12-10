import Testing
@testable import HearthKit

/// The ChargePoint widget page in brain mode (QA, TestFlight 68): with Hearth Brain running
/// ChargePoint and no phone sign-in, the page drew the made-up sample under "Preview" and asked
/// "Sign in to ChargePoint to get started". It now shows the brain's card and the Hearth Brain
/// page, and never a phone sign-in.
@Suite struct CpWidgetPageSourceTests {
    /// Every health a set-up page can have (`.setup` is only ever a page that is not set up).
    private static let healths = WidgetHealth.allCases.filter { $0 != .setup }

    @Test func inBrainModeThePageIsSetUpWithoutAPhoneSignIn() {
        let page = CpWidgetPageSource(brainMode: true, phoneSignedIn: false)
        #expect(page.isSetUp, "the preview loads the brain's card, not the sample")
        #expect(page.showsBrainPageLink)
        #expect(page.accountTitle == "ChargePoint")
        #expect(page.accountSubtitle(site: "MG1") == "MG1 · runs on Hearth Brain")
        #expect(page.accountSubtitle(site: nil) == "Runs on Hearth Brain")
    }

    @Test func inBrainModeNoLineAsksForAPhoneSignIn() {
        for phoneSignedIn in [false, true] {
            let page = CpWidgetPageSource(brainMode: true, phoneSignedIn: phoneSignedIn)
            let lines = Self.healths.map { page.status(health: $0, fresh: "1 min ago", placed: true) }
                + [page.setupInstructions, page.accountTitle, page.accountSubtitle(site: "MG1")]
            for line in lines {
                #expect(!line.contains("Sign in to ChargePoint"), "\(line)")
                #expect(!line.hasPrefix("Example"), "\(line)")
            }
        }
    }

    @Test func aBrainSignedOutOfChargePointPointsToTheHearthBrainPage() {
        let page = CpWidgetPageSource(brainMode: true, phoneSignedIn: false)
        #expect(page.status(health: .needsSignIn, fresh: nil, placed: true) == CpBrainText.brainSignedOut)
        #expect(page.status(health: .error, fresh: nil, placed: true)
            == "Couldn't update · check Hearth Brain connection")
        #expect(page.status(health: .ok, fresh: "1 min ago", placed: true) == "On your home screen · updated 1 min ago")
    }

    @Test func onlyASignedOutBrainCardNeedsASignIn() {
        let brain = CpWidgetPageSource(brainMode: true, phoneSignedIn: false)
        #expect(brain.needsSignIn(account: "Signed out"))
        #expect(!brain.needsSignIn(account: "Account unknown"), "a brain card may carry no account name")
        #expect(!brain.needsSignIn(account: "Hearth Brain"))
        let phone = CpWidgetPageSource(brainMode: false, phoneSignedIn: true)
        #expect(phone.needsSignIn(account: "Signed out"))
        #expect(phone.needsSignIn(account: "Account unknown"))
        #expect(!phone.needsSignIn(account: "driver"))
    }

    @Test func outsideBrainModeThePhonePageIsUnchanged() {
        let signedOut = CpWidgetPageSource(brainMode: false, phoneSignedIn: false)
        #expect(!signedOut.isSetUp)
        #expect(!signedOut.showsBrainPageLink)
        #expect(signedOut.setupInstructions == "Sign in to ChargePoint to get started.")
        #expect(signedOut.status(health: .setup, fresh: nil, placed: true) == "Example · yours appears after setup")

        let signedIn = CpWidgetPageSource(brainMode: false, phoneSignedIn: true)
        #expect(signedIn.isSetUp)
        #expect(signedIn.accountTitle == "ChargePoint account")
        #expect(signedIn.accountSubtitle(site: "MG1") == "MG1 · waitlist & alerts")
        #expect(signedIn.status(health: .needsSignIn, fresh: nil, placed: true) == "Sign in to ChargePoint to update")
    }
}
