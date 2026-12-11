import Foundation
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import HearthCore

/// Hearth Brain pushes, the phone's half of the wire (Phase 3b, I2 and I4): every brain command
/// names the phone's install id, and `POST /api/hearth_brain/push` carries its whole push state.
/// Through the transport seam: no real Home Assistant, no real token.
@Suite struct HaBrainPushTests {
    private static let bearer = "inert-bearer-7f3a"
    private static let requestId = "0b7c6a52-3f0e-4c1a-9d6e-2a8f1e4b5c90"
    private static let installId = "5f0c3d1e-8a2b-4c6d-9e7f-102938475600"
    private static let config = HaConfig(baseUrl: "https://home.invalid/", token: "", entityId: "",
                                         refreshToken: "inert-refresh")
    /// Inert stand-ins in the tokens' shape (hex, lowercase): never a real device's.
    private static let alertToken = String(repeating: "ab", count: 32)
    private static let startToken = String(repeating: "cd", count: 40)
    private static let activityToken = String(repeating: "ef", count: 40)

    private func client(_ replies: PushReplies) -> HaClient {
        HaClient(Self.config, tokenProvider: { Self.bearer }, transport: { try await replies.next($0) })
    }

    private static func object(_ request: URLRequest?) throws -> [String: Any] {
        let body = try #require(request?.httpBody)
        return try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
    }

    private static var full: CpPushRegistration {
        CpPushRegistration(deviceId: installId, environment: .sandbox, scope: "scope-home",
                           alertToken: alertToken, pushToStartToken: startToken, activityTokens: [activityToken])
    }

    // MARK: - deviceId on commands (I2)

