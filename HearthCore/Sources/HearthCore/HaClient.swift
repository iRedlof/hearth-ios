import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct HaError: Error, Sendable, Equatable {
    public let message: String
    public let code: Int
    /// Optional host that produced the error, for diagnostics. Never a secret. Defaults to nil so
    /// existing Home Assistant call sites and equality comparisons are unaffected.
    public let host: String?
    public init(_ message: String, code: Int = 0, host: String? = nil) {
        self.message = message; self.code = code; self.host = host
    }
}

/// Short-lived access tokens cached in-memory by server and refresh token, renewed 60s before expiry.
/// Ported from Android `HaAuth`. An actor for Swift-6 concurrency safety (replaces the Kotlin Mutex).
public actor HaAuth {
    public static let shared = HaAuth()
    public static let redirect = "hearth://auth-callback"
    public static func clientId(_ baseUrl: String) -> String { baseUrl.trimmedTrailingSlash + "/dashboard/" }

    /// The Home Assistant browser sign-in URL (same params as the Android app). Open this in an
    /// `ASWebAuthenticationSession`; HA redirects to `redirect` with `?code=...&state=...`.
    public static func authorizeURL(_ baseUrl: String, state: String) -> URL? {
        var c = URLComponents(string: baseUrl.trimmedTrailingSlash + "/auth/authorize")
        c?.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientId(baseUrl)),
            URLQueryItem(name: "redirect_uri", value: redirect),
            URLQueryItem(name: "state", value: state),
        ]
        return c?.url
    }

    private let renewTokens: @Sendable (String, String) async throws -> HaTokens
    private let nowMilliseconds: @Sendable () -> Double
    private struct CacheKey: Equatable {
        let server: String
        let refresh: String
    }
    private var cached: (key: CacheKey, tokens: HaTokens)?
    private var forgetEpoch = UUID()
    private var latestRenewal: UUID?

    /// Internal seams keep cache and actor-reentry tests independent of transport and wall time.
    init(renew: @escaping @Sendable (String, String) async throws -> HaTokens = { base, refresh in
        try await HaAuth.renew(base, refresh)
    }, nowMilliseconds: @escaping @Sendable () -> Double = {
        Date().timeIntervalSince1970 * 1000
    }) {
        renewTokens = renew
        self.nowMilliseconds = nowMilliseconds
    }

    public func accessToken(_ config: HaConfig) async throws -> String {
        try Task.checkCancellation()
        let key = CacheKey(server: config.baseUrl.trimmedTrailingSlash, refresh: config.refreshToken)
        let nowMs = nowMilliseconds()
        if let c = cached, c.key == key, c.tokens.expiresAt - 60_000 > nowMs {
            return c.tokens.access
        }
        let epoch = forgetEpoch
        let renewal = UUID()
        latestRenewal = renewal
        let t = try await renewTokens(config.baseUrl, config.refreshToken)
        try Task.checkCancellation()
        guard epoch == forgetEpoch else { throw HaError("Configuration changed · Refresh to check") }
        // Actor reentry may have started a newer renewal. This caller still receives its own token.
        if latestRenewal == renewal { cached = (key, t) }
        return t.access
    }

    public func forget() {
        forgetEpoch = UUID()
        latestRenewal = nil
        cached = nil
    }

    public static func exchange(_ baseUrl: String, _ code: String) async throws -> HaTokens {
        try await token(baseUrl, ["grant_type": "authorization_code", "code": code, "client_id": clientId(baseUrl)])
    }
    public static func renew(_ baseUrl: String, _ refresh: String) async throws -> HaTokens {
        try await token(baseUrl, ["grant_type": "refresh_token", "refresh_token": refresh, "client_id": clientId(baseUrl)])
    }

    /// Internal seam: the renewal with its transport given.
    static func renew(_ baseUrl: String, _ refresh: String,
                      transport: @Sendable (URLRequest) async throws -> (Data, URLResponse)) async throws -> HaTokens {
        try await token(baseUrl, ["grant_type": "refresh_token", "refresh_token": refresh, "client_id": clientId(baseUrl)],
                        transport: transport)
    }

    private static func token(_ baseUrl: String, _ form: [String: String],
                              transport: @Sendable (URLRequest) async throws -> (Data, URLResponse) = {
                                  try await URLSession.shared.data(for: $0)
                              }) async throws -> HaTokens {
        guard let url = URL(string: baseUrl.trimmedTrailingSlash + "/auth/token") else { throw HaError("Bad URL") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 10
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = form.map { "\($0.key)=\($0.value.urlFormEncoded)" }.joined(separator: "&").data(using: .utf8)
        let (data, resp) = try await transport(req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw haTokenFailure(code: code, body: data) }
        let o = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any]) ?? [:]
        // A proxy's own page answered 200, say: not Home Assistant.
        guard let access = o["access_token"] as? String, !access.isEmpty else { throw haTokenFailure(code: code, body: data) }
        let expiresIn = (o["expires_in"] as? Double) ?? (o["expires_in"] as? Int).map(Double.init) ?? 1800
        let refreshTok = (o["refresh_token"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return HaTokens(access: access, expiresAt: Date().timeIntervalSince1970 * 1000 + expiresIn * 1000, refresh: refreshTok)
    }
}

