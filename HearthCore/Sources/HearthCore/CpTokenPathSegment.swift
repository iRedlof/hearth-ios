import Foundation

/// The longest offer token put in a request path. ChargePoint's tokens are far shorter; the bound
/// only keeps a malformed reply from building an unreasonable URL.
public let cpTokenMaxLength = 4096

/// An offer token as one URL path segment, sent as ChargePoint gave it, as Android sends it
/// (`PORTAL + "community/get_notification_detail/" + token`, OkHttp keeping its escapes). The one
/// rule for both the iPhone (`cpOwnedRequest`: the snooze count read, Still here and Done) and
/// the brain (`CpActionCall`, `CpRead.snoozeDetail`).
///
/// ChargePoint's `user_status` gives the token already percent-encoded (`%2B`, `%3D`), so an
/// escape (`%` and two hex digits) stays as it is, and so does every other character a path
/// segment may hold (RFC 3986 `pchar`, so a raw `+` too). Anything else (`/`, `?`, `#`, a space,
/// a lone `%`, a non-ASCII letter as UTF-8) is percent-encoded once, so the token stays one
/// segment. Nil when the token is empty or longer than `cpTokenMaxLength`: nothing is then sent.
///
/// Incident 2026-12-09: encoding the whole token again (`%2B` to `%252B`; brain 0.2.10, and the
/// iPhone's earlier `cpPathComponent`) named no offer. ChargePoint answered 200 with no
/// `remainingSnoozeCount`, so the snoozes left were unknown and the hold's snooze was refused.
/// (The Python daemon fixed the same double encoding on 2026-04-25.)
public func cpTokenPathSegment(_ token: String) -> String? {
    let scalars = Array(token.unicodeScalars)
    guard (1...cpTokenMaxLength).contains(scalars.count) else { return nil }
    var segment = ""
    for (index, scalar) in scalars.enumerated() {
        if cpSegmentCharacters.contains(scalar) || (scalar == "%" && cpIsEscape(scalars, at: index)) {
            segment.unicodeScalars.append(scalar)
        } else {
            segment += String(scalar).addingPercentEncoding(withAllowedCharacters: cpSegmentCharacters) ?? ""
        }
    }
    return segment
}

/// What a path segment holds as it is (RFC 3986 `pchar` without `%`): unreserved, sub-delims,
/// `:` and `@`.
private let cpSegmentCharacters = CharacterSet(
    charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~!$&'()*+,;=:@")

/// Whether the `%` at `index` begins an escape: two hex digits follow.
private func cpIsEscape(_ scalars: [Unicode.Scalar], at index: Int) -> Bool {
    guard index + 2 < scalars.count else { return false }
    return scalars[(index + 1)...(index + 2)].allSatisfy { $0.properties.isASCIIHexDigit }
}
