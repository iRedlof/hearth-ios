import Foundation
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import HearthCore

/// A service call on several entities at once (All lights' All off and brightness), through a fake
/// transport: never a real Home Assistant.
@Suite("HaClient calls one service on several entities in one request")
struct HaClientServiceTests {
    private let config = HaConfig(baseUrl: "https://example.invalid", token: "", entityId: "", refreshToken: "inert")

    private func client(_ sent: ServiceRequests, status: Int = 200) -> HaClient {
        HaClient(config, tokenProvider: { "inert-access-token" }, transport: { request in
            await sent.add(request)
            return (Data("[]".utf8), HTTPURLResponse(url: request.url!, statusCode: status,
                                                     httpVersion: nil, headerFields: nil)!)
        })
    }

    private func body(_ request: URLRequest?) throws -> [String: Any] {
        let data = try #require(request?.httpBody)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func batchServiceBody() async throws {
        let sent = ServiceRequests()
        try await client(sent).callService(domain: "light", service: "turn_off", entityIds: ["light.a", "light.b"])
        let requests = await sent.values
        #expect(requests.count == 1)
        #expect(requests.first?.httpMethod == "POST")
        #expect(requests.first?.url?.path == "/api/services/light/turn_off")
        let json = try body(requests.first)
        #expect(json.count == 1)
        #expect(json["entity_id"] as? [String] == ["light.a", "light.b"])
    }

    @Test func batchServiceCarriesData() async throws {
        let sent = ServiceRequests()
        try await client(sent).callService(domain: "light", service: "turn_on", entityIds: ["light.a"],
                                           data: ["brightness_pct": 42])
        let json = try body(await sent.values.first)
        #expect(json["entity_id"] as? [String] == ["light.a"])
        #expect(json["brightness_pct"] as? Int == 42)
    }

    @Test func batchServiceRefusalThrows() async throws {
        let sent = ServiceRequests()
        await #expect(throws: HaError.self) {
            try await client(sent, status: 500).callService(domain: "light", service: "turn_off", entityIds: ["light.a"])
        }
    }

    /// The Arm key's action ends at that moment (QA-462).
    @Test("Whoever asks is told once its request has gone out, before the answer; one request, and only for that call", arguments: [true, false])
    func bodySent(asks: Bool) async throws {
        let sent = ServiceRequests(), told = ServiceRequests()
        let answer = HTTPURLResponse(url: try #require(URL(string: "https://example.invalid")), statusCode: 200, httpVersion: nil, headerFields: nil)!
        let client = HaClient(config, tokenProvider: { "inert-access-token" },
                              transport: { await sent.add($0); return (Data("[]".utf8), answer) },
                              reporting: { request, gone in gone(); await told.add(request); return (Data("[]".utf8), answer) })
        let (moments, tell) = AsyncStream<Void>.makeStream()
        let tells: @Sendable () -> Void = { tell.yield() }
        try await client.callService(domain: "alarm_control_panel", service: "alarm_arm_home", entityId: "alarm_control_panel.home",
                                     isAuthorized: { true }, bodySent: asks ? tells : nil)
        tell.finish()
        #expect(await moments.reduce(0) { count, _ in count + 1 } == (asks ? 1 : 0))
        #expect(await told.values.count == (asks ? 1 : 0))
        #expect(await sent.values.count == (asks ? 0 : 1))
    }

    @Test("Home Assistant answers an Arm with 401: one request in all, told once, never sent again")
    func bodySentThen401() async throws {
        let told = ServiceRequests()
        let refused = HTTPURLResponse(url: try #require(URL(string: "https://example.invalid")), statusCode: 401, httpVersion: nil, headerFields: nil)!
        let client = HaClient(config, tokenProvider: { "inert-access-token" }, transport: { await told.add($0); throw URLError(.unknown) },
                              reporting: { request, gone in gone(); await told.add(request); return (Data(), refused) })
        let (moments, tell) = AsyncStream<Void>.makeStream()
        await #expect(throws: (any Error).self) {
            try await client.callService(domain: "alarm_control_panel", service: "alarm_arm_home", entityId: "alarm_control_panel.home",
                                         isAuthorized: { true }, bodySent: { tell.yield() })
        }
        tell.finish()
        #expect(await moments.reduce(0) { count, _ in count + 1 } == 1)
        #expect(await told.values.count == 1)
    }

    @Test("A call that isn't allowed to leave is never told as gone")
    func bodySentRefused() async throws {
        let told = ServiceRequests()
        let client = HaClient(config, tokenProvider: { "inert-access-token" }, transport: { await told.add($0); throw URLError(.unknown) },
                              reporting: { request, gone in gone(); await told.add(request); throw URLError(.unknown) })
        await #expect(throws: HaError.self) {
            try await client.callService(domain: "alarm_control_panel", service: "alarm_arm_home", entityId: "alarm_control_panel.home",
                                         isAuthorized: { false }, bodySent: { Issue.record("it never left") })
        }
        #expect(await told.values.isEmpty)
    }
}

private actor ServiceRequests {
    var values: [URLRequest] = []
    func add(_ request: URLRequest) { values.append(request) }
}
