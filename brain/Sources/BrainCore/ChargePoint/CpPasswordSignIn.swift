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
/// - `blocked`: a 403 whose body names DataDome (a bot-check page instead of a sign-in).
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
public func cpPasswordSignIn(_ c: CpCredentials, udid: String, transport: CpClient.Transport) async -> CpSignInResult {
    await cpPasswordSignIn(c, udid: udid, loginURL: CpSignIn.loginURL, transport: transport)
}

/// `loginURL` is overridable only so tests can point the real transport at a loopback server.
func cpPasswordSignIn(_ c: CpCredentials, udid: String, loginURL: URL,
                      transport: CpClient.Transport) async -> CpSignInResult {
    let request: URLRequest
    do {
        request = try cpSignInRequest(c, udid: udid, loginURL: loginURL)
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
    return cpSignInResult(status: response.statusCode, data: data, response: response, loginURL: loginURL)
}

func cpSignInRequest(_ c: CpCredentials, udid: String, loginURL: URL) throws -> URLRequest {
    var request = URLRequest(url: loginURL)
    request.httpMethod = "POST"
    request.timeoutInterval = CpSignIn.timeout
    request.httpShouldHandleCookies = false
    request.setValue(CpSignIn.userAgent, forHTTPHeaderField: "User-Agent")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.httpBody = try JSONEncoder().encode(SignInBody(deviceData: .init(udid: udid), username: c.email,
                                                           password: c.password))
    return request
}

private func cpSignInResult(status: Int, data: Data, response: HTTPURLResponse, loginURL: URL) -> CpSignInResult {
    if let replied = response.url, replied != loginURL {
        return .failed(reason: "sign-in reply came from another address; refused")
    }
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
    case 403 where String(decoding: data, as: UTF8.self).lowercased().contains("datadome"):
        return .blocked
    case 400..<500:
        return .rejected(httpCode: status)
    default:
        return .failed(reason: "ChargePoint replied \(status)")
    }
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