    @Test func commandBodyCarriesDeviceId() async throws {
        let replies = PushReplies([.status(202, #"{"requestId":"\#(Self.requestId)"}"#)])
        _ = try await client(replies).brainCommand("join", requestId: Self.requestId, minutes: nil,
                                                   deviceId: Self.installId.uppercased())
        let object = try Self.object(await replies.sent.first)
        #expect(Set(object.keys) == ["command", "source", "requestId", "deviceId"])
        #expect(object["deviceId"] as? String == Self.installId, "the install id goes out lowercase")
    }

    /// The brain refuses a deviceId that is not a UUID (a 400), so one is never sent.
    @Test func aDeviceIdThatIsNotAUuidIsLeftOut() async throws {
        let replies = PushReplies([.status(202, #"{"requestId":"\#(Self.requestId)"}"#)])
        _ = try await client(replies).brainCommand("join", requestId: Self.requestId, minutes: nil,
                                                   deviceId: "not-a-uuid")
        let object = try Self.object(await replies.sent.first)
        #expect(object["deviceId"] == nil)
    }

    // MARK: - Registration body (I4)

    @Test func registrationSendsTheBrainsBodyShape() async throws {
        let replies = PushReplies([.status(204, "")])
        let reply = try await client(replies).brainRegisterPush(Self.full)
        #expect(reply == .registered)
        let sent = try #require(await replies.sent.first)
        #expect(sent.httpMethod == "POST")
        #expect(sent.url?.absoluteString == "https://home.invalid/api/hearth_brain/push")
        let object = try Self.object(sent)
        #expect(Set(object.keys) == ["deviceId", "environment", "scope", "alertToken", "pushToStartToken",
                                     "activityTokens"])
        #expect(object["deviceId"] as? String == Self.installId)
        #expect(object["environment"] as? String == "sandbox")
        #expect(object["scope"] as? String == "scope-home")
        #expect(object["alertToken"] as? String == Self.alertToken)
        #expect(object["pushToStartToken"] as? String == Self.startToken)
        #expect(object["activityTokens"] as? [String] == [Self.activityToken])
    }

    /// Leaving brain mode: the same ids with no token at all, which the brain reads as "forget me".
    @Test func emptyRegistrationNamesNoToken() async throws {
        let empty = Self.full.forgetting()
        #expect(empty.forgetsDevice)
        #expect(!Self.full.forgetsDevice)
        let object = try JSONSerialization.jsonObject(with: try empty.body()) as? [String: Any]
        #expect(object?["alertToken"] is NSNull)
        #expect(object?["pushToStartToken"] is NSNull)
        #expect(object?["activityTokens"] as? [String] == [])
        #expect(object?["deviceId"] as? String == Self.installId)
    }

    /// 0.3.2: the WidgetKit push token rides along when there is one; without it the body is a
    /// 0.3.1 brain's exact shape (it refuses an unknown key).
    @Test func aWidgetTokenIsSentOnlyWhenThereIsOne() throws {
        let widget = String(repeating: "9a", count: 64)
        let with = CpPushRegistration(deviceId: Self.installId, environment: .sandbox, scope: "scope-home",
                                      alertToken: Self.alertToken, pushToStartToken: nil, activityTokens: [],
                                      widgetToken: widget)
        let object = try #require(try JSONSerialization.jsonObject(with: try with.body()) as? [String: Any])
        #expect(object["widgetToken"] as? String == widget)
        let without = try #require(try JSONSerialization.jsonObject(with: try Self.full.body()) as? [String: Any])
        #expect(without.keys.contains("widgetToken") == false)
    }

    /// The phone's body is the wire fixture the brain takes and Home Assistant forwards
    /// (`Fixtures/wire-0.3/request-phone-push-register.json`).
    @Test func aRegistrationWithAWidgetTokenIsTheWireFixture() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/wire-0.3/request-phone-push-register.json")
        let fixture = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? NSDictionary)
        let registration = CpPushRegistration(
            deviceId: "4c0e3b1a-1d2e-4f5a-8b6c-7d8e9f0a4f2a", environment: .sandbox, scope: "scope-home",
            alertToken: String(repeating: "a", count: 64), pushToStartToken: nil,
            activityTokens: [String(repeating: "c", count: 160)], widgetToken: String(repeating: "9", count: 128))
        let body = try #require(try JSONSerialization.jsonObject(with: registration.body()) as? NSDictionary)
        #expect(body == fixture)
    }

    /// A widget token alone still keeps the phone; leaving brain mode drops it too.
    @Test func aWidgetTokenAloneIsNotAForget() throws {
        let widgetOnly = CpPushRegistration(deviceId: Self.installId, environment: .sandbox, scope: "s",
                                            alertToken: nil, pushToStartToken: nil, activityTokens: [],
                                            widgetToken: String(repeating: "9a", count: 64))
        #expect(!widgetOnly.forgetsDevice)
        #expect(widgetOnly.forgetting().forgetsDevice)
        #expect(widgetOnly.forgetting().widgetToken == nil)
    }

    /// The brain takes at most four activity tokens; more would be its 400.
    @Test func atMostFourActivityTokens() {
        let many = (0..<6).map { String(repeating: String(format: "%02x", $0), count: 40) }
        let registration = CpPushRegistration(deviceId: Self.installId, environment: .production, scope: "s",
                                              alertToken: nil, pushToStartToken: nil, activityTokens: many)
        #expect(registration.activityTokens == Array(many.prefix(CpPushRegistration.maxActivityTokens)))
    }

    /// One body is always one string, so "changed since the last 204" compares bytes.
    @Test func bodyIsDeterministic() throws {
        #expect(try Self.full.body() == Self.full.body())
    }

    // MARK: - Replies

    @Test("403ShowsHaUserCopy") func forbiddenShowsHaUserCopy() async {
        let error = await thrown { _ = try await client(PushReplies([.status(403, "{}")])).brainRegisterPush(Self.full) }
        #expect(error == HaError(HaBrainText.notAllowed, code: 403))
    }

    @Test(arguments: [
        (404, HaBrainText.pushNeedsUpdate),
        (503, HaBrainText.unreachable),
        (500, HaBrainText.brainError),
    ])
    func registrationThrowsWhenThereIsNoBrainToTake(status: Int, message: String) async {
        let error = await thrown { _ = try await client(PushReplies([.status(status, "{}")])).brainRegisterPush(Self.full) }
        #expect(error == HaError(message, code: status))
    }

    @Test func aRefusalNamesTheBrainsRule() async throws {
        let replies = PushReplies([.status(400, #"{"error":"scope must be 1 to 128 printable characters"}"#)])
        let reply = try await client(replies).brainRegisterPush(Self.full)
        #expect(reply == .refused("scope must be 1 to 128 printable characters"))
        let bare = try await client(PushReplies([.status(413, "not json")])).brainRegisterPush(Self.full)
        #expect(bare == .refused(HaBrainText.pushRefused))
    }

    private func thrown(_ body: () async throws -> Void) async -> HaError? {
        do { try await body(); return nil } catch { return error as? HaError }
    }
}

private actor PushReplies {
    enum Reply { case status(Int, String) }
    private var queue: [Reply]
    private(set) var sent: [URLRequest] = []
    init(_ replies: [Reply]) { queue = replies }
    func next(_ request: URLRequest) throws -> (Data, URLResponse) {
        sent.append(request)
        guard !queue.isEmpty else { throw URLError(.cannotConnectToHost) }
        switch queue.removeFirst() {
        case .status(let code, let body):
            let response = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!
            return (Data(body.utf8), response)
        }
    }
}