public struct HaTokens: Sendable, Equatable {
    public let access: String
    public let expiresAt: Double   // milliseconds since epoch
    public let refresh: String?
}

/// Home Assistant REST client. Ported from Android `HaClient.kt`. The car widget uses only `template`.
public struct HaClient: Sendable {
    public let config: HaConfig
    private let tokenProvider: (@Sendable () async throws -> String)?
    private let auth: HaAuth
    private let transport: @Sendable (URLRequest) async throws -> (Data, URLResponse)
    public init(_ config: HaConfig) {
        self.config = config
        self.tokenProvider = nil
        self.auth = .shared
        self.transport = { try await URLSession.shared.data(for: $0) }
    }
    /// Internal transport seam verifies the actual service dispatch boundary without real accounts.
    init(_ config: HaConfig, tokenProvider: @escaping @Sendable () async throws -> String,
         transport: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse)) {
        self.config = config; self.tokenProvider = tokenProvider; self.auth = .shared; self.transport = transport
    }
    /// Internal seam for the real renewal path: bearer renewal and the 401 `forget()` use `auth`.
    init(_ config: HaConfig, auth: HaAuth,
         transport: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse)) {
        self.config = config; self.tokenProvider = nil; self.auth = auth; self.transport = transport
    }

    /// Renders a Home Assistant template (`POST /api/template`); the reply is the raw rendered string.
    public func template(_ template: String) async throws -> String {
        let body = try JSONSerialization.data(withJSONObject: ["template": template])
        return try await request("POST", "/api/template", body)
    }

    /// Call a Home Assistant service: `POST /api/services/{domain}/{service}` with `{entity_id}`.
    /// Every widget action (arm/disarm, lock/unlock, climate set, button.press) goes through here.
    public func callService(domain: String, service: String, entityId: String, data: [String: Any] = [:],
                            isAuthorized: (@Sendable () -> Bool)? = nil,
                            serviceGate: (any HaServiceGate)? = nil) async throws {
        var payload = data
        payload["entity_id"] = entityId
        let body = try JSONSerialization.data(withJSONObject: payload)
        _ = try await request("POST", "/api/services/\(domain)/\(service)", body,
            isAuthorized: isAuthorized, serviceGate: serviceGate)
    }

    /// One service call on several entities: `POST /api/services/{domain}/{service}` with
    /// `{"entity_id": [...], ...data}` (All lights' All off and brightness).
    public func callService(domain: String, service: String, entityIds: [String], data: [String: Any] = [:],
                            isAuthorized: (@Sendable () -> Bool)? = nil) async throws {
        var payload = data
        payload["entity_id"] = entityIds
        let body = try JSONSerialization.data(withJSONObject: payload)
        _ = try await request("POST", "/api/services/\(domain)/\(service)", body, isAuthorized: isAuthorized)
    }

    public func allStatesJson() async throws -> String { try await request("GET", "/api/states", nil) }
    /// `GET /api/config`: the home's own settings, `location_name` among them.
    public func configJson() async throws -> String { try await request("GET", "/api/config", nil) }
    public func stateJson(_ entityId: String, isAuthorized: (@Sendable () -> Bool)? = nil) async throws -> String {
        try await request("GET", "/api/states/\(entityId)", nil, isAuthorized: isAuthorized)
    }

    /// Home Assistant's logbook since `since` for `ids` (a JSON array of entries) — used by Activity.
    public func logbookJson(since: Date, ids: [String]) async throws -> String {
        let iso = ISO8601DateFormatter().string(from: since)
        let csv = ids.joined(separator: ",").urlFormEncoded
        return try await request("GET", "/api/logbook/\(iso)?entity=\(csv)", nil)
    }

    /// The bearer for this config: the injected provider, else the long-lived token, else a
    /// `HaAuth` access token (renewed when near expiry). The REST calls and the websocket share it.
    public func bearerToken() async throws -> String {
        if let tokenProvider { return try await tokenProvider() }
        return config.token.isEmpty ? try await auth.accessToken(config) : config.token
    }

    private func request(_ method: String, _ path: String, _ body: Data?,
                         isAuthorized: (@Sendable () -> Bool)? = nil, serviceGate: (any HaServiceGate)? = nil) async throws -> String {
        let (data, code) = try await send(method, path, body, isAuthorized: isAuthorized, serviceGate: serviceGate)
        // Not an HTTP reply: something answered, so the request may have arrived.
        if code == 0 { throw URLError(.badServerResponse) }
        if code == 404 { throw HaError("Not found: check the entity", code: code) }
        guard (200..<300).contains(code) else {
            throw haUnavailable(code) ?? HaError("Home Assistant replied \(code)", code: code)
        }
        HaContactStore.recordContact(Date())
        return String(data: data, encoding: .utf8) ?? ""
    }

    /// One authorised call: bearer (renewed through `HaAuth`), dispatch, and the shared 401 handling
    /// (forget the bearer, then the Home Assistant sign-in prompt). Any other status is the caller's
    /// to map: the entity calls above and the Hearth Brain calls (`HaBrain.swift`) read them differently.
    /// `headers`: extra request headers (the brain's `X-Hearth-Install`); never a secret.
    func send(_ method: String, _ path: String, _ body: Data?, headers: [String: String] = [:],
              isAuthorized: (@Sendable () -> Bool)? = nil,
              serviceGate: (any HaServiceGate)? = nil) async throws -> (Data, Int) {
        let token = try await bearerToken()
        guard let url = URL(string: config.baseUrl.trimmedTrailingSlash + path) else { throw HaError("Bad URL") }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 10
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (name, value) in headers { req.setValue(value, forHTTPHeaderField: name) }
        if let body { req.httpBody = body }
        // Bearer renewal can suspend. Revoke old operations at the actual dispatch boundary.
        try Task.checkCancellation()
        guard isAuthorized?() != false else { throw HaError("Configuration changed · Refresh to check") }
        let request = req
        let result: (Data, URLResponse)
        if let serviceGate {
            result = try await serviceGate.dispatch(isAuthorized: { isAuthorized?() != false }) {
                try await transport(request)
            }
        } else {
            result = try await transport(request)
        }
        let (data, resp) = result
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 { throw await rejectedSignIn() }
        return (data, code)
    }

    /// Home Assistant rejected the bearer (REST 401, websocket `auth_invalid`): forget the cached
    /// access token, then the sign-in copy for this config (signed in, or a long-lived token).
    public func rejectedSignIn() async -> HaError {
        await auth.forget()
        return HaError(config.isSignedIn ? HaClientText.signedOut : "Sign-in rejected: check the token", code: 401)
    }
}

