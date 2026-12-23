import Foundation
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import HearthCore

/// `HaClient`'s Hearth Brain calls (`/api/hearth_brain/snapshot` and `/command`), through the
/// transport seam: no real Home Assistant, no real token.
@Suite struct HaBrainTests {
    private static let bearer = "inert-bearer-7f3a"
    private static let requestId = "0b7c6a52-3f0e-4c1a-9d6e-2a8f1e4b5c90"
    private static let config = HaConfig(baseUrl: "https://home.invalid/", token: "", entityId: "",
                                         refreshToken: "inert-refresh")

    /// The same JSON written one way: sorted keys, through `JSONSerialization` both times.
    private static func canonical(_ data: Data) throws -> Data {
        try JSONSerialization.data(withJSONObject: try JSONSerialization.jsonObject(with: data), options: [.sortedKeys])
    }

    private func client(_ replies: BrainReplies) -> HaClient {
        HaClient(Self.config, tokenProvider: { Self.bearer }, transport: { try await replies.next($0) })
    }

    // MARK: probe

    /// Only an answer Home Assistant delivered decides the verdict: 503/502 from the integration
    /// is "brain mode, but down"; a refused Home Assistant sign-in is `.signedOut`; anything else
    /// (no answer, a cancelled call, an unexpected status) is `.noAnswer`, never brain mode.
    @Test(arguments: [
        (ProbeScenario.reply(200), HaBrainProbe.present),
        (.reply(404), .notInstalled),
        (.reply(403), .notAllowed),
        (.reply(503), .unreachable),
        (.reply(502), .unreachable),
        (.reply(401), .signedOut),
        (.renewalRejected(400), .signedOut),
        (.renewalRejected(403), .signedOut),
        (.renewalRejected(500), .noAnswer),
        (.renewalUnreachable, .noAnswer),
        (.reply(500), .noAnswer),
        (.reply(400), .noAnswer),
        (.reply(409), .noAnswer),
        (.reply(429), .noAnswer),
        (.transport(.timedOut), .noAnswer),
        (.transport(.cannotConnectToHost), .noAnswer),
        (.transport(.notConnectedToInternet), .noAnswer),
        (.cancelled, .noAnswer),
    ])
    func probeMapsEachStatus(scenario: ProbeScenario, expected: HaBrainProbe) async throws {
        let replies = BrainReplies(scenario.replies)
        let probe = await scenario.client(replies).brainProbe()
        #expect(probe == expected)
        let sent = await replies.sent
        if scenario.reachesTransport {
            #expect(sent.map(\.httpMethod) == ["GET"])
            #expect(sent.first?.url?.absoluteString == "https://home.invalid/api/hearth_brain/snapshot?client=iphone",
                    "the probe names the iPhone, so the brain keeps clients.iphone.lastReadAt")
        } else {
            #expect(sent.isEmpty, "no request without a bearer")
        }
    }

    /// A failed snapshot read updates the verdict as the probe would have for the same answer
    /// (the fetch path reads the snapshot instead of probing first).
    @Test(arguments: [
        (ProbeScenario.reply(404), HaBrainProbe.notInstalled),
        (.reply(403), .notAllowed),
        (.reply(503), .unreachable),
        (.reply(502), .unreachable),
        (.reply(401), .signedOut),
        (.renewalRejected(400), .signedOut),
        (.renewalRejected(403), .signedOut),
        (.renewalRejected(500), .noAnswer),
        (.renewalUnreachable, .noAnswer),
        (.reply(500), .noAnswer),
        (.reply(400), .noAnswer),
        (.reply(409), .noAnswer),
        (.reply(429), .noAnswer),
        (.transport(.timedOut), .noAnswer),
        (.cancelled, .noAnswer),
    ])
    func snapshotFailureReadsAsTheProbe(scenario: ProbeScenario, expected: HaBrainProbe) async throws {
        let replies = BrainReplies(scenario.replies)
        do {
            _ = try await scenario.client(replies).brainSnapshotJson()
            Issue.record("expected a failure")
        } catch {
            #expect(HaClient.brainProbe(for: error) == expected)
        }
    }

    /// The snapshot read names the iPhone (`?client=iphone`), so the brain records
    /// `clients.iphone.lastReadAt` (QA RC-1).
    @Test func snapshotReadNamesTheIphone() async throws {
        let replies = BrainReplies([.status(200, "{}")])
        _ = try await client(replies).brainSnapshotJson()
        let sent = try #require(await replies.sent.first)
        #expect(sent.httpMethod == "GET")
        #expect(sent.url?.absoluteString == "https://home.invalid/api/hearth_brain/snapshot?client=iphone")
    }

    @Test func probeSendsTheBearer() async throws {
        let replies = BrainReplies([.status(200, "{}")])
        _ = await client(replies).brainProbe()
        #expect(await replies.sent.first?.value(forHTTPHeaderField: "Authorization") == "Bearer \(Self.bearer)")
    }

    @Test func probeNetworkFailureIsNoAnswerNotBrainMode() async {
        // A LAN-only Home Assistant off-network: nothing answered, so nothing is known about a brain.
        let replies = BrainReplies([.failure(URLError(.timedOut))])
        let probe = await client(replies).brainProbe()
        #expect(probe == .noAnswer)
        #expect(probe != .unreachable)
    }

    // MARK: snapshot

    @Test func snapshotReturnsTheBodyOn200() async throws {
        let body = #"{"phone":{"version":1}}"#
        let data = try await client(BrainReplies([.status(200, body)])).brainSnapshotJson()
        #expect(String(decoding: data, as: UTF8.self) == body)
    }

    @Test(arguments: [
        (403, HaBrainText.notAllowed),
        (404, HaBrainText.notInstalled),
        (503, HaBrainText.unreachable),
        (502, HaBrainText.brainError),
        (500, HaBrainText.brainError),
    ])
    func snapshotMapsEachRefusal(status: Int, message: String) async {
        let error = await thrown { try await client(BrainReplies([.status(status, "{}")])).brainSnapshotJson() }
        #expect(error == HaError(message, code: status))
        #expect(!message.contains(String(status)), "no HTTP code in the copy")
        #expect(!beaconNeedsSignIn(message), "a brain refusal is not a Home Assistant sign-in prompt")
    }

    @Test func snapshot401KeepsTheExistingHomeAssistantSignInPrompt() async {
        let error = await thrown { try await client(BrainReplies([.status(401, "{}")])).brainSnapshotJson() }
        #expect(error?.message == "Signed out: sign in again")
        #expect(beaconNeedsSignIn(error?.message))
    }

    // MARK: command

    @Test func commandSendsTheBrainsBodyShape() async throws {
        let replies = BrainReplies([.status(202, #"{"requestId":"\#(Self.requestId)"}"#)])
        _ = try await client(replies).brainCommand("snooze", requestId: Self.requestId.uppercased(), minutes: 15, deviceId: nil)
        let sent = try #require(await replies.sent.first)
        #expect(sent.httpMethod == "POST")
        #expect(sent.url?.absoluteString == "https://home.invalid/api/hearth_brain/command")
        #expect(sent.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let body = try #require(sent.httpBody)
        let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(Set(object.keys) == ["command", "source", "requestId", "minutes"])
        #expect(object["command"] as? String == "snooze")
        #expect(object["source"] as? String == "iphone")
        #expect(object["requestId"] as? String == Self.requestId, "request ids are lowercase on the wire")
        #expect(object["minutes"] as? Int == 15)
    }

    @Test func commandWithoutMinutesOmitsTheKey() async throws {
        let replies = BrainReplies([.status(202, #"{"requestId":"\#(Self.requestId)"}"#)])
        _ = try await client(replies).brainCommand("join", requestId: Self.requestId, minutes: nil, deviceId: nil)
        let body = try #require(await replies.sent.first?.httpBody)
        let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(Set(object.keys) == ["command", "source", "requestId"])
    }

    @Test(arguments: [
        (202, #"{"requestId":"0b7c6a52-3f0e-4c1a-9d6e-2a8f1e4b5c90"}"#,
         HaBrainCommandReply.accepted(requestId: "0b7c6a52-3f0e-4c1a-9d6e-2a8f1e4b5c90")),
        (409, #"{"error":"watch-only"}"#, .watchOnly),
        (409, #"{"error":"no-location"}"#, .noLocation),
        (409, #"{"error":"run-active"}"#, .refused("run-active")),
        (429, #"{"error":"Too many commands waiting; try again shortly"}"#, .tooMany),
        (400, #"{"error":"Invalid command"}"#, .refused("Invalid command")),
        (400, "not json", .refused(HaBrainText.commandRefused)),
    ])
    func commandMapsEachReply(status: Int, body: String, expected: HaBrainCommandReply) async throws {
        let reply = try await client(BrainReplies([.status(status, body)]))
            .brainCommand("accept", requestId: Self.requestId, minutes: nil, deviceId: nil)
        #expect(reply == expected)
    }

    @Test(arguments: [
        (403, HaBrainText.notAllowed),
        (404, HaBrainText.notInstalled),
        (503, HaBrainText.unreachable),
        (502, HaBrainText.brainError),
    ])
    func commandThrowsWhenThereIsNoBrainToAsk(status: Int, message: String) async {
        let error = await thrown {
            _ = try await client(BrainReplies([.status(status, "{}")]))
                .brainCommand("leave", requestId: Self.requestId, minutes: nil, deviceId: nil)
        }
        #expect(error == HaError(message, code: status))
    }

    @Test(arguments: [#"{}"#, #"{"requestId":"11111111-2222-4333-8444-555555555555"}"#, "not json"])
    func acceptedReplyMustEchoTheRequestId(body: String) async {
        let error = await thrown {
            _ = try await client(BrainReplies([.status(202, body)]))
                .brainCommand("join", requestId: Self.requestId, minutes: nil, deviceId: nil)
        }
        #expect(error == HaError(HaBrainText.brainError, code: 202))
    }

    /// The target the owner saw goes out exactly as the snapshot wrote it: a value is that value,
    /// null is "ChargePoint names none", a key left out is not checked.
    @Test func commandCarriesTheTargetTheOwnerSaw() async throws {
        let target = HaBrainTarget(phase: "ACCEPT_PENDING", stationIds: .value([101, 102]), deviceId: .value(102),
                                   port: .null, startMs: .unchecked)
        let replies = BrainReplies([.status(202, #"{"requestId":"\#(Self.requestId)"}"#)])
        _ = try await client(replies).brainCommand("accept", requestId: Self.requestId, minutes: nil, target: target, deviceId: nil)
        let body = try #require(await replies.sent.first?.httpBody)
        let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(Set(object.keys) == ["command", "source", "requestId", "target"])
        let sent = try #require(object["target"] as? [String: Any])
        #expect(Set(sent.keys) == ["phase", "stationIds", "deviceId", "port"], "startMs left out: not checked")
        #expect(sent["phase"] as? String == "ACCEPT_PENDING")
        #expect(sent["stationIds"] as? [Int] == [101, 102])
        #expect(sent["deviceId"] as? Int == 102)
        #expect(sent["port"] is NSNull, "null: ChargePoint names none")
    }

    /// Stop sends the snapshot's `stopTarget` as its target, copied exactly (brain 0.2.4).
    @Test func stopCarriesTheStopTargetCopiedExactly() async throws {
        let snapshot = Data(#"{"stopTarget":{"sessionId":4815162342,"extra":"kept"},"target":null}"#.utf8)
        let stop = try #require(HaBrainStopTarget(snapshot: snapshot))
        #expect(stop.sessionId == 4_815_162_342)
        let replies = BrainReplies([.status(202, #"{"requestId":"\#(Self.requestId)"}"#)])
        _ = try await client(replies).brainCommand("stop", requestId: Self.requestId, minutes: nil, stopTarget: stop, deviceId: nil)
        let body = try #require(await replies.sent.first?.httpBody)
        let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let sent = try #require(object["target"] as? [String: Any])
        #expect(Set(sent.keys) == ["sessionId", "extra"])
        #expect((sent["sessionId"] as? NSNumber)?.int64Value == 4_815_162_342)
        #expect(sent["extra"] as? String == "kept")
        let again = try JSONDecoder().decode(HaBrainStopTarget.self, from: JSONEncoder().encode(stop))
        #expect(again == stop)
    }

    @Test(arguments: [#"{}"#, #"{"stopTarget":null}"#, #"{"stopTarget":{}}"#, #"{"stopTarget":{"sessionId":"9"}}"#,
                      #"{"stopTarget":{"sessionId":true}}"#, #"{"stopTarget":{"sessionId":0}}"#, #"{"stopTarget":[9]}"#, "not json"])
    func anAbsentOrUnreadableStopTargetIsNone(json: String) {
        #expect(HaBrainStopTarget(snapshot: Data(json.utf8)) == nil)
    }

    @Test(arguments: [
        #"{"phase":"ACCEPT_PENDING","stationIds":[101,102],"deviceId":102,"port":1,"startMs":1796749140000}"#,
        #"{"phase":"PASS","stationIds":null,"deviceId":null,"port":null,"startMs":null}"#,
        #"{"phase":"WAITING","stationIds":[7]}"#,
    ])
    func targetIsCopiedExactly(json: String) throws {
        let target = try JSONDecoder().decode(HaBrainTarget.self, from: Data(json.utf8))
        let again = try JSONEncoder().encode(target)
        #expect(try Self.canonical(again) == Self.canonical(Data(json.utf8)))
        #expect(try JSONDecoder().decode(HaBrainTarget.self, from: again) == target)
    }

    @Test(arguments: [
        #"{"stationIds":[1]}"#, #"{"phase":"accept_pending","stationIds":[1]}"#, #"{"phase":7}"#,
        #"{"phase":"PASS","stationIds":[0]}"#, #"{"phase":"PASS","stationIds":[1.5]}"#, #"{"phase":"PASS","deviceId":-3}"#,
        #"{"phase":"PASS","port":"1"}"#, #"{"phase":"PASS","stationIds":"101"}"#,
        #"{"phase":"PASS","stationIds":[1],"extra":1}"#,
    ])
    func aTargetTheBrainWouldRefuseIsNotRead(json: String) {
        #expect(throws: (any Error).self) { try JSONDecoder().decode(HaBrainTarget.self, from: Data(json.utf8)) }
    }

    @Test func moreStationIdsThanTheBrainTakesIsNotRead() {
        let ids = (1...51).map(String.init).joined(separator: ",")
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(HaBrainTarget.self, from: Data(#"{"phase":"PASS","stationIds":[\#(ids)]}"#.utf8))
        }
    }

    @Test func commandRejectsABadRequestIdBeforeSending() async {
        let replies = BrainReplies([])
        let error = await thrown {
            _ = try await client(replies).brainCommand("join", requestId: "not-a-uuid", minutes: nil, deviceId: nil)
        }
        #expect(error != nil)
        #expect(await replies.sent.isEmpty)
    }

    // MARK: auth

    /// Review focus 2: an expired Home Assistant token is renewed once through `HaAuth`, and a
    /// failed renewal is the existing Home Assistant sign-in prompt (never a ChargePoint one).
    @Test func expiredTokenRefreshesOnce() async throws {
        let clock = BrainClock(100_000)
        let renewals = BrainRenewals(expiresAt: 300_000)
        let auth = HaAuth(renew: { _, _ in try await renewals.renew() }, nowMilliseconds: { clock.now() })
        let replies = BrainReplies([.status(200, "{}"), .status(200, "{}")])
        let client = HaClient(Self.config, auth: auth, transport: { try await replies.next($0) })
        _ = try await client.brainSnapshotJson()
        clock.set(300_001)
        _ = try await client.brainSnapshotJson()
        #expect(await renewals.count == 2, "one renewal per token lifetime")
        let bearers = await replies.sent.map { $0.value(forHTTPHeaderField: "Authorization") }
        #expect(bearers == ["Bearer access-1", "Bearer access-2"])
    }

    @Test func failedRefreshIsTheHomeAssistantSignInPrompt() async {
        let renewals = BrainRenewals(expiresAt: 300_000, failing: true)
        let auth = HaAuth(renew: { _, _ in try await renewals.renew() }, nowMilliseconds: { 100_000 })
        let replies = BrainReplies([])
        let client = HaClient(Self.config, auth: auth, transport: { try await replies.next($0) })
        let error = await thrown { try await client.brainSnapshotJson() }
        #expect(beaconNeedsSignIn(error?.message))
        #expect(await replies.sent.isEmpty)
    }

    @Test func a401RenewsTheBearerAndReadsOnceMore() async throws {
        let renewals = BrainRenewals(expiresAt: 10_000_000)
        let auth = HaAuth(renew: { _, _ in try await renewals.renew() }, nowMilliseconds: { 100_000 })
        let replies = BrainReplies([.status(401, "{}"), .status(200, "{}")])
        let client = HaClient(Self.config, auth: auth, transport: { try await replies.next($0) })
        _ = try await client.brainSnapshotJson()
        #expect(await renewals.count == 2)
        #expect(await replies.sent.map { $0.value(forHTTPHeaderField: "Authorization") } == ["Bearer access-1", "Bearer access-2"])
    }

    @Test func noTokenInAnyError() async {
        let statuses = [400, 401, 403, 404, 409, 413, 429, 500, 502, 503]
        for status in statuses {
            let body = #"{"error":"x"}"#
            for call in BrainCall.allCases {
                let error = await thrownAny { try await call.run(client(BrainReplies([.status(status, body)]))) }
                if let error {
                    #expect(!String(describing: error).contains(Self.bearer))
                    #expect(!friendlyError(error).contains(Self.bearer))
                }
            }
        }
    }
}

// MARK: - Fixtures

enum ProbeScenario: Sendable, CustomTestStringConvertible {
    case reply(Int)
    case transport(URLError.Code)
    case renewalRejected(Int)
    case renewalUnreachable
    case cancelled

    var testDescription: String {
        switch self {
        case .reply(let code): "HA answers \(code)"
        case .transport(let code): "no answer (\(code.rawValue))"
        case .renewalRejected(let code): "token renewal refused \(code)"
        case .renewalUnreachable: "token renewal unreachable"
        case .cancelled: "cancelled"
        }
    }

    var replies: [BrainReplies.Reply] {
        switch self {
        case .reply(let code): [.status(code, #"{"error":"x"}"#)]
        case .transport(let code): [.failure(URLError(code))]
        case .cancelled: [.failure(CancellationError())]
        case .renewalRejected, .renewalUnreachable: []
        }
    }

    var reachesTransport: Bool {
        switch self {
        case .reply, .transport, .cancelled: true
        case .renewalRejected, .renewalUnreachable: false
        }
    }

    func client(_ replies: BrainReplies) -> HaClient {
        let config = HaConfig(baseUrl: "https://home.invalid/", token: "", entityId: "", refreshToken: "inert-refresh")
        let transport: @Sendable (URLRequest) async throws -> (Data, URLResponse) = { try await replies.next($0) }
        switch self {
        case .renewalRejected(let code):
            // Home Assistant's own refusal, through the real token call.
            let body = #"{"error":"\#(code == 403 ? "access_denied" : "invalid_grant")"}"#
            let auth = HaAuth(renew: { try await HaAuth.renew($0, $1, transport: HaTokenFailureTests.reply(code, body)) },
                              nowMilliseconds: { 0 })
            return HaClient(config, auth: auth, transport: transport)
        case .renewalUnreachable:
            let auth = HaAuth(renew: { _, _ in throw URLError(.cannotConnectToHost) }, nowMilliseconds: { 0 })
            return HaClient(config, auth: auth, transport: transport)
        case .reply, .transport, .cancelled:
            return HaClient(config, tokenProvider: { "inert-bearer-7f3a" }, transport: transport)
        }
    }
}

private enum BrainCall: CaseIterable {
    case snapshot, command
    func run(_ client: HaClient) async throws {
        switch self {
        case .snapshot: _ = try await client.brainSnapshotJson()
        case .command: _ = try await client.brainCommand("join", requestId: "0b7c6a52-3f0e-4c1a-9d6e-2a8f1e4b5c90",
                                                         minutes: nil, deviceId: nil)
        }
    }
}

private func thrown(_ body: () async throws -> Void) async -> HaError? {
    do { try await body(); return nil } catch { return error as? HaError ?? HaError("not an HaError: \(error)") }
}

private func thrownAny(_ body: () async throws -> Void) async -> Error? {
    do { try await body(); return nil } catch { return error }
}

actor BrainReplies {
    enum Reply { case status(Int, String), failure(Error) }
    private var queue: [Reply]
    private(set) var sent: [URLRequest] = []
    init(_ replies: [Reply]) { queue = replies }
    func next(_ request: URLRequest) throws -> (Data, URLResponse) {
        sent.append(request)
        guard !queue.isEmpty else { throw URLError(.cannotConnectToHost) }
        switch queue.removeFirst() {
        case .failure(let error): throw error
        case .status(let code, let body):
            let response = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!
            return (Data(body.utf8), response)
        }
    }
}

private actor BrainRenewals {
    private let expiresAt: Double
    private let failing: Bool
    private(set) var count = 0
    init(expiresAt: Double, failing: Bool = false) { self.expiresAt = expiresAt; self.failing = failing }
    func renew() throws -> HaTokens {
        count += 1
        if failing { throw HaError("Signed out: sign in again", code: 400) }
        return HaTokens(access: "access-\(count)", expiresAt: expiresAt, refresh: nil)
    }
}

private final class BrainClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Double
    init(_ value: Double) { self.value = value }
    func now() -> Double { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ next: Double) { lock.lock(); defer { lock.unlock() }; value = next }
}
