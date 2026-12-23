import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import BrainCore

/// Proves on the real transport (AsyncHTTPClient on swift-nio, macOS and Linux) that the sign-in
/// transport never follows a redirect: the password body must reach only the URL it was
/// addressed to. A followed redirect would show up as a second path on the loopback server.
@Suite(.serialized) struct CpNoRedirectTransportTests {
    private static func redirectingServer(_ status: Int) throws -> LoopbackHTTPServer {
        try LoopbackHTTPServer { path, port in
            path == "/login"
                ? .init(status: status, headers: [("Location", "http://127.0.0.1:\(port)/elsewhere")], body: "moved")
                : .init(status: 200, headers: [("Content-Type", "application/json")],
                        body: #"{"sessionId":"stolen","user":{"userId":7}}"#)
        }
    }

    private static func loginRequest(_ port: UInt16) -> URLRequest {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/login")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("coulomb_sess=fake-coulomb", forHTTPHeaderField: "Cookie")
        request.httpBody = Data(#"{"username":"person@example.invalid","password":"fake-password"}"#.utf8)
        return request
    }

    @Test(arguments: [301, 302, 303, 307, 308])
    func realTransportHandsBackTheRedirectUnfollowed(status: Int) async throws {
        let server = try Self.redirectingServer(status)
        defer { server.stop() }

        let response = try await withCpHTTP { http in
            try await cpNoRedirectTransport(http)(Self.loginRequest(server.port)).1
        }

        #expect(response.statusCode == status)
        #expect(response.url == Self.loginRequest(server.port).url, "the reply is the login URL's own")
        #expect(server.paths == ["/login"])
    }

    @Test func passwordSignInOverTheRealTransportRefusesARedirect() async throws {
        let server = try Self.redirectingServer(307)
        defer { server.stop() }
        let login = URL(string: "http://127.0.0.1:\(server.port)/login")!

        let result = try await withCpHTTP { http in
            await cpPasswordSignIn(CpCredentials(email: "person@example.invalid", password: "fake-password"),
                                   udid: "fake-udid", loginURL: login, transport: cpNoRedirectTransport(http))
        }

        guard case .failed = result else { Issue.record("expected .failed, got \(result)"); return }
        #expect(server.paths == ["/login"])
    }

    @Test func realTransportReturnsBodyStatusAndCookies() async throws {
        let server = try LoopbackHTTPServer { _, _ in
            .init(status: 200, headers: [("Set-Cookie", "coulomb_sess=fake-coulomb; Max-Age=7200; Path=/"),
                                         ("Set-Cookie", "datadome=fake-dd; Max-Age=31536000; Path=/")],
                  body: #"{"sessionId":"S","user":{"userId":42}}"#)
        }
        defer { server.stop() }
        let login = URL(string: "http://127.0.0.1:\(server.port)/login")!

        let result = try await withCpHTTP { http in
            await cpPasswordSignIn(CpCredentials(email: "person@example.invalid", password: "fake-password"),
                                   udid: "fake-udid", loginURL: login, transport: cpNoRedirectTransport(http))
        }

        #expect(result == .signedIn(session: "S", userId: 42,
                                    cookies: ["coulomb_sess": "fake-coulomb", "datadome": "fake-dd"]))
        #expect(server.paths == ["/login"])
    }

    @Test func unreachableHostThrows() async throws {
        // Bind then stop a server, so the port is closed (connection refused).
        let server = try LoopbackHTTPServer { _, _ in .init(status: 200) }
        let port = server.port
        server.stop()
        try await withCpHTTP { http in
            await #expect(throws: (any Error).self) {
                _ = try await cpNoRedirectTransport(http)(Self.loginRequest(port))
            }
        }
    }
}

