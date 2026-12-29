import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore

/// What a portal or account reply did to the session cookie, in fixed words for the call's journal
/// line: `session cookie: changed (portal)`. Never the cookie, its length or a hash of it.
///
/// It only looks at the request and the reply it is given: it makes no call, keeps nothing and
/// cannot fail, so a call is the same with and without it.
enum SessionCookieNote {
    /// The two hosts it is noted for; the map, the driver API and the web services are not.
    private static let hosts: [String: CpHost] = {
        let pairs = [(CpClient.PORTAL, CpHost.portal), (CpClient.ACCOUNT, .account)].compactMap { base, kind in
            URL(string: base)?.host.map { ($0, kind) }
        }
        return Dictionary(pairs, uniquingKeysWith: { first, _ in first })
    }()

    /// Nil: another host, the password sign-in, or a call that sent no session to compare with.
    static func text(request: URLRequest, response: HTTPURLResponse) -> String? {
        guard let host = request.url?.host?.lowercased(), let kind = hosts[host],
              CpCallKind.name(of: request) != "login",
              let sent = request.value(forHTTPHeaderField: "cp-session-token"), !sent.isEmpty else { return nil }
        return "session cookie: \(word(sent: sent, set: CpCookieJar.lastSet(CpCookieJar.sessionCookie, by: response))) "
            + "(\(kind.rawValue))"
    }

    /// - changed: the reply set another value than the one sent; same: it set that value again.
    /// - cleared: it set an empty value, which is what makes the brain drop the cookie.
    /// - none: it did not set the cookie.
    private static func word(sent: String, set: String?) -> String {
        guard let set else { return "none" }
        if set.isEmpty { return "cleared" }
        return set == sent ? "same" : "changed"
    }
}
