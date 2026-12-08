import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore
import Testing
@testable import BrainCore

// Obvious fakes only: no real ChargePoint account is ever used in tests.
private let fakeEmail = "person@example.invalid"
private let fakePassword = "fake-password"
private let fakeCreds = CpCredentials(email: fakeEmail, password: fakePassword)
private let fakeUdid = "00000000-0000-4000-8000-00000000b001"
private let loginURL = URL(string: "https://account.chargepoint.com/account/v2/driver/profile/account/login")!

@Suite struct CpPasswordSignInTests {
    @Test func signInSuccessReturnsSessionAndUser() async throws {
        let fake = FakeTransport.replying(200, body: #"{"sessionId":"S","user":{"userId":42}}"#, headers: [
            "Set-Cookie": "coulomb_sess=fake-coulomb; Max-Age=7200; Path=/, auth-session=fake-auth; "
                + "Max-Age=15552000; Expires=Sat, 05 Jun 2027 09:00:00 GMT; Path=/, "
                + "datadome=fake-dd; Max-Age=31536000; Domain=.chargepoint.com, other=ignored; Path=/",
        ])

        let result = await cpPasswordSignIn(fakeCreds, udid: fakeUdid, transport: fake.transport)

        #expect(result == .signedIn(session: "S", userId: 42, cookies: [
            "coulomb_sess": "fake-coulomb", "auth-session": "fake-auth", "datadome": "fake-dd",
        ]))
        let request = try #require(fake.requests.only)
        #expect(request.httpMethod == "POST")
        #expect(request.url == loginURL)
        #expect(request.value(forHTTPHeaderField: "User-Agent")
            == "com.coulomb.ChargePoint/6.20.0 CFNetwork/1568.100.1 Darwin/24.0.0")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let bodyData = try #require(request.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        #expect(body["username"] as? String == fakeEmail)
        #expect(body["password"] as? String == fakePassword)
        let device = try #require(body["deviceData"] as? [String: String])
        #expect(device == [
            "appId": "com.coulomb.ChargePoint", "manufacturer": "Apple", "model": "iPhone",
            "notificationId": "", "notificationIdType": "", "type": "IOS", "udid": fakeUdid,
            "version": "6.20.0",
        ])
        #expect(Set(body.keys) == ["deviceData", "username", "password"])
    }

    @Test func userIdAsStringIsAccepted() async {
        let fake = FakeTransport.replying(200, body: #"{"sessionId":"S","user":{"userId":"42"}}"#)
        let result = await cpPasswordSignIn(fakeCreds, udid: fakeUdid, transport: fake.transport)
        #expect(result == .signedIn(session: "S", userId: 42, cookies: [:]))
    }

    @Test func signIn401IsRejected() async {
        let fake = FakeTransport.replying(401, body: #"{"error":"bad credentials"}"#)
        let result = await cpPasswordSignIn(fakeCreds, udid: fakeUdid, transport: fake.transport)
        #expect(result == .rejected(httpCode: 401))
        #expect(fake.requests.count == 1)
    }

    @Test func signIn403WithDataDomeIsBlocked() async {
        let fake = FakeTransport.replying(403,
            body: #"{"url":"https://geo.captcha-delivery.com/captcha/?initialCid=fake&cid=fake-datadome&hash=x"}"#)
        let result = await cpPasswordSignIn(fakeCreds, udid: fakeUdid, transport: fake.transport)
        #expect(result == .blocked)
    }

    @Test func signIn403WithoutDataDomeIsRejected() async {
        let fake = FakeTransport.replying(403, body: #"{"error":"forbidden"}"#)
        let result = await cpPasswordSignIn(fakeCreds, udid: fakeUdid, transport: fake.transport)
        #expect(result == .rejected(httpCode: 403))
    }

    @Test func signIn403NamingCaptchaDeliveryIsBlocked() async {
        let fake = FakeTransport.replying(403, body: #"{"url":"https://geo.captcha-delivery.com/captcha/?initialCid=fake"}"#)
        let result = await cpPasswordSignIn(fakeCreds, udid: fakeUdid, transport: fake.transport)
        #expect(result == .blocked)
    }

    /// ChargePoint sends `X-DataDome` and sets `datadome` on ordinary replies (the 200 sign-in sets it
    /// too), so on the login call only the body decides: a wrong-password 403 that carries them is a
    /// refusal, never a block the ladder would retry (final review CRITICAL 1).
    @Test(arguments: ["X-DataDome", "x-datadome", "X-DATADOME"])
    func signIn403WithDataDomeHeaderAndCookieButPlainBodyIsRejected(header: String) async {
        let fake = FakeTransport.replying(403, body: #"{"error":"invalid credentials"}"#, headers: [
            header: "protected", "Set-Cookie": "datadome=fake-dd; Max-Age=31536000; Path=/"])
        let result = await cpPasswordSignIn(fakeCreds, udid: fakeUdid, transport: fake.transport)
        #expect(result == .rejected(httpCode: 403))
    }

    @Test func signIn403SettingOnlyTheDataDomeCookieIsRejected() async {
        let fake = FakeTransport.replying(403, body: "{}", headers: ["Set-Cookie": "datadome=fake-dd; Max-Age=31536000; Path=/"])
        let result = await cpPasswordSignIn(fakeCreds, udid: fakeUdid, transport: fake.transport)
        #expect(result == .rejected(httpCode: 403))
    }

    @Test func signIn403BodyNamingDataDomeWithHeadersIsBlocked() async {
        let fake = FakeTransport.replying(403, body: "<html>Please enable JS and disable any ad blocker. DataDome</html>",
                                          headers: ["X-DataDome": "protected",
                                                    "Set-Cookie": "datadome=fake-dd; Max-Age=31536000; Path=/"])
        let result = await cpPasswordSignIn(fakeCreds, udid: fakeUdid, transport: fake.transport)
        #expect(result == .blocked)
    }

    /// The read path keeps the wider rule: a header or cookie alone marks a read 403 as blocked.
    @Test func read403WithOnlyTheDataDomeHeaderStaysBlocked() throws {
        let url = try #require(URL(string: "https://mc.chargepoint.com/map-prod/v2"))
        let header = try #require(HTTPURLResponse(url: url, statusCode: 403, httpVersion: "HTTP/1.1",
                                                  headerFields: ["X-DataDome": "protected"]))
        let cookie = try #require(HTTPURLResponse(url: url, statusCode: 403, httpVersion: "HTTP/1.1",
                                                  headerFields: ["Set-Cookie": "datadome=fake-dd; Path=/"]))
        #expect(CpReadOutcome.classify(reply: (Data("{}".utf8), header), error: nil) == .blocked)
        #expect(CpReadOutcome.classify(reply: (Data("{}".utf8), cookie), error: nil) == .blocked)
    }

    @Test func rateLimitedIsRetryableNotRejected() async {
        let fake = FakeTransport.replying(429, body: #"{"error":"too many requests"}"#)
        let result = await cpPasswordSignIn(fakeCreds, udid: fakeUdid, transport: fake.transport)
        #expect(result == .failed(reason: "rate limited"))
    }

    @Test func timedOutIsRetryableNotRejected() async {
        let fake = FakeTransport.replying(408, body: "")
        let result = await cpPasswordSignIn(fakeCreds, udid: fakeUdid, transport: fake.transport)
        #expect(result == .failed(reason: "timed out"))
    }

    @Test(arguments: [400, 401, 404, 423])
    func otherClientErrorsAreRejected(status: Int) async {
        let fake = FakeTransport.replying(status, body: "{}")
        let result = await cpPasswordSignIn(fakeCreds, udid: fakeUdid, transport: fake.transport)
        #expect(result == .rejected(httpCode: status))
    }

    @Test func aJarSendsOnlyItsDataDomeCookie() async throws {
        var jar = CpCookieJar()
        jar.absorb(HTTPURLResponse(url: loginURL, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
            "Set-Cookie": "coulomb_sess=fake-coulomb; Path=/, auth-session=fake-auth; Path=/, datadome=fake-dd; Path=/",
        ])!)
        let fake = FakeTransport.replying(200, body: #"{"sessionId":"S","user":{"userId":42}}"#)

        _ = await cpPasswordSignIn(fakeCreds, udid: fakeUdid, transport: fake.transport, jar: jar)

        let request = try #require(fake.requests.only)
        let cookie = try #require(request.value(forHTTPHeaderField: "Cookie"))
        #expect(cookie == "datadome=fake-dd")
        #expect(!cookie.contains("coulomb_sess") && !cookie.contains("auth-session"))
    }

    @Test func noDataDomeCookieMeansNoCookieHeader() async throws {
        var jar = CpCookieJar()
        jar.absorb(HTTPURLResponse(url: loginURL, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
            "Set-Cookie": "coulomb_sess=fake-coulomb; Path=/, auth-session=fake-auth; Path=/",
        ])!)
        for passed in [jar, nil] as [CpCookieJar?] {
            let fake = FakeTransport.replying(200, body: #"{"sessionId":"S","user":{"userId":42}}"#)
            _ = await cpPasswordSignIn(fakeCreds, udid: fakeUdid, transport: fake.transport, jar: passed)
            let request = try #require(fake.requests.only)
            #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        }
    }

    @Test(arguments: ["", "dd;x=1", "dd,x=1", "dd\r\nX-Injected: 1", "dd\nx", "dd x", "dd\"x", "dd\\x"])
    func anUnsafeDataDomeValueIsNotSent(value: String) async throws {
        let jar = try JSONDecoder().decode(CpCookieJar.self, from: JSONEncoder().encode(["cookies": ["datadome": value]]))
        let fake = FakeTransport.replying(200, body: #"{"sessionId":"S","user":{"userId":42}}"#)
        _ = await cpPasswordSignIn(fakeCreds, udid: fakeUdid, transport: fake.transport, jar: jar)
        let request = try #require(fake.requests.only)
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
    }

    @Test func aSafeDataDomeValueIsSentVerbatim() async throws {
        let value = "Ab9~_-.Q%3D=="
        let jar = try JSONDecoder().decode(CpCookieJar.self, from: JSONEncoder().encode(["cookies": ["datadome": value]]))
        let fake = FakeTransport.replying(200, body: #"{"sessionId":"S","user":{"userId":42}}"#)
        _ = await cpPasswordSignIn(fakeCreds, udid: fakeUdid, transport: fake.transport, jar: jar)
        let request = try #require(fake.requests.only)
        #expect(request.value(forHTTPHeaderField: "Cookie") == "datadome=\(value)")
    }

    @Test func tooLargeReplyIsFailed() async {
        let fake = FakeTransport { _ in throw CpNoRedirectTransportError.replyTooLarge }
        let result = await cpPasswordSignIn(fakeCreds, udid: fakeUdid, transport: fake.transport)
        #expect(result == .failed(reason: "sign-in reply too large"))
    }

    @Test func networkErrorIsFailed() async {
        let fake = FakeTransport { _ in throw URLError(.notConnectedToInternet) }
        let result = await cpPasswordSignIn(fakeCreds, udid: fakeUdid, transport: fake.transport)
        guard case .failed(let reason) = result else {
            Issue.record("expected .failed, got \(result)"); return
        }
        #expect(!reason.isEmpty)
        #expect(!reason.contains(fakePassword) && !reason.contains(fakeEmail))
        #expect(fake.requests.count == 1)
    }

    @Test func serverErrorIsFailed() async {
        let fake = FakeTransport.replying(503, body: "unavailable")
        let result = await cpPasswordSignIn(fakeCreds, udid: fakeUdid, transport: fake.transport)
        #expect(result.isFailed)
    }

    @Test(arguments: [301, 302, 303, 307, 308])
    func redirectIsFailedAndNeverResent(status: Int) async {
        let fake = FakeTransport.replying(status, body: "", headers: ["Location": "https://elsewhere.example.invalid/steal"])
        let result = await cpPasswordSignIn(fakeCreds, udid: fakeUdid, transport: fake.transport)
        #expect(result.isFailed)
        #expect(fake.requests.count == 1)
        #expect(fake.requests.allSatisfy { $0.url == loginURL })
    }

    @Test func replyFromAnotherURLIsFailed() async {
        // A transport that followed a redirect hands back the final reply, whose URL is not the login URL.
        let fake = FakeTransport { _ in
            (Data(#"{"sessionId":"S","user":{"userId":42}}"#.utf8),
             HTTPURLResponse(url: URL(string: "https://elsewhere.example.invalid/")!, statusCode: 200,
                             httpVersion: "HTTP/1.1", headerFields: [:])!)
        }
        let result = await cpPasswordSignIn(fakeCreds, udid: fakeUdid, transport: fake.transport)
        #expect(result.isFailed)
    }

    @Test(arguments: [#"{}"#, #"{"sessionId":"","user":{"userId":42}}"#, #"{"sessionId":"S","user":{"userId":0}}"#,
                      #"{"sessionId":"S"}"#, "not json"])
    func successWithoutSessionOrUserIsFailed(body: String) async {
        let fake = FakeTransport.replying(200, body: body)
        let result = await cpPasswordSignIn(fakeCreds, udid: fakeUdid, transport: fake.transport)
        #expect(result.isFailed)
    }

    @Test func credentialsNeverPrint() {
        var dumped = ""
        dump(fakeCreds, to: &dumped)
        for text in [String(describing: fakeCreds), String(reflecting: fakeCreds), "\(fakeCreds)", dumped] {
            #expect(!text.contains(fakePassword))
            #expect(!text.contains(fakeEmail))
        }
        #expect(String(describing: fakeCreds) == "CpCredentials(redacted)")
        #expect(String(reflecting: fakeCreds) == "CpCredentials(redacted)")
    }

    @Test func signedInResultNeverPrintsSessionOrCookies() {
        let result = CpSignInResult.signedIn(session: "fake-session-id", userId: 42,
                                             cookies: ["coulomb_sess": "fake-coulomb", "auth-session": "fake-auth"])
        var dumped = ""
        dump(result, to: &dumped)
        for text in [String(describing: result), String(reflecting: result), dumped] {
            #expect(!text.contains("fake-session-id"))
            #expect(!text.contains("fake-coulomb"))
            #expect(!text.contains("fake-auth"))
        }
    }
}

extension CpSignInResult {
    var isFailed: Bool { if case .failed = self { return true } else { return false } }
}

extension Array {
    var only: Element? { count == 1 ? first : nil }
}

/// A scripted transport that records every request it is handed.
final class FakeTransport: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    private let reply: @Sendable (URLRequest) throws -> (Data, HTTPURLResponse)

    init(reply: @escaping @Sendable (URLRequest) throws -> (Data, HTTPURLResponse)) { self.reply = reply }

    static func replying(_ status: Int, body: String, headers: [String: String] = [:]) -> FakeTransport {
        FakeTransport { request in
            (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                              headerFields: headers)!)
        }
    }

    var requests: [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return recorded
    }

    var transport: CpClient.Transport {
        { [self] request in
            record(request)
            return try reply(request)
        }
    }

    private func record(_ request: URLRequest) {
        lock.lock(); defer { lock.unlock() }
        recorded.append(request)
    }
}