/// Cancellation, deadline, size cap and server robustness of the real transport.
@Suite(.serialized, .timeLimit(.minutes(5))) struct CpNoRedirectTransportLimitTests {
    private static func request(_ port: UInt16) -> URLRequest {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/login")!)
        request.httpMethod = "POST"
        request.httpBody = Data(#"{"username":"person@example.invalid","password":"fake-password"}"#.utf8)
        return request
    }

    /// Cancels one call while the server holds its reply back, and says whether it returned for that.
    ///
    /// Ordering, not a stopwatch (QA-255). The server never answers, and the transport's deadline is far
    /// away, so a call that ignores the cancel ends only at the client's idle read limit. The control, an
    /// uncancelled call that reached the server first, meets that limit first: the cancelled call must
    /// return while the control still waits. The suite's time limit is only there so nothing hangs.
    private static func returnsForItsCancel(inFlight: Bool) async throws -> Bool {
        let server = try LoopbackHTTPServer(concurrent: true) { _, _ in .init(status: 200, holdUntilHangUp: true) }
        defer { server.stop() }
        let port = server.port
        return try await withCpHTTP { http in
            let transport = cpNoRedirectTransport(http, deadline: 600)
            let controlDone = CallDoneFlag(), callDone = CallDoneFlag()
            let control = Task { defer { controlDone.set() }; _ = try await transport(request(port)) }
            defer { control.cancel() }
            try await wait { server.paths.count == 1 }
            let call = Task { defer { callDone.set() }; _ = try await transport(request(port)) }
            if inFlight { try await wait { server.paths.count == 2 } }
            call.cancel()
            try await wait { callDone.isSet || controlDone.isSet }
            guard callDone.isSet, !controlDone.isSet else { return false }
            if case .success = await call.result { Issue.record("a cancelled call should throw") }
            return true
        }
    }

    private static func wait(until met: () -> Bool) async throws {
        while !met() { try await Task.sleep(nanoseconds: 20_000_000) }
    }

    @Test func aCallCancelledAtOnceReturns() async throws {
        #expect(try await Self.returnsForItsCancel(inFlight: false))
    }

    @Test func aCallCancelledInFlightReturns() async throws {
        #expect(try await Self.returnsForItsCancel(inFlight: true))
    }

    @Test func aReplyOverTheCapIsRefused() async throws {
        let server = try LoopbackHTTPServer { _, _ in
            .init(status: 200, body: String(repeating: "a", count: CpNoRedirect.maxReplyBytes + 1))
        }
        defer { server.stop() }
        try await withCpHTTP { http in
            await #expect(throws: CpNoRedirectTransportError.replyTooLarge) {
                _ = try await cpNoRedirectTransport(http)(Self.request(server.port))
            }
        }
    }

    @Test func aReplyAtTheCapIsRead() async throws {
        let server = try LoopbackHTTPServer { _, _ in
            .init(status: 200, body: String(repeating: "a", count: CpNoRedirect.maxReplyBytes))
        }
        defer { server.stop() }
        let (data, response) = try await withCpHTTP { http in
            try await cpNoRedirectTransport(http)(Self.request(server.port))
        }
        #expect(response.statusCode == 200)
        #expect(data.count == CpNoRedirect.maxReplyBytes)
    }

    @Test func theDefaultDeadlineIsThirtySeconds() {
        #expect(CpNoRedirect.resourceTimeout == 30)
    }

    @Test func aTricklingReplyHitsTheOverallDeadline() async throws {
        // One byte every 0.2 s keeps the client's idle read timer alive; the body would
        // take 12 s. Only the overall deadline (1 s here) can end the call.
        let server = try LoopbackHTTPServer { _, _ in
            .init(status: 200, body: String(repeating: "a", count: 60), trickle: 0.2)
        }
        defer { server.stop() }
        try await withCpHTTP { http in
            do {
                _ = try await cpNoRedirectTransport(http, deadline: 1)(Self.request(server.port))
                Issue.record("a trickling reply should time out")
            } catch let error as URLError {
                #expect(error.code == .timedOut)
            }
            // Ordering, not a stopwatch (QA-46): the call ended before the reply's last byte was
            // sent, so the deadline cut it short; the old `< 4 s` check failed on slow runners.
            #expect(server.wholeReplies == 0, "the call ended while the reply was still trickling")
        }
    }

    @Test func aReplyWithinTheDeadlineIsRead() async throws {
        let server = try LoopbackHTTPServer { _, _ in
            .init(status: 200, body: String(repeating: "a", count: 3), trickle: 0.1)
        }
        defer { server.stop() }
        let (data, response) = try await withCpHTTP { http in
            try await cpNoRedirectTransport(http, deadline: 5)(Self.request(server.port))
        }
        #expect(response.statusCode == 200)
        #expect(data.count == 3)
    }

    @Test func theDataDomeCookieCrossesTheWire() async throws {
        let server = try LoopbackHTTPServer { _, _ in
            .init(status: 200, body: #"{"sessionId":"S","user":{"userId":42}}"#)
        }
        defer { server.stop() }
        var jar = CpCookieJar()
        jar.absorb(HTTPURLResponse(url: URL(string: "https://account.chargepoint.com/")!, statusCode: 200,
                                   httpVersion: "HTTP/1.1", headerFields: [
            "Set-Cookie": "coulomb_sess=fake-coulomb; Path=/, auth-session=fake-auth; Path=/, datadome=fake-dd; Path=/",
        ])!)
        let login = URL(string: "http://127.0.0.1:\(server.port)/login")!

        let result = try await withCpHTTP { http in
            await cpPasswordSignIn(CpCredentials(email: "person@example.invalid", password: "fake-password"),
                                   udid: "fake-udid", loginURL: login, transport: cpNoRedirectTransport(http), jar: jar)
        }

        #expect(result == .signedIn(session: "S", userId: 42, cookies: [:]))
        let head = try #require(server.heads.only)
        let cookies = head.components(separatedBy: "\r\n").filter { $0.lowercased().hasPrefix("cookie:") }
        #expect(cookies.count == 1)
        #expect(cookies.first?.dropFirst("cookie:".count).trimmingCharacters(in: .whitespaces) == "datadome=fake-dd")
        #expect(!head.contains("fake-coulomb") && !head.contains("fake-auth"))
    }

    @Test func aStuckClientDoesNotHangTheServer() async throws {
        let server = try LoopbackHTTPServer { _, _ in .init(status: 200, body: "{}") }
        defer { server.stop() }
        let idle = try LoopbackHTTPServer.connectIdle(port: server.port)
        defer { LoopbackHTTPServer.closeIdle(idle) }
        // The server takes the idle connection first; its 2 s receive timeout frees it for this request.
        let response = try await withCpHTTP { http in
            try await cpNoRedirectTransport(http)(Self.request(server.port)).1
        }
        #expect(response.statusCode == 200)
    }
}

/// What the transport adds on the wire, and compressed replies.
@Suite(.serialized, .timeLimit(.minutes(1))) struct CpNoRedirectTransportWireTests {
    private static func request(_ port: UInt16, userAgent: String? = nil, language: String? = nil) -> URLRequest {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v2")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let userAgent { request.setValue(userAgent, forHTTPHeaderField: "User-Agent") }
        if let language { request.setValue(language, forHTTPHeaderField: "Accept-Language") }
        request.httpBody = Data("{}".utf8)
        return request
    }

    private static func headerLines(_ head: String, _ name: String) -> [String] {
        head.components(separatedBy: "\r\n").filter { $0.lowercased().hasPrefix(name.lowercased() + ":") }
            .map { $0.dropFirst(name.count + 1).trimmingCharacters(in: .whitespaces) }
    }

    @Test func aRequestWithoutAUserAgentCarriesTheChargePointAppsAndAcceptsCompression() async throws {
        let server = try LoopbackHTTPServer { _, _ in .init(status: 200, body: "{}") }
        defer { server.stop() }

        _ = try await withCpHTTP { http in try await cpNoRedirectTransport(http)(Self.request(server.port)) }

        let head = try #require(server.heads.only)
        #expect(Self.headerLines(head, "User-Agent") == [CpSignIn.userAgent])
        #expect(Self.headerLines(head, "Accept-Encoding") == ["deflate, gzip"])
        #expect(Self.headerLines(head, "Accept-Language") == ["en-US,en;q=0.9"])
        #expect(Self.headerLines(head, "Accept") == ["application/json"])
    }

    @Test func aCallersOwnUserAgentAndLanguageAreKept() async throws {
        let server = try LoopbackHTTPServer { _, _ in .init(status: 200, body: "{}") }
        defer { server.stop() }

        _ = try await withCpHTTP { http in
            try await cpNoRedirectTransport(http)(Self.request(server.port, userAgent: "caller/1.0", language: "fr-CA"))
        }

        let head = try #require(server.heads.only)
        #expect(Self.headerLines(head, "User-Agent") == ["caller/1.0"])
        #expect(Self.headerLines(head, "Accept-Language") == ["fr-CA"])
    }

    @Test func aGzipReplyIsDecompressed() async throws {
        let server = try LoopbackHTTPServer { _, _ in
            .init(status: 200, headers: [("Content-Encoding", "gzip")], bytes: GzipFixtures.hello)
        }
        defer { server.stop() }

        let (data, response) = try await withCpHTTP { http in try await cpNoRedirectTransport(http)(Self.request(server.port)) }

        #expect(response.statusCode == 200)
        #expect(String(decoding: data, as: UTF8.self) == #"{"hello":"hearth"}"#)
        // The body handed back is the inflated one: no header still describes the compressed bytes.
        #expect(response.value(forHTTPHeaderField: "Content-Encoding") == nil)
        #expect(response.value(forHTTPHeaderField: "Content-Length") == nil)
    }

    @Test func aGzipReplyThatInflatesOverTheCapIsRefused() async throws {
        // 1052 bytes on the wire, 1 MB + 1 once inflated.
        let server = try LoopbackHTTPServer { _, _ in
            .init(status: 200, headers: [("Content-Encoding", "gzip")], bytes: GzipFixtures.overTheCap)
        }
        defer { server.stop() }

        try await withCpHTTP { http in
            await #expect(throws: CpNoRedirectTransportError.replyTooLarge) {
                _ = try await cpNoRedirectTransport(http)(Self.request(server.port))
            }
        }
    }
}

/// gzip bodies made with Python's `gzip.compress(..., mtime=0)`.
enum GzipFixtures {
    /// `{"hello":"hearth"}`
    static let hello = [UInt8](Data(base64Encoded: "H4sIAAAAAAACE6tWykjNyclXsgLSiUUlGUq1AAIy9EYSAAAA")!)
    /// 1,048,577 × "a" (`CpNoRedirect.maxReplyBytes + 1`), compresslevel 9.
    static let overTheCap = [UInt8](Data(base64Encoded: "H4sIAAAAAAACE+3BMQEAAADCoKzrX8IQvkAB"
        + String(repeating: "A", count: 1353) + "JwGBWNrVgEAEAA=")!)
}

private final class CallDoneFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}
