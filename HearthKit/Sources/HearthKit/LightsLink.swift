import Foundation

/// The link "Lights ›" on the Lights widget opens: the app's All lights screen.
public enum LightsLink {
    public static let url = URL(string: "hearth://lights")!

    /// Exactly `hearth://lights` (scheme and host in any case, no path, query or fragment).
    public static func matches(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "hearth" && url.host?.lowercased() == "lights"
            && url.path.isEmpty && url.query == nil && url.fragment == nil
    }
}
