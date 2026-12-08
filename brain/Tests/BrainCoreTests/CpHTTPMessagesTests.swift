import AsyncHTTPClient
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore
import NIOCore
import NIOHTTP1
import Testing
@testable import BrainCore

/// The translation between Foundation's request/response (the `CpClient.Transport` signature)
/// and AsyncHTTPClient's, and the errors callers see.
@Suite struct CpHTTPMessagesTests {
    private static let login = URL(string: "https://account.chargepoint.com/account/v2/driver/profile/account/login")!

    @Test func repeatedSetCookieHeadersAreAllKept() throws {
        // HTTP/2 names arrive lower-case; several Set-Cookie lines fold into one value.
        let headers = HTTPHeaders([("set-cookie", "coulomb_sess=fake-coulomb; Path=/; Expires=Wed, 21 Oct 2026 07:28:00 GMT"),
                                   ("content-type", "application/json"),
                                   ("set-cookie", "auth-session=fake-auth; Path=/"),
                                   ("Set-Cookie", "datadome=fake-dd; Max-Age=31536000; Path=/")])

        let response = try cpURLResponse(url: Self.login, status: 200, version: .http2, headers: headers)

        var jar = CpCookieJar()
        jar.absorb(response)
        #expect(jar.cookies == ["coulomb_sess": "fake-coulomb", "auth-session": "fake-auth", "datadome": "fake-dd"])
        // CpClient reads the rolled session through the case-insensitive lookup.
        let setCookie = try #require(response.value(forHTTPHeaderField: "Set-Cookie"))
        #expect(CpClient.cookieValue(setCookie, "coulomb_sess") == "fake-coulomb")
        #expect(response.value(forHTTPHeaderField: "Content-Type") == "application/json")
    }

    @Test func theReplyIsForTheRequestURL() throws {
        let response = try cpURLResponse(url: Self.login, status: 307, version: .http1_1,
                                         headers: HTTPHeaders([("Location", "https://elsewhere.invalid/")]))
        #expect(response.url == Self.login)
        #expect(response.statusCode == 307)
        #expect(response.value(forHTTPHeaderField: "Location") == "https://elsewhere.invalid/")
    }

    @Test func aRequestKeepsMethodHeadersAndBody() throws {
        var request = URLRequest(url: Self.login)
        request.httpMethod = "POST"
        request.setValue("datadome=fake-dd", forHTTPHeaderField: "Cookie")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("999", forHTTPHeaderField: "Content-Length")
        request.httpBody = Data("{}".utf8)

        let outgoing = try cpClientRequest(request)

        #expect(outgoing.url == Self.login.absoluteString)
        #expect(outgoing.method == .POST)
        #expect(outgoing.headers["Cookie"] == ["datadome=fake-dd"])
        #expect(outgoing.headers["Content-Type"] == ["application/json"])
        #expect(outgoing.headers["Content-Length"].isEmpty, "the client frames the body itself")
    }

    @Test func aRequestWithoutAMethodIsAGet() throws {
        #expect(try cpClientRequest(URLRequest(url: Self.login)).method == .GET)
    }

    @Test(arguments: ["file:///etc/passwd", "ftp://account.chargepoint.com/"])
    func onlyHTTPURLsAreSent(url: String) {
        #expect(throws: URLError.self) { _ = try cpClientRequest(URLRequest(url: URL(string: url)!)) }
    }

    @Test func aCancelledCallerAlwaysGetsCancellationError() {
        #expect(cpTransportError(HTTPClientError.cancelled, cancelled: true) is CancellationError)
        #expect(cpTransportError(HTTPClientError.remoteConnectionClosed, cancelled: true) is CancellationError)
    }

    @Test(arguments: [HTTPClientError.deadlineExceeded, .readTimeout, .connectTimeout, .tlsHandshakeTimeout])
    func timeoutsAreURLErrorTimedOut(error: HTTPClientError) {
        #expect((cpTransportError(error, cancelled: false) as? URLError)?.code == .timedOut)
    }

    @Test func anOversizedBodyIsReplyTooLarge() {
        let mapped = cpTransportError(NIOTooManyBytesError(maxBytes: CpNoRedirect.maxReplyBytes), cancelled: false)
        #expect(mapped as? CpNoRedirectTransportError == .replyTooLarge)
    }

    @Test func otherErrorsPassThrough() {
        let mapped = cpTransportError(HTTPClientError.remoteConnectionClosed, cancelled: false)
        #expect(mapped as? HTTPClientError == .remoteConnectionClosed)
    }
}
