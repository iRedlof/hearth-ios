import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import BrainCore

/// Supervisor discovery: the payload the `hearth_brain` integration is found by, sent to a stub
/// Supervisor over a real socket (the shared AsyncHTTPClient client), retried while the
/// Supervisor is not ready.
@Suite struct SupervisorDiscoveryTests {
    private static let token = "fake-supervisor-token-91c2"

    /// Records the waits instead of sleeping.
    final class Naps: @unchecked Sendable {
        private let lock = NSLock()
        private var kept: [Duration] = []
        var taken: [Duration] { lock.withLock { kept } }
        var sleep: SupervisorDiscovery.Sleep { { [self] d in lock.withLock { kept.append(d) } } }
    }

    private func discovery(port: UInt16, naps: Naps, logs: LogCapture, http: CpHTTPClient) async -> SupervisorDiscovery {
        let secrets = SecretRegistry()
        await secrets.add(credentials: [apiSecret, Self.token])
        let endpoint = URL(string: "http://127.0.0.1:\(port)/discovery")!
        return SupervisorDiscovery(
            endpoint: endpoint, token: Self.token,
            payload: .init(host: "abc12345-hearth-brain", port: 8099, secret: apiSecret),
            log: BrainLog(secrets: secrets, clock: WallClock(), sink: logs.sink),
            transport: SupervisorDiscovery.transport(over: http), sleep: naps.sleep)
    }

    @Test func publishesThePayloadWithTheSupervisorToken() async throws {
        let server = try LoopbackHTTPServer { _, _ in .init(status: 200, body: #"{"result":"ok","data":{"uuid":"x"}}"#) }
        defer { server.stop() }
        let naps = Naps()
        let logs = LogCapture()

        let published = try await withCpHTTP { http in
            await discovery(port: server.port, naps: naps, logs: logs, http: http).publish()
        }

        #expect(published)
        #expect(server.paths == ["/discovery"])
        let head = try #require(server.heads.first)
        #expect(head.hasPrefix("POST /discovery HTTP/1.1"))
        #expect(!head.contains(CpSignIn.userAgent), "the Supervisor is not sent ChargePoint's headers")
        #expect(!head.lowercased().contains("accept-language:"), "nor ChargePoint's Accept-Language")
        #expect(head.lowercased().contains("authorization: bearer \(Self.token)"))
        #expect(head.lowercased().contains("content-type: application/json"))
        let body = try #require(server.bodies.first)
        let json = try #require(try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any])
        #expect(Set(json.keys) == ["service", "config"])
        #expect(json["service"] as? String == "hearth_brain")
        let config = try #require(json["config"] as? [String: Any])
        #expect(Set(config.keys) == ["host", "port", "secret"])
        #expect(config["host"] as? String == "abc12345-hearth-brain")
        #expect(config["port"] as? Int == 8099)
        #expect(config["secret"] as? String == apiSecret)
        #expect(naps.taken.isEmpty)
        #expect(logs.lines.contains { $0.contains("discovery") })
        #expect(!logs.lines.joined().contains(apiSecret) && !logs.lines.joined().contains(Self.token))
    }

    @Test func retriesWithBackoffWhileTheSupervisorIsNotReady() async throws {
        let calls = Counter()
        let server = try LoopbackHTTPServer { _, _ in
            calls.next() <= 3 ? .init(status: 502, body: "starting") : .init(status: 200, body: #"{"result":"ok"}"#)
        }
        defer { server.stop() }
        let naps = Naps()
        let logs = LogCapture()

        let published = try await withCpHTTP { http in
            await discovery(port: server.port, naps: naps, logs: logs, http: http).publish()
        }

        #expect(published)
        #expect(server.paths.count == 4)
        #expect(naps.taken == [.seconds(1), .seconds(2), .seconds(4)])
        #expect(Set(server.bodies).count == 1, "every attempt sends the same payload")
        #expect(!logs.lines.joined().contains(apiSecret) && !logs.lines.joined().contains(Self.token))
    }

    @Test func unreachableSupervisorIsRetriedToo() async throws {
        let naps = Naps()
        let logs = LogCapture()
        let server = try LoopbackHTTPServer { _, _ in .init(status: 200) }
        let port = server.port
        server.stop() // nothing listens there now
        let (retried, published) = try await withCpHTTP { http in
            let task = Task { await discovery(port: port, naps: naps, logs: logs, http: http).publish() }
            let retried = await eventually { naps.taken.count >= 3 }
            task.cancel()
            return (retried, await task.value)
        }
        #expect(retried)
        #expect(published == false, "cancellation ends the retries")
        #expect(naps.taken.prefix(3) == [.seconds(1), .seconds(2), .seconds(4)])
    }

    @Test func backoffIsCapped() {
        let delays = (1...12).map { SupervisorDiscovery.backoff(attempt: $0) }
        #expect(delays.prefix(6) == [.seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(16), .seconds(32)])
        #expect(delays.dropFirst(6).allSatisfy { $0 == SupervisorDiscovery.longestBackoff })
    }

    @Test func refusedPayloadIsNotRetried() async throws {
        let server = try LoopbackHTTPServer { _, _ in .init(status: 400, body: #"{"result":"error"}"#) }
        defer { server.stop() }
        let naps = Naps()
        let logs = LogCapture()

        let published = try await withCpHTTP { http in
            await discovery(port: server.port, naps: naps, logs: logs, http: http).publish()
        }
        #expect(published == false)
        #expect(server.paths.count == 1)
        #expect(naps.taken.isEmpty)
        #expect(logs.lines.contains { $0.contains("[ERROR]") })
    }

    @Test func environmentWithoutTokenSkipsDiscovery() async throws {
        let log = BrainLog(secrets: SecretRegistry(), clock: WallClock(), sink: { _ in })
        try await withCpHTTP { http in
            #expect(SupervisorDiscovery.fromEnvironment([:], host: "h", secret: apiSecret, http: http, log: log) == nil)
            #expect(SupervisorDiscovery.fromEnvironment(["SUPERVISOR_TOKEN": ""], host: "h", secret: apiSecret,
                                                        http: http, log: log) == nil)
            let found = SupervisorDiscovery.fromEnvironment(["SUPERVISOR_TOKEN": "t"], host: "h", secret: apiSecret,
                                                            http: http, log: log)
            #expect(found?.endpoint.absoluteString == "http://supervisor/discovery")
            #expect(found?.payload == .init(host: "h", port: 8099, secret: apiSecret))
        }
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    /// 1, 2, 3, ...
    func next() -> Int { lock.withLock { value += 1; return value } }
}
