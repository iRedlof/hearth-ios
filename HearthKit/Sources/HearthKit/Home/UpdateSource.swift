import Foundation

/// Where this copy of Hearth gets its updates, so the Home footer only offers what it can do.
/// (Android checks its own server; an iPhone app is updated by TestFlight or the App Store.)
public enum HearthUpdateSource: Equatable, Sendable {
    /// Installed from TestFlight: the footer opens TestFlight, where a newer build shows.
    case testFlight
    /// Built and installed from a Mac, or from the App Store: nothing to check from inside the app.
    case none

    /// Opens TestFlight on this app's page.
    public var url: URL? {
        switch self {
        case .testFlight: return URL(string: "itms-beta://")
        case .none: return nil
        }
    }
}

/// Where "Update Hearth" goes, in order (QA-105, F-105 Q10): TestFlight for a TestFlight build,
/// then the App Store, which also serves any other build.
public func hearthUpdateTargets(_ source: HearthUpdateSource) -> [URL] {
    let appStore = URL(string: "itms-apps://")!
    return [source.url, appStore].compactMap { $0 }
}

/// TestFlight builds have a sandbox receipt and no embedded provisioning profile; a build
/// installed from a Mac has both; an App Store build has an ordinary receipt.
public func hearthUpdateSource(receiptName: String?, hasEmbeddedProfile: Bool) -> HearthUpdateSource {
    receiptName == "sandboxReceipt" && !hasEmbeddedProfile ? .testFlight : .none
}
