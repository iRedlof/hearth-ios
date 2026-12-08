import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import BrainCore

/// Proves on the real URLSession stack (Darwin Foundation and swift-corelibs on Linux) that the
/// sign-in transport never follows a redirect: the password body must reach only the URL it was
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

        let (_, response) = try await cpNoRedirectTransport(Self.loginRequest(server.port))

        #expect(response.statusCode == status)
        #expect(server.paths == ["/login"])
    }

    @Test func passwordSignInOverTheRealTransportRefusesARedirect() async throws {
        let server = try Self.redirectingServer(307)
        defer { server.stop() }
        let login = URL(string: "http://127.0.0.1:\(server.port)/login")!

        let result = await cpPasswordSignIn(CpCredentials(email: "person@example.invalid", password: "fake-password"),
                                            udid: "fake-udid", loginURL: login, transport: cpNoRedirectTransport)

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

        let result = await cpPasswordSignIn(CpCredentials(email: "person@example.invalid", password: "fake-password"),
                                            udid: "fake-udid", loginURL: login, transport: cpNoRedirectTransport)

        #expect(result == .signedIn(session: "S", userId: 42,
                                    cookies: ["coulomb_sess": "fake-coulomb", "datadome": "fake-dd"]))
        #expect(server.paths == ["/login"])
    }

    @Test func unreachableHostThrows() async throws {
        // Bind then stop a server, so the port is closed (connection refused).
        let server = try LoopbackHTTPServer { _, _ in .init(status: 200) }
        let port = server.port
        server.stop()
        await #expect(throws: (any Error).self) {
            _ = try await cpNoRedirectTransport(Self.loginRequest(port))
        }
    }
}

/// Cancellation, deadline, size cap and server robustness of the real transport.
@Suite(.serialized, .timeLimit(.minutes(1))) struct CpNoRedirectTransportLimitTests {
    private static func request(_ port: UInt16, timeout: TimeInterval = 20) -> URLRequest {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/login")!)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.httpBody = Data(#"{"username":"person@example.invalid","password":"fake-password"}"#.utf8)
        return request
    }

    /// Run `call` in its own task, cancel it after `cancelAfter` seconds, and report whether it
    /// returned within `within` seconds of the cancel (a hung call never returns; we don't await it).
    private static func returnsAfterCancel(cancelAfter: TimeInterval, within: TimeInterval,
                                           _ call: @escaping @Sendable () async throws -> Void) async throws -> Bool {
        let done = CallDoneFlag()
        let task = Task { defer { done.set() }; try await call() }
        if cancelAfter > 0 { try await Task.sleep(nanoseconds: UInt64(cancelAfter * 1e9)) }
        task.cancel()
        let deadline = Date().addingTimeInterval(within)
        while !done.isSet, Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        guard done.isSet else { return false }
        if case .success = await task.result { Issue.record("a cancelled call should throw") }
        return true
    }

    @Test func aCallCancelledAtOnceReturns() async throws {
        let server = try LoopbackHTTPServer { _, _ in .init(status: 200, body: "{}", delay: 3) }
        defer { server.stop() }
        let port = server.port
        #expect(try await Self.returnsAfterCancel(cancelAfter: 0, within: 2) {
            _ = try await cpNoRedirectTransport(Self.request(port))
        })
    }

    @Test func aCallCancelledInFlightReturns() async throws {
        let server = try LoopbackHTTPServer { _, _ in .init(status: 200, body: "{}", delay: 3) }
        defer { server.stop() }
        let port = server.port
        #expect(try await Self.returnsAfterCancel(cancelAfter: 0.3, within: 1.5) {
            _ = try await cpNoRedirectTransport(Self.request(port))
        })
    }

    @Test func aReplyOverTheCapIsRefused() async throws {
        let server = try LoopbackHTTPServer { _, _ in
            .init(status: 200, body: String(repeating: "a", count: CpNoRedirect.maxReplyBytes + 1))
        }
        defer { server.stop() }
        await #expect(throws: CpNoRedirectTransportError.replyTooLarge) {
            _ = try await cpNoRedirectTransport(Self.request(server.port))
        }
    }

    @Test func aReplyAtTheCapIsRead() async throws {
        let server = try LoopbackHTTPServer { _, _ in
            .init(status: 200, body: String(repeating: "a", count: CpNoRedirect.maxReplyBytes))
        }
        defer { server.stop() }
        let (data, response) = try await cpNoRedirectTransport(Self.request(server.port))
        #expect(response.statusCode == 200)
        #expect(data.count == CpNoRedirect.maxReplyBytes)
    }

    @Test func theDefaultDeadlineIsThirtySeconds() {
        #expect(CpNoRedirect.resourceTimeout == 30)
    }

    @Test func aTricklingReplyHitsTheOverallDeadline() async throws {
        // One byte every 0.2 s keeps every idle timer alive (request timeout 5 s); the body would
        // take 12 s. Only the overall deadline (1 s here) can end the call.
        let server = try LoopbackHTTPServer { _, _ in
            .init(status: 200, body: String(repeating: "a", count: 60), trickle: 0.2)
        }
        defer { server.stop() }
        let started = Date()
        do {
            _ = try await cpNoRedirectTransport(deadline: 1)(Self.request(server.port, timeout: 5))
            Issue.record("a trickling reply should time out")
        } catch let error as URLError {
            #expect(error.code == .timedOut)
        }
        #expect(Date().timeIntervalSince(started) < 4)
    }

    @Test func aReplyWithinTheDeadlineIsRead() async throws {
        let server = try LoopbackHTTPServer { _, _ in
            .init(status: 200, body: String(repeating: "a", count: 3), trickle: 0.1)
        }
        defer { server.stop() }
        let (data, response) = try await cpNoRedirectTransport(deadline: 5)(Self.request(server.port))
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

        let result = await cpPasswordSignIn(CpCredentials(email: "person@example.invalid", password: "fake-password"),
                                            udid: "fake-udid", loginURL: login, transport: cpNoRedirectTransport,
                                            jar: jar)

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
        let (_, response) = try await cpNoRedirectTransport(Self.request(server.port, timeout: 8))
        #expect(response.statusCode == 200)
    }
}

/// The one-shot outcome box behind the transport: whichever of completion and waiting comes first,
/// the waiter is resumed exactly once.
@Suite(.timeLimit(.minutes(1))) struct CpOneShotTests {
    @Test func aCompletionBeforeTheWaitIsDelivered() async throws {
        let box = CpOneShot<Int>()
        box.complete(.success(7))
        #expect(try await box.wait() == 7)
    }

    @Test func aCompletionAfterTheWaitIsDelivered() async throws {
        let box = CpOneShot<Int>()
        async let value = box.wait()
        try await Task.sleep(nanoseconds: 50_000_000)
        box.complete(.success(8))
        #expect(try await value == 8)
    }

    @Test func onlyTheFirstCompletionCounts() async throws {
        let box = CpOneShot<Int>()
        box.complete(.failure(CancellationError()))
        box.complete(.success(9))
        await #expect(throws: CancellationError.self) { _ = try await box.wait() }
    }
}

private final class CallDoneFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}