/// Classify a thrown error into a user-facing line (network vs HA refusal). Ported from `friendlyError`.
public func friendlyError(_ error: Error) -> String {
    if let ha = error as? HaError { return ha.message }
    if let urlErr = error as? URLError {
        switch urlErr.code {
        case .cannotFindHost, .cannotConnectToHost, .timedOut, .notConnectedToInternet,
             .networkConnectionLost, .secureConnectionFailed, .dnsLookupFailed:
            return "Can't reach Home Assistant"
        default: return "Can't reach Home Assistant"
        }
    }
    return "Couldn't check the car"
}

/// Whether the error should route to the Settings CTA (vs a Retry). Ported from `beaconNeedsSettings`.
public func beaconNeedsSettings(_ error: String?) -> Bool {
    guard let e = error?.lowercased() else { return false }
    return e.hasPrefix("set up") || beaconNeedsSignIn(error)
        || e.contains("check the entity") || e.contains("check the token")
}

public func beaconNeedsSignIn(_ error: String?) -> Bool {
    guard let e = error?.lowercased(), !haOldTokenUnavailable(e) else { return false }
    return e.contains("sign in") || e.contains("sign-in")
}

/// Whether Home Assistant refused the sign-in: the one rule every widget, screen and the brain's probe
/// asks (QA-186). A bare 401 from a proxy at the token endpoint is worded unavailable, so it isn't one.
public func haSignedOut(_ error: Error) -> Bool {
    guard let ha = error as? HaError, ha.message != HaClientText.unavailable else { return false }
    return ha.code == 401 || beaconNeedsSignIn(ha.message)
}

