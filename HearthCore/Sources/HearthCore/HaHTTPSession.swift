import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The URL session Home Assistant's REST calls and token renewals go through (`HaClient`, `HaAuth`).
///
/// In an app extension (the widgets): one ephemeral session with no URL cache, so no reply is
/// kept in memory or written to a `Cache.db` (Home Assistant's replies and token answers stay out
/// of the App Group's caches, and the extension, killed at about 30 MB, holds no cache). The app
/// keeps `URLSession.shared`, which its DEBUG demo house answers (`DemoHouseURLProtocol`).
public enum HaHTTPSession {
    /// The session for this process, made once.
    public static let current: URLSession = session(inAppExtension: isAppExtension(Bundle.main.bundleURL))

    /// True for an app extension's bundle (`….appex`).
    static func isAppExtension(_ bundleURL: URL) -> Bool { bundleURL.pathExtension == "appex" }

    static func session(inAppExtension: Bool) -> URLSession {
        inAppExtension ? URLSession(configuration: uncachedConfiguration()) : .shared
    }

    /// Ephemeral (no persistent cookies, credentials or cache), with no URL cache at all and every
    /// request sent to the server.
    static func uncachedConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return configuration
    }
}
