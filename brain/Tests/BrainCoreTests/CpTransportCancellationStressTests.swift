import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import BrainCore

/// Cancellation under load (ruling R20): Linux CI once crashed inside FoundationNetworking when a
/// ChargePoint call was cancelled (`URLSessionTask.cancel()`, "Trying to access a behaviour for a
/// task that in not in the registry"). 200 calls against the loopback server, each cancelled at a
/// seeded random point (before it starts, while it waits for a connection, while the server
/// holds the head, or while the body trickles in). The process must not crash, every call must
/// return with either its reply (it finished first) or `CancellationError`, and a call the
/// server never answers (`/held`) must end on its cancel: `CancellationError`, not the
/// transport's 30 s deadline. That is the "promptly after its cancel" proof as an ordering (the
/// cancel came before any reply existed), not a wall-clock budget (QA-46: the old 5 s budget on
/// the slowest return failed on loaded runners).
@Suite(.serialized, .timeLimit(.minutes(2))) struct CpTransportCancellationStressTests {
    static let calls = 200
    /// Calls in flight at once: above AsyncHTTPClient's 8 connections per host, so some are
    /// cancelled while they wait in the client's queue for a connection.
    static let concurrency = 12
    static let seed: UInt64 = 0x4845_4152_5448_0001
    /// The latest a cancel may land, in microseconds after the call starts.
    static let latestCancelMicros: UInt64 = 40_000

    private static let paths = ["/fast", "/slow-head", "/trickle", "/held"]
    /// The body length each answered path replies with (`/held` never replies).
    private static let bodyLength = ["/fast": 2, "/slow-head": 2, "/trickle": 8]

    private struct Planned: Sendable {
        let path: String
        let cancelAfter: Duration
    }

    private enum Outcome: Sendable {
        case replied(path: String, bytes: Int), cancelled(path: String), failed(String)
    }

    private static func plan() -> [Planned] {
        var random = SplitMix64(seed: seed)
        return (0..<calls).map { _ in
            let path = paths[Int(random.next() % UInt64(paths.count))]
            // One call in eight is cancelled before it can start.
            let micros = random.next() % 8 == 0 ? 0 : random.next() % latestCancelMicros
            return Planned(path: path, cancelAfter: .microseconds(Int64(micros)))
        }
    }

    private static func request(_ port: UInt16, _ path: String) -> URLRequest {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
        request.httpMethod = "POST"
        request.httpBody = Data(#"{"stress":true}"#.utf8)
        return request
    }

    /// Starts the call, cancels it after `planned.cancelAfter`, and waits for it to return.
    private static func cancelledCall(_ transport: @escaping @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse), port: UInt16,
                                      _ planned: Planned) async -> (Outcome, Duration) {
        let request = request(port, planned.path)
        let call = Task { try await transport(request) }
        if planned.cancelAfter > .zero {
            do { try await Task.sleep(for: planned.cancelAfter) } catch { /* the test itself was cancelled */ }
        }
        call.cancel()
        let cancelledAt = ContinuousClock.now
        let result = await call.result
        let lag = ContinuousClock.now - cancelledAt
        switch result {
        case .success(let (data, _)): return (.replied(path: planned.path, bytes: data.count), lag)
        case .failure(let error as CancellationError): _ = error; return (.cancelled(path: planned.path), lag)
        case .failure(let error): return (.failed("\(type(of: error)): \(error)"), lag)
        }
    }

    @Test func twoHundredRandomlyCancelledCallsAllReturn() async throws {
        let server = try LoopbackHTTPServer(concurrent: true) { path, _ in
            switch path {
            case "/slow-head": .init(status: 200, body: "{}", delay: 0.02)
            case "/trickle": .init(status: 200, body: String(repeating: "a", count: 8), trickle: 0.003)
            case "/held": .init(status: 200, holdUntilHangUp: true)
            default: .init(status: 200, body: "{}")
            }
        }
        defer { server.stop() }
        let port = server.port
        let plan = Self.plan()

        let (outcomes, slowest) = try await withCpHTTP { http in
            let transport = cpNoRedirectTransport(http)
            var outcomes: [Outcome] = []
            var slowest: Duration = .zero
            for batch in stride(from: 0, to: plan.count, by: Self.concurrency) {
                let calls = plan[batch..<min(batch + Self.concurrency, plan.count)]
                await withTaskGroup(of: (Outcome, Duration).self) { group in
                    for planned in calls {
                        group.addTask { await Self.cancelledCall(transport, port: port, planned) }
                    }
                    for await (outcome, lag) in group {
                        outcomes.append(outcome)
                        slowest = max(slowest, lag)
                    }
                }
            }
            return (outcomes, slowest)
        }

        #expect(outcomes.count == Self.calls, "every call returned")
        let failures = outcomes.compactMap { if case .failed(let text) = $0 { text } else { nil } }
        #expect(failures.isEmpty, "a cancelled call ends with its reply or CancellationError: \(failures.prefix(3))")
        let cancelledPaths = outcomes.compactMap { if case .cancelled(let path) = $0 { path } else { nil } }
        let replies = outcomes.compactMap { if case .replied(let path, let bytes) = $0 { (path, bytes) } else { nil } }
        let short = replies.filter { Self.bodyLength[$0.0] != $0.1 }
        #expect(short.isEmpty, "a call that replied has its whole body: \(short.prefix(3))")
        // The cancels land while calls are in flight: every call the server held ended on its
        // cancel, the only way it could end (the seeded plan fixes how many there are).
        let held = plan.filter { $0.path == "/held" }.count
        #expect(held >= Self.calls / 8, "the plan holds enough calls (\(held))")
        #expect(cancelledPaths.filter { $0 == "/held" }.count == held, "every held call ended on its cancel")
        #expect(!replies.contains { $0.0 == "/held" })
        // One line in the CI log, the evidence that the run covered both outcomes. The slowest
        // return is reported, not judged: on a loaded runner it measures the runner.
        print("Cancellation stress: \(outcomes.count) returned, \(cancelledPaths.count) cancelled "
            + "(\(held) held), \(replies.count) replied, \(failures.count) failed; slowest return \(slowest)")
    }
}

/// A small seeded generator (SplitMix64), so the cancel points are the same on every run.
struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
