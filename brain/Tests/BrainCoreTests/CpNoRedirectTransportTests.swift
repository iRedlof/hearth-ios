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
