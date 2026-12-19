import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore

/// The ChargePoint account the brain signs in with. Both fields are secrets: every textual form
/// (`description`, `debugDescription`, `dump`, string interpolation) prints `CpCredentials(redacted)`.
public struct CpCredentials: Sendable {
    public let email: String
    public let password: String

    public init(email: String, password: String) {
        self.email = email
        self.password = password
    }
}

extension CpCredentials: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "CpCredentials(redacted)" }
    public var debugDescription: String { "CpCredentials(redacted)" }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

/// The outcome of one password sign-in.
/// - `signedIn`: the reply's `sessionId`, `user.userId` and the kept cookies (`CpCookieJar`).
/// - `rejected`: the login call answered 4xx: the credentials are refused, so stop retrying.
/// - `blocked`: a 403 whose body names DataDome or its captcha host (a bot-check page instead of a
///   sign-in). Headers and cookies alone never make a login 403 `blocked`.
/// - `failed`: no usable answer (network error, 5xx, redirect, unreadable reply). Retry later.
/// The session and cookie values never appear in `description`, `debugDescription` or `dump`.
public enum CpSignInResult: Sendable, Equatable {
    case signedIn(session: String, userId: Int64, cookies: [String: String])
    case rejected(httpCode: Int)
    case blocked
    case failed(reason: String)
}

extension CpSignInResult: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        switch self {
        case .signedIn(_, let userId, let cookies):
            "signedIn(session: redacted, userId: \(userId), cookies: \(cookies.keys.sorted()))"
        case .rejected(let httpCode): "rejected(httpCode: \(httpCode))"
        case .blocked: "blocked"
        case .failed(let reason): "failed(reason: \(reason))"
        }
    }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["result": description], displayStyle: .enum) }
}

/// Fixed values of the ChargePoint iOS app's password sign-in (plan "Global Constraints").
public enum CpSignIn {
    public static let loginURL = URL(string: "https://account.chargepoint.com/account/v2/driver/profile/account/login")!
    public static let userAgent = "com.coulomb.ChargePoint/6.20.0 CFNetwork/1568.100.1 Darwin/24.0.0"
    static let timeout: TimeInterval = 20
}

/// Sign in to ChargePoint with the account password, exactly once: nothing is retried or re-sent
/// here (retry policy belongs to the sign-in machine). A redirect is never followed: a 3xx reply,
/// or a reply from any URL other than the login URL, is `.failed`, since following it would carry
/// the password elsewhere. Use `cpNoRedirectTransport` (or a fake) as the transport.
///
/// `jar`, when given, contributes only its `datadome` cookie (the bot-check clearance) to the
/// request; session cookies are never sent with the password. `.signedIn(cookies:)` holds the kept
/// cookies of this reply only: absorb the reply into the caller's jar to keep earlier ones.
/// 408 and 429 are `.failed` ("timed out" / "rate limited"), so the retry ladder handles them;
/// every other 4xx (wrong password, locked account) is `.rejected`.
public func cpPasswordSignIn(_ c: CpCredentials, udid: String, transport: CpClient.Transport,
                             jar: CpCookieJar? = nil) async -> CpSignInResult {
    await cpPasswordSignIn(c, udid: udid, loginURL: CpSignIn.loginURL, transport: transport, jar: jar)
}

/// `loginURL` is overridable only so tests can point the real transport at a loopback server.
func cpPasswordSignIn(_ c: CpCredentials, udid: String, loginURL: URL,
                      transport: CpClient.Transport, jar: CpCookieJar? = nil) async -> CpSignInResult {
    let request: URLRequest
    do {
        request = try cpSignInRequest(c, udid: udid, loginURL: loginURL, dataDome: jar?.cookies["datadome"])
    } catch {
        return .failed(reason: "could not encode the sign-in request")
    }
    let data: Data
    let response: HTTPURLResponse
    do {
        (data, response) = try await transport(request)
    } catch {
        return .failed(reason: cpNetworkReason(error))
    }
    return cpSignInResult(data: data, response: response, loginURL: loginURL)
}

/// `dataDome` is the kept DataDome clearance cookie, the only cookie a password sign-in sends.
func cpSignInRequest(_ c: CpCredentials, udid: String, loginURL: URL, dataDome: String?) throws -> URLRequest {
    var request = URLRequest(url: loginURL)
    request.httpMethod = "POST"
    request.timeoutInterval = CpSignIn.timeout
    request.httpShouldHandleCookies = false
    request.setValue(CpSignIn.userAgent, forHTTPHeaderField: "User-Agent")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    if let dataDome, cpIsCookieValue(dataDome) { request.setValue("datadome=\(dataDome)", forHTTPHeaderField: "Cookie") }
    request.httpBody = try JSONEncoder().encode(SignInBody(deviceData: .init(udid: udid), username: c.email,
                                                           password: c.password))
    return request
}

private func cpSignInResult(data: Data, response: HTTPURLResponse, loginURL: URL) -> CpSignInResult {
    if let replied = response.url, replied != loginURL {
        return .failed(reason: "sign-in reply came from another address; refused")
    }
    let status = response.statusCode
    switch status {
    case 200..<300:
        var jar = CpCookieJar()
        jar.absorb(response)
        guard let (session, userId) = cpSignInSession(data) else {
            return .failed(reason: "sign-in reply had no session or user")
        }
        return .signedIn(session: session, userId: userId, cookies: jar.cookies)
    case 300..<400:
        return .failed(reason: "ChargePoint redirected the sign-in (HTTP \(status)); not followed")
    case 403 where cpBodyNamesDataDome(data):
        return .blocked
    case 408:
        return .failed(reason: "timed out")
    case 429:
        return .failed(reason: "rate limited")
    case 400..<500:
        return .rejected(httpCode: status)
    default:
        return .failed(reason: "ChargePoint replied \(status)")
    }
}

