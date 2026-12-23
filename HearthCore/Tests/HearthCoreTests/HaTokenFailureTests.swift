import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import HearthCore

/// F-106d, the token table: "Sign in" only when Home Assistant itself refused the sign-in. Its /auth/token
/// (core 2024.1, 2026.10 and dev) says so in JSON: 400 `invalid_grant`, `invalid_request` or
/// `unsupported_grant_type`, and 403 `access_denied` (a user deactivated, or allowed at home only). Any
/// other reply is a proxy's, or Home Assistant being unavailable, which ↻ answers.
final class HaTokenFailureTests: XCTestCase {
    static let html = "<html><body>Sign in to continue</body></html>"
    static let signedOut = "Signed out: sign in again"
    static let config = HaConfig(baseUrl: "https://home.invalid", token: "", entityId: "", refreshToken: "inert-refresh")

    static func reply(_ code: Int, _ body: String) -> @Sendable (URLRequest) async throws -> (Data, URLResponse) {
        { request in
            (Data(body.utf8), try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: code, httpVersion: nil, headerFields: nil)))
        }
    }

    /// The real token call, over a canned reply.
    private func tokenError(_ code: Int, _ body: String) async -> HaError? {
        do {
            _ = try await HaAuth.renew("https://home.invalid", "inert-refresh", transport: Self.reply(code, body))
            XCTFail("\(code) gave a token"); return nil
        } catch { return error as? HaError }
    }

    func testHomeAssistantsOwnRefusalsAreSignedOut() async throws {
        for (code, error) in [(400, "invalid_grant"), (400, "invalid_request"), (400, "unsupported_grant_type"),
                              (401, "invalid_grant"), (403, "access_denied")] {
            let refused = await tokenError(code, #"{"error":"\#(error)","error_description":"x"}"#)
            let failure = try XCTUnwrap(refused)
            XCTAssertEqual(failure.message, Self.signedOut, "\(code) \(error)")
            XCTAssertEqual(failure.code, code)
            XCTAssertTrue(haSignedOut(failure) && beaconNeedsSignIn(failure.message), "\(code) \(error)")
        }
    }

    func testAnyOtherTokenReplyIsUnavailable() async throws {
        let refusal = #"{"error":"invalid_grant"}"#
        let bodies: [(Int, String)] = [
            (400, Self.html), (400, ""), (400, #"{"error":"access_denied"}"#), (400, #"{"error":"unknown"}"#),
            (400, #"{"error":["invalid_grant"]}"#), (400, #"["invalid_grant"]"#), (400, #""invalid_grant""#),
            (400, #"{"error":"invalid_grant","pad":"\#(String(repeating: "x", count: 5000))"}"#),
            (401, Self.html), (401, "401: Unauthorized"), (401, #"{"error":"access_denied"}"#),
            (403, Self.html), (403, "403: Forbidden"), (403, refusal),
            (302, Self.html), (404, Self.html), (404, refusal), (405, ""), (429, refusal), (500, refusal), (502, Self.html), (503, ""), (504, ""),
            (200, Self.html), (200, "{}"), (200, #"{"access_token":""}"#), (204, ""),
        ]
        for (code, body) in bodies {
            let refused = await tokenError(code, body)
            let failure = try XCTUnwrap(refused, "\(code)")
            XCTAssertEqual(failure.message, HaClientText.unavailable, "\(code) \(body.prefix(40))")
            XCTAssertEqual(failure.code, code, "the number stays on the error")
            XCTAssertFalse(haSignedOut(failure) || beaconNeedsSignIn(failure.message) || beaconNeedsSettings(failure.message), "\(code)")
        }
    }

    func testAGoodTokenReplyStillSignsIn() async throws {
        let tokens = try await HaAuth.renew("https://home.invalid", "inert-refresh",
                                            transport: Self.reply(200, #"{"access_token":"inert-access","expires_in":1800}"#))
        XCTAssertEqual(tokens.access, "inert-access")
    }

    /// A user allowed at home only: 403 away, and home again the same stored sign-in works by itself.
    func testARefusedSignInRecoversByItself() async throws {
        for (code, body) in [(403, #"{"error":"access_denied"}"#), (400, #"{"error":"invalid_grant"}"#), (503, "")] {
            let replies = Replies([(code, body), (200, #"{"access_token":"inert-access","expires_in":1800}"#)])
            let auth = HaAuth(renew: { base, refresh in
                try await HaAuth.renew(base, refresh) { try await replies.next($0) }
            })
            let client = HaClient(Self.config, auth: auth, transport: Self.reply(200, #"{"state":"on"}"#))
            do { _ = try await client.stateJson("light.a"); XCTFail("\(code) was taken") } catch {
                XCTAssertEqual((error as? HaError)?.code, code)
            }
            let state = try await client.stateJson("light.a")
            XCTAssertEqual(state, #"{"state":"on"}"#)
            let sent = await replies.bodies
            XCTAssertEqual(sent.count, 2)
            XCTAssertTrue(sent.allSatisfy { $0.contains("refresh_token=inert-refresh") }, "the same stored sign-in both times")
        }
    }

    // MARK: Calls with a cached or long-lived token

    func testAnAPICallSaysUnavailableToo() async throws {
        for token in ["", "inert-long-lived"] {
            for code in [429, 500, 502, 503, 504] {
                let failure = try await apiError(code, Self.html, token: token)
                XCTAssertEqual(failure.message, HaClientText.unavailable, "\(code)")
                XCTAssertEqual(failure.code, code, "a step tells an unknown delivery by it")
                XCTAssertFalse(haSignedOut(failure))
            }
        }
    }

    func testAnAPIRefusalKeepsItsWords() async throws {
        for (code, words) in [(400, "Home Assistant replied 400"), (403, "Home Assistant replied 403"), (404, "Not found: check the entity")] {
            let failure = try await apiError(code, "", token: "inert-long-lived")
            XCTAssertEqual(failure, HaError(words, code: code))
            XCTAssertFalse(haSignedOut(failure))
        }
        let longLived = try await apiError(401, "401: Unauthorized", token: "inert-long-lived")
        XCTAssertEqual(longLived.message, "Sign-in rejected: check the token")
        let signedIn = try await apiError(401, "401: Unauthorized", token: "")
        XCTAssertEqual(signedIn.message, Self.signedOut)
        XCTAssertTrue(haSignedOut(longLived) && haSignedOut(signedIn))
    }

    private func apiError(_ code: Int, _ body: String, token: String) async throws -> HaError {
        let config = HaConfig(baseUrl: "https://home.invalid", token: token, entityId: "", refreshToken: token.isEmpty ? "inert-refresh" : "")
        let auth = HaAuth(renew: { _, _ in HaTokens(access: "inert", expiresAt: .greatestFiniteMagnitude, refresh: nil) })
        do {
            _ = try await HaClient(config, auth: auth, transport: Self.reply(code, body)).stateJson("light.a")
        } catch { return try XCTUnwrap(error as? HaError) }
        throw HaError("\(code) was taken")
    }

    // MARK: Hearth Brain's probe

    func testTheBrainProbeFollowsTheSameRule() async {
        let cases: [(Int, String, HaBrainProbe)] = [
            (400, #"{"error":"invalid_grant"}"#, .signedOut), (403, #"{"error":"access_denied"}"#, .signedOut),
            (400, Self.html, .noAnswer), (401, Self.html, .noAnswer), (403, Self.html, .noAnswer), (404, "", .noAnswer), (503, "", .noAnswer),
        ]
        for (code, body, probe) in cases {
            let auth = HaAuth(renew: { try await HaAuth.renew($0, $1, transport: Self.reply(code, body)) })
            let client = HaClient(Self.config, auth: auth, transport: { _ in throw URLError(.badURL) })
            let asked = await client.brainProbe()
            XCTAssertEqual(asked, probe, "\(code) \(body)")
            do { _ = try await client.brainSnapshotJson(); XCTFail("\(code)") } catch {
                XCTAssertEqual(HaClient.brainProbe(for: error), probe, "\(code) \(body)")
            }
        }
    }

    // MARK: A widget's stored read from before this build

    func testOldStoredFailuresAreNoSignInUntilTheNextRead() {
        for message in ["Sign-in failed (503)", "Sign-in failed (429)", "Sign-in failed (403)", "Sign-in failed (404)",
                        "Sign-in failed (401)", "Sign-in failed (no token)", "Home Assistant replied 503"] {
            XCTAssertFalse(beaconNeedsSignIn(message), message)
            XCTAssertFalse(beaconNeedsSettings(message), message)
        }
        for message in ["Sign-in failed (400)", Self.signedOut, "Sign-in rejected: check the token"] {
            XCTAssertTrue(beaconNeedsSignIn(message), message)
        }
    }

    private actor Replies {
        private var queue: [(Int, String)]
        private(set) var bodies: [String] = []
        init(_ queue: [(Int, String)]) { self.queue = queue }
        func next(_ request: URLRequest) async throws -> (Data, URLResponse) {
            bodies.append(String(decoding: request.httpBody ?? Data(), as: UTF8.self))
            guard !queue.isEmpty else { throw URLError(.badServerResponse) }
            let (code, body) = queue.removeFirst()
            return try await HaTokenFailureTests.reply(code, body)(request)
        }
    }
}
