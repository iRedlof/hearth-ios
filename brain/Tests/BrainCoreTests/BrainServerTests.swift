import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif
import AsyncHTTPClient
import HearthCore
import Testing
@testable import BrainCore

/// The whole executable minus `main.swift`: runtime loop, command queue, HTTP server and
/// discovery under one service group, stopped by a (test-injected) SIGTERM.
@Suite struct BrainServerTests {
    /// A SIGTERM the test sends. Like the real one, `wait()` also returns when cancelled.
    final class ManualSignal: ShutdownSignal, @unchecked Sendable {
        private let lock = NSLock()
        private var fired = false
        private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]

        func fire() {
            let ready = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
                fired = true
                defer { waiters = [:] }
                return Array(waiters.values)
            }
            ready.forEach { $0.resume() }
        }

        func wait() async {
            let id = UUID()
            await withTaskCancellationHandler {
                await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
                    let now = lock.withLock { () -> Bool in
                        if fired || Task.isCancelled { return true }
                        waiters[id] = waiter
                        return false
                    }
                    if now { waiter.resume() }
                }
            } onCancel: {
                lock.withLock { waiters.removeValue(forKey: id) }?.resume()
            }
        }
    }

    /// The port the server reports once it listens.
    final class Port: @unchecked Sendable {
        private let lock = NSLock()
        private var kept: Int?
        var value: Int? { lock.withLock { kept } }
        func set(_ port: Int) { lock.withLock { kept = port } }
    }

    /// The settings every server test runs with: loopback on a free port, and shutdown graces
    /// sized for a loaded CI runner (QA-46). With production's 8 s + 1 s, a runner where each test
    /// took ~80 s overran the graceful stop, and ServiceLifecycle's cancellation timeout then
    /// `fatalError`ed and took the whole test process down. Production's own graces are pinned by
    /// `shutdownFitsTheSupervisorsTenSeconds`.
    static func loopback(idleTimeout: Duration = BrainServerSettings().idleTimeout) -> BrainServerSettings {
        BrainServerSettings(host: "127.0.0.1", port: 0, shutdownGrace: .seconds(60),
                            cancellationGrace: .seconds(60), idleTimeout: idleTimeout)
    }

    /// How long a test waits for a stop before failing as hung: above the test graces, so
    /// ServiceLifecycle's own escalation always comes first. A hang guard, never a budget.
    static let hangBound: Double = 150

    /// Whether the peer closed `fd` (EOF) within `limit`, polled without blocking a thread.
    static func closedByPeer(_ fd: Int32, before limit: Duration) async -> Bool {
        let deadline = ContinuousClock.now + limit
        while ContinuousClock.now < deadline {
            var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            if poll(&poller, 1, 0) == 1 {
                var byte: UInt8 = 0
                return read(fd, &byte, 1) == 0
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    private func send(_ method: String, _ path: String, port: Int, body: [String: Any]? = nil,
                      bearer: String? = apiSecret) async throws -> (Int, Data) {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
        request.httpMethod = method
        if let bearer { request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    @Test func sigtermStopsEverythingAndExitsZero() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        await h.secrets.add(credentials: [apiSecret])
        let supervisor = try LoopbackHTTPServer { _, _ in .init(status: 200, body: #"{"result":"ok"}"#) }
        defer { supervisor.stop() }
        let logs = LogCapture()
        let log = BrainLog(secrets: h.secrets, clock: h.clock, sink: logs.sink)
        let http = CpHTTPClient()
        let discovery = SupervisorDiscovery(
            endpoint: URL(string: "http://127.0.0.1:\(supervisor.port)/discovery")!, token: "fake-token",
            payload: .init(host: "brain", port: 8099, secret: apiSecret), log: log,
            transport: SupervisorDiscovery.transport(over: http))
        let signal = ManualSignal()
        let port = Port()
        let server = BrainServer(
            host: try await h.singleHost(), secret: apiSecret, log: log, timeZone: losAngeles,
            settings: Self.loopback(), discovery: discovery, http: http,
            signal: signal, onListening: { port.set($0) })

        let running = Task { await server.run() }
        #expect(await eventually { port.value != nil })
        let live = try #require(port.value)
        #expect(live > 0)

        let (healthStatus, _) = try await send("GET", "/v1/health", port: live, bearer: nil)
        #expect(healthStatus == 200)
        let (unauthorized, _) = try await send("GET", "/v1/snapshot", port: live, bearer: nil)
        #expect(unauthorized == 401)
        let id = UUID()
        let (accepted, _) = try await send("POST", "/v1/command", port: live,
                                           body: ["command": "signIn", "source": "dashboard", "requestId": id.uuidString])
        #expect(accepted == 202)
        #expect(await eventually { (try? await h.store.requests(filter: "finished", limit: 5))?.first?.id == id })
        #expect(await eventually { supervisor.paths == ["/discovery"] }, "discovery published once")
        #expect(await eventually { h.clock.sleeperCount == 1 }, "the runtime loop is asleep between ticks")

        signal.fire()
        let code = try await withTimeout(seconds: Self.hangBound) { await running.value }
        #expect(code == 0)
        #expect(h.logs.lines.contains { $0.contains("Hearth Brain loop stopped") })
        #expect(h.clock.sleeperCount == 0, "no task is left waiting on the clock")
        #expect(logs.lines.contains { $0.contains("stopped") })
        await #expect(throws: (any Error).self) { _ = try await send("GET", "/v1/health", port: live, bearer: nil) }
        // Everything the store holds is readable and consistent after the stop.
        #expect(try await h.store.requests(filter: nil, limit: 5).count == 1)
        #expect(!(h.logs.lines + logs.lines).joined().contains(apiSecret))
    }

    @Test func aStopShutsTheChargePointHTTPClientDownAfterTheRuntimeLoop() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        let http = CpHTTPClient()
        let signal = ManualSignal()
        let port = Port()
        // One capture for the runtime's lines and the server's, in the order they were logged.
        let server = BrainServer(
            host: try await h.singleHost(), secret: apiSecret,
            log: BrainLog(secrets: h.secrets, clock: h.clock, sink: h.logs.sink), timeZone: losAngeles,
            settings: Self.loopback(), discovery: nil, http: http,
            signal: signal, onListening: { port.set($0) })
        let running = Task { await server.run() }
        #expect(await eventually { port.value != nil })
        #expect(await eventually { h.clock.sleeperCount == 1 }, "the runtime loop is running")

        signal.fire()
        #expect(try await withTimeout(seconds: Self.hangBound) { await running.value } == 0)

        let lines = h.logs.lines
        let loopStopped = try #require(lines.firstIndex { $0.contains("Hearth Brain loop stopped") })
        let clientDown = try #require(lines.firstIndex { $0.contains("ChargePoint HTTP client shut down") })
        #expect(loopStopped < clientDown, "the client outlives every ChargePoint caller")
        // A second shutdown is refused only when the stop already shut the client down.
        do {
            try await http.shutdown()
            Issue.record("the stop left the ChargePoint HTTP client running")
        } catch {
            #expect(error as? HTTPClientError == .alreadyShutdown)
        }
    }

    @Test func theRunningServerSendsPushesAndItsStopShutsAPNsDown() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        try await h.setUpPushes([PushFixtures.device()])
        let signal = ManualSignal()
        let port = Port()
        let server = BrainServer(
            host: try await h.singleHost(), secret: apiSecret,
            log: BrainLog(secrets: h.secrets, clock: h.clock, sink: h.logs.sink), timeZone: losAngeles,
            settings: Self.loopback(), discovery: nil, http: CpHTTPClient(),
            signal: signal, onListening: { port.set($0) })
        let running = Task { await server.run() }
        #expect(await eventually { port.value != nil })

        let alert = CpAlertContent(title: "Your turn", body: "Accept it in the app.", id: "cp.offer")
        await h.runtime.pushes.enqueue(.alert(alert, timeSensitive: true), for: PushFixtures.deviceA)
        let apns = h.apns
        #expect(await eventually { apns.sent.count == 1 }, "the push service sends what is queued")

        signal.fire()
        #expect(try await withTimeout(seconds: Self.hangBound) { await running.value } == 0)
        #expect(apns.shutdownCount == 1, "the APNs client is shut down at the stop")
    }

    @Test func idleConnectionsAreClosed() async throws {
        let h = try await RuntimeHarness.make(synced: false)
        defer { h.cleanup() }
        let signal = ManualSignal()
        let port = Port()
        let server = BrainServer(
            host: try await h.singleHost(), secret: apiSecret,
            log: BrainLog(secrets: h.secrets, clock: h.clock, sink: { _ in }), timeZone: losAngeles,
            settings: Self.loopback(idleTimeout: .seconds(1)), discovery: nil,
            http: CpHTTPClient(), signal: signal, onListening: { port.set($0) })
        let running = Task { await server.run() }
        #expect(await eventually { port.value != nil })
        let fd = try LoopbackHTTPServer.connectIdle(port: UInt16(try #require(port.value)))
        defer { LoopbackHTTPServer.closeIdle(fd) }
        // Closed while the server still runs (the stop below cannot be the cause), and before the
        // 30 s production default could have fired, so it is the configured 1 s timer. QA-46: no
        // longer a 4 s stopwatch, nor a blocking 5 s poll() on a cooperative-pool thread.
        #expect(await Self.closedByPeer(fd, before: .seconds(25)), "the idle connection was closed by the server")
        signal.fire()
        #expect(try await withTimeout(seconds: Self.hangBound) { await running.value } == 0)
    }

    @Test func shutdownFitsTheSupervisorsTenSeconds() {
        let settings = BrainServerSettings()
        #expect(settings.shutdownGrace + settings.cancellationGrace < .seconds(10))
        #expect(settings.idleTimeout == .seconds(30))
    }

    @Test func signalBeforeTheServerStartsStillExitsZero() async throws {
        let h = try await RuntimeHarness.make(synced: false)
        defer { h.cleanup() }
        let signal = ManualSignal()
        signal.fire()
        let server = BrainServer(
            host: try await h.singleHost(), secret: apiSecret,
            log: BrainLog(secrets: h.secrets, clock: h.clock, sink: { _ in }), timeZone: losAngeles,
            settings: Self.loopback(), discovery: nil, http: CpHTTPClient(),
            signal: signal)
        // A hang, not a slow start, is what this catches (`hangBound` is not a budget): on a loaded
        // CI runner, with the whole suite in parallel, starting and stopping the group came near 10 s.
        let code = try await withTimeout(seconds: Self.hangBound) { await server.run() }
        #expect(code == 0)
        #expect(h.clock.sleeperCount == 0)
    }
}

struct TimedOut: Error {}

/// `body`'s result, or `TimedOut` after `seconds` of real time (so a hung shutdown fails the test
/// instead of hanging the suite).
func withTimeout<T: Sendable>(seconds: Double, _ body: @escaping @Sendable () async -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T?.self) { group in
        group.addTask { await body() }
        group.addTask {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            return nil
        }
        defer { group.cancelAll() }
        guard let first = try await group.next(), let value = first else { throw TimedOut() }
        return value
    }
}