/// Home Assistant's /auth/token not giving a token (F-106d, the token table): signed out only when the
/// reply is Home Assistant's own refusal, else unavailable. The body is only matched, never shown or logged.
func haTokenFailure(code: Int, body: Data) -> HaError {
    HaError(haRefusedSignIn(code: code, body: body) ? HaClientText.signedOut : HaClientText.unavailable, code: code)
}

/// The refusals Home Assistant's token endpoint sends, from its source (core 2024.1, 2026.10, dev).
/// `access_denied`: the user was deactivated, or may sign in at home only.
private func haRefusedSignIn(code: Int, body: Data) -> Bool {
    let known: Set<String>
    switch code {
    case 400, 401: known = ["invalid_grant", "invalid_request", "unsupported_grant_type"]
    case 403: known = ["access_denied"]
    default: return false
    }
    guard body.count <= haRefusalMaxBytes,
          let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],   // not JSON: a proxy's page
          let error = object["error"] as? String else { return false }
    return known.contains(error)
}

/// Home Assistant's refusal is one short sentence.
private let haRefusalMaxBytes = 4096

/// The words for a status that says Home Assistant can't serve now, on any call; nil for any other. The
/// code stays: a 5xx after a command is an unknown delivery (`widgetSendFailure`).
private func haUnavailable(_ code: Int) -> HaError? {
    code == 429 || (500...599).contains(code) ? HaError(HaClientText.unavailable, code: code) : nil
}

public enum HaClientText {
    /// Home Assistant answered, but can't serve now (restarting, busy, or a proxy in front): read again later.
    public static let unavailable = "Home Assistant unavailable"
    static let signedOut = "Signed out: sign in again"
}

/// A token failure stored before `haTokenFailure` (a widget's saved read): "Sign-in failed (503)" was no
/// sign-out. Only 400 was Home Assistant's own; the next read says which the others are.
private func haOldTokenUnavailable(_ lowercased: String) -> Bool {
    lowercased.hasPrefix("sign-in failed (") && lowercased != "sign-in failed (400)"
}

extension String {
    public var trimmedTrailingSlash: String {
        var s = Substring(self)
        while s.hasSuffix("/") { s = s.dropLast() }
        return String(s)
    }
    var urlFormEncoded: String {
        addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn:
            "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")) ?? self
    }
}