/// RFC 6265 `cookie-value` without quotes: one or more cookie-octets (printable ASCII except space,
/// `"`, `,`, `;` and `\`). Anything else (empty, CR/LF, separators) is not sent, so a stored value
/// can never inject a second cookie or header.
func cpIsCookieValue(_ value: String) -> Bool {
    !value.isEmpty && value.unicodeScalars.allSatisfy { scalar in
        (0x21...0x7E).contains(scalar.value) && !"\",;\\".unicodeScalars.contains(scalar)
    }
}

/// Whether a LOGIN 403 is DataDome's bot check rather than a refusal of the credentials: only the
/// body decides (it names DataDome or its captcha host). ChargePoint sends `X-DataDome` and sets the
/// `datadome` cookie on ordinary replies too, so those would turn a wrong-password 403 into a
/// "block" the ladder retries forever (final review CRITICAL 1).
func cpBodyNamesDataDome(_ data: Data) -> Bool {
    let body = String(decoding: data, as: UTF8.self).lowercased()
    return body.contains("datadome") || body.contains("captcha-delivery.com")
}

/// Whether a 2xx body IS DataDome's challenge (QA-60 review), the one strict matcher the gate, the
/// charging detail and the public map share. A 2xx is a challenge only when:
/// - it parses as a JSON object whose top-level `url` is on a captcha-delivery.com host (the JSON
///   challenge), and has none of ChargePoint's payload keys (`cpPayloadKeys`); or
/// - it is not JSON and carries the captcha-delivery.com script or iframe.
/// A body that merely names DataDome (a station called "DataDome Plaza") never is: a 2xx tripping
/// the gate holds every account for 10 min or more.
func cpBodyIsDataDomeChallenge(_ data: Data) -> Bool {
    // `try?`: a body that is not JSON is checked for the page's script or iframe below.
    if let parsed = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
        guard let root = parsed as? [String: Any], cpPayloadKeys.isDisjoint(with: root.keys),
              let url = root["url"] as? String, let host = URL(string: url)?.host?.lowercased() else { return false }
        return host == "captcha-delivery.com" || host.hasSuffix(".captcha-delivery.com")
    }
    let page = String(decoding: data, as: UTF8.self)
    return page.range(of: cpChallengeTag, options: [.regularExpression, .caseInsensitive]) != nil
}

/// The top-level keys of the ChargePoint replies the brain reads: a body with any of them is a
/// payload, never a challenge.
let cpPayloadKeys: Set<String> = ["charging_status", "user_status", "station_list", "map_data", "user",
                                  "positionInline", "inline", "waitlist", "station"]

/// DataDome's page: a script or iframe whose `src` is on a captcha-delivery.com host.
let cpChallengeTag = #"<(script|iframe)\b[^>]*\bsrc\s*=\s*["']?(https?:)?//([a-z0-9-]+\.)*captcha-delivery\.com[/"'\s>]"#

/// Whether a READ 403 is DataDome's bot check: the body names DataDome or its captcha host, or the
/// reply carries an `X-DataDome` header or sets the `datadome` cookie. A read 403 never touches the
/// password, so the wider rule is safe there; the login call uses `cpBodyNamesDataDome` only.
func cpIsDataDomeBlock(data: Data, response: HTTPURLResponse) -> Bool {
    if cpBodyNamesDataDome(data) { return true }
    let headerNames = response.allHeaderFields.keys.compactMap { ($0 as? String)?.lowercased() }
    if headerNames.contains("x-datadome") { return true }
    var jar = CpCookieJar()
    jar.absorb(response)
    return jar.cookies["datadome"] != nil
}

/// `sessionId` and `user.userId` from a sign-in reply; nil unless both are present and non-empty.
private func cpSignInSession(_ data: Data) -> (String, Int64)? {
    guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let session = object["sessionId"] as? String, !session.isEmpty,
          let user = object["user"] as? [String: Any] else { return nil }
    // Linux JSONSerialization yields Swift numbers, Darwin yields NSNumber: accept either, or a string.
    let userId: Int64? = switch user["userId"] {
    case let value as Int64: value
    case let value as Int: Int64(value)
    case let value as Double where value == value.rounded() && abs(value) < 9e15: Int64(value)
    case let value as NSNumber: value.int64Value
    case let value as String: Int64(value)
    default: nil
    }
    guard let userId, userId != 0 else { return nil }
    return (session, userId)
}

/// A short, secret-free reason for a transport error (the request URL and body are never included).
private func cpNetworkReason(_ error: Error) -> String {
    if error as? CpNoRedirectTransportError == .replyTooLarge { return "sign-in reply too large" }
    if let urlError = error as? URLError { return "ChargePoint unreachable (URLError \(urlError.code.rawValue))" }
    return "ChargePoint unreachable (\(type(of: error)))"
}

private struct SignInBody: Encodable {
    struct DeviceData: Encodable {
        let appId = "com.coulomb.ChargePoint"
        let manufacturer = "Apple"
        let model = "iPhone"
        let notificationId = ""
        let notificationIdType = ""
        let type = "IOS"
        let udid: String
        let version = "6.20.0"
    }
    let deviceData: DeviceData
    let username: String
    let password: String
}
