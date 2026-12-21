import Foundation

/// Where this copy of Hearth gets its updates, so the Home footer only offers what it can do.
/// (Android checks its own server; Hearth on iPhone is updated by TestFlight.)
public enum HearthUpdateSource: Equatable, Sendable {
    /// Installed from TestFlight: the footer opens TestFlight, where a newer build shows.
    case testFlight
    /// Built and installed from a Mac (Hearth isn't on the App Store): the Home footer offers no
    /// check; "Update Hearth" offers Hearth's TestFlight link (`hearthUpdateTargets`).
    case none

    /// Opens TestFlight on this app's page.
    public var url: URL? {
        switch self {
        case .testFlight: return URL(string: "itms-beta://")
        case .none: return nil
        }
    }
}

/// Hearth's public TestFlight link: where Hearth is installed and updated (it isn't on the App
/// Store). It opens TestFlight on Hearth's page, or TestFlight's own App Store page to get it.
public let hearthTestFlightInvite = URL(string: "https://testflight.apple.com/join/z9buRMPv")!

/// Where "Update Hearth" goes, in order (QA-105, F-105 Q10): a TestFlight build opens TestFlight
/// itself; any other build (one installed from a Mac) gets Hearth's TestFlight link, never the App
/// Store's front page (Hearth has no App Store listing to land on).
///
/// (`AppTransaction.environment` would tell TestFlight apart too, but it is async and only on
/// iOS 16+; the receipt check is the Home footer's, so both agree.)
public func hearthUpdateTargets(_ source: HearthUpdateSource) -> [URL] {
    [source.url, hearthTestFlightInvite].compactMap { $0 }
}

/// TestFlight builds have a sandbox receipt and no embedded provisioning profile; a build
/// installed from a Mac has both; any other receipt reads as not TestFlight.
public func hearthUpdateSource(receiptName: String?, hasEmbeddedProfile: Bool) -> HearthUpdateSource {
    receiptName == "sandboxReceipt" && !hasEmbeddedProfile ? .testFlight : .none
}
