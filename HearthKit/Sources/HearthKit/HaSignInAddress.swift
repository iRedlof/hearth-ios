import Foundation

/// What the Connect screen can do with the typed (or found) address.
public enum HaSignInAddress: Equatable, Sendable {
    /// Nothing typed yet.
    case empty
    /// An https address to open the sign-in page at, without a trailing slash.
    case ready(String)
    /// An http address: Hearth signs in over https only (`HaSignInText.homeWifiOnly`).
    case homeWifiOnly
    /// Not a web address.
    case invalid
}

/// The address as sign-in uses it. A bare host ("home.example.com") gets https:// put in front,
/// so nobody has to type the scheme; http:// is refused (the password would cross the Wi-Fi
/// unprotected, and every widget read is https only).
public func haSignInAddress(_ typed: String) -> HaSignInAddress {
    let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return .empty }
    let lower = trimmed.lowercased()
    if lower.hasPrefix("http://") { return .homeWifiOnly }
    var rest = trimmed
    if lower.hasPrefix("https://") {
        rest = String(trimmed.dropFirst("https://".count))
    } else if trimmed.contains("://") {
        return .invalid
    }
    rest = rest.trimmedTrailingSlash
    let text = "https://" + rest
    guard !rest.isEmpty, !rest.contains(where: \.isWhitespace),
          let host = URL(string: text)?.host, !host.isEmpty else { return .invalid }
    return .ready(text)
}

/// The Connect screen's words: plain, no app or token jargon.
public enum HaSignInText {
    public static let title = "Connect to Home Assistant"
    public static let body = "Sign in with your Home Assistant account."
    public static let fieldLabel = "ADDRESS"
    public static let placeholder = "home.example.com"
    public static let signIn = "Sign in"
    public static let opening = "Opening…"
    public static let openingDetail = "Opening your Home Assistant sign-in…"
    public static let signedIn = "Signed in."
    public static let homeWifiOnly = "That's a home Wi-Fi (http) address. Hearth signs in over https only, so your "
        + "password is never sent unprotected. Type your Home Assistant's https address: Home Assistant shows it "
        + "under Settings → System → Network."
    public static let invalid = "That doesn't look like a web address. It looks like home.example.com."
    public static let cancelled = "Sign-in cancelled. Tap Sign in to try again."
    public static let unreachable = "Couldn't open Home Assistant's sign-in page. Check the address, and that this phone is online."
    public static let unfinished = "Home Assistant didn't finish signing you in. Try again."
}

/// What the Connect screen says when finishing the sign-in failed: never a status code.
public func haSignInFailureText(_ error: Error) -> String {
    error is URLError ? HaSignInText.unreachable : HaSignInText.unfinished
}
