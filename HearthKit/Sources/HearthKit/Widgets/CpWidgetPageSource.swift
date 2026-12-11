import Foundation

/// The ChargePoint widget page's words (QA, TestFlight 68). While Hearth Brain runs ChargePoint
/// the phone has no ChargePoint sign-in of its own, so the page drew the made-up sample under
/// "Preview" and asked "Sign in to ChargePoint to get started". In brain mode the page is set up:
/// its preview loads the brain's card, its Uses group leads to the Hearth Brain page, and no line
/// asks for a phone sign-in. Outside brain mode every line is as before.
public struct CpWidgetPageSource: Equatable, Sendable {
    public let brainMode: Bool
    public let phoneSignedIn: Bool

    public init(brainMode: Bool, phoneSignedIn: Bool) {
        self.brainMode = brainMode
        self.phoneSignedIn = phoneSignedIn
    }

    public var isSetUp: Bool { brainMode || phoneSignedIn }
    public var showsBrainPageLink: Bool { brainMode }

    /// The Uses row that opens Hearth's ChargePoint page.
    public var accountTitle: String { brainMode ? "ChargePoint" : "ChargePoint account" }
    public func accountSubtitle(site: String?) -> String {
        let parts = [site?.trimmingCharacters(in: .whitespaces)].compactMap { $0 }.filter { !$0.isEmpty }
        guard brainMode else { return (parts + ["waitlist & alerts"]).joined(separator: " · ") }
        return parts.isEmpty ? "Runs on Hearth Brain" : (parts + ["runs on Hearth Brain"]).joined(separator: " · ")
    }

    public var setupInstructions: String {
        brainMode ? "Hearth Brain runs ChargePoint. Set it up on the Hearth Brain page."
            : "Sign in to ChargePoint to get started."
    }

    /// Whether the card's account asks for a sign-in. A brain card may carry no account name
    /// ("Account unknown") while signed in, so only "Signed out" counts there.
    public func needsSignIn(account: String) -> Bool {
        account == "Signed out" || (!brainMode && account == "Account unknown")
    }

    /// The status line. A brain signed out of ChargePoint is fixed on the Hearth Brain page.
    public func status(health: WidgetHealth, fresh: String?, placed: Bool?) -> String {
        if brainMode, health == .needsSignIn { return CpBrainText.brainSignedOut }
        return widgetPageStatus(health: health, fresh: fresh, isSetUp: isSetUp,
                                service: brainMode ? "Hearth Brain" : "ChargePoint", placed: placed)
    }
}
