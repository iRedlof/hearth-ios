import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// QA-41: a ChargePoint command through Hearth Brain is sent within its deadline or never (F-61), and
/// once it may have left, no answer is unknown: its row is read, nothing is sent again.
@Suite struct CpBrainDispatchTests {
    private static let requestId = "0b7c6a52-3f0e-4c1a-9d6e-2a8f1e4b5c90"
    private static let config = HaConfig(baseUrl: "http://ha.test", token: "t", entityId: "")

    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var methods: [String] = []
        var posts: Int { lock.withLock { methods.filter { $0 == "POST" }.count } }
        var reads: Int { lock.withLock { methods.filter { $0 == "GET" }.count } }
        func add(_ method: String) { lock.withLock { methods.append(method) } }
    }

    /// The real `HaClient` and calls over a transport that records each request that leaves.
    private func calls(_ log: Log, post: @escaping @Sendable () throws -> Int, row: String?) -> CpBrainCommandCalls {
        let client = HaClient(Self.config, tokenProvider: { "t" }, transport: { request in
            log.add(request.httpMethod ?? "")
            let body: String, code: Int
            if request.httpMethod == "POST" {
                code = try post()
                body = #"{"requestId":"\#(Self.requestId)"}"#
            } else {
                code = 200
                body = row.map { #"{"requests":[{"id":"\#(Self.requestId)","outcome":"\#($0)"}]}"# } ?? #"{"requests":[]}"#
            }
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil))
            return (Data(body.utf8), response)
        })
        return CpBrainCommandCalls(client, instance: .production, install: "11111111-2222-4333-8444-555555555555")
    }

    /// A dispatch whose tap was `ago` seconds ago on the wall clock.
    private func dispatch(ago: TimeInterval) -> CpBrainDispatch {
        CpBrainDispatch(clock: WidgetDispatchClock(tap: Date(timeIntervalSinceNow: -ago)))
    }

    private func run(_ name: String, _ calls: CpBrainCommandCalls, ago: TimeInterval) async throws -> CpBrainCommandResult {
        let clock = VirtualClock()
        return await CpBrainCommandRun.run(try #require(CpBrainCommandRequest.action(name)), target: nil, requestId: Self.requestId,
                                           calls: calls, dispatch: dispatch(ago: ago), clock: { clock.now },
                                           sleep: { clock.advance($0) }, timer: { _ in try? await Task.sleep(for: .seconds(60)) })
    }

    @Test("Sixteen seconds after the tap nothing leaves, and the line says so",
          arguments: [("join", "Join wasn't sent"), ("leave", "Leave wasn't sent")])
    func late(_ name: String, _ line: String) async throws {
        let log = Log()
        #expect(try await run(name, calls(log, post: { 202 }, row: "finished"), ago: 16) == .failed(line))
        #expect(log.posts == 0)
        #expect(log.reads == 0, "known not sent: nothing to look for")
    }

    @Test("In time it is sent once")
    func inTime() async throws {
        let log = Log()
        #expect(try await run("join", calls(log, post: { 202 }, row: "finished"), ago: 1) == .done)
        #expect(log.posts == 1)
    }

    @Test("A join whose answer was lost is read, never re-sent, and never says it wasn't sent")
    func lostAnswer() async throws {
        let landed = Log()
        #expect(try await run("join", calls(landed, post: { throw URLError(.timedOut) }, row: "finished"), ago: 1) == .done)
        #expect(landed.posts == 1)
        let unseen = Log()
        let result = try await run("join", calls(unseen, post: { throw URLError(.networkConnectionLost) }, row: nil), ago: 1)
        #expect(result == .failed(CpBrainCommandText.timeout))
        #expect(cpConfirmSendEnd(result: result) == .unsettled, "unknown on the step, not a failure")
        #expect(unseen.posts == 1)
        #expect(unseen.reads > 1)
    }

    @Test("Allowed once and then stopped is unknown, not known unsent")
    func partlyLeft() {
        let clock = VirtualClock(), base = ContinuousClock().now
        let dispatch = CpBrainDispatch(clock: WidgetDispatchClock(tap: clock.now, now: { (clock.now, base) }, start: base))
        #expect(dispatch.mayLeave())
        clock.advance(20)
        #expect(!dispatch.mayLeave())
        #expect(!dispatch.neverLeft)
    }

    @Test("The words name the action, not the key (F-64)")
    func words() throws {
        for (name, line) in [("accept", "Accept wasn't sent"), ("snooze", "Snooze wasn't sent"),
                             ("still", "Keep charging wasn't sent"), ("done", "Done charging wasn't sent")] {
            #expect(CpBrainCommandText.notSent(try #require(CpBrainCommandRequest.action(name))) == line)
        }
    }

    private final class VirtualClock: @unchecked Sendable {
        private let lock = NSLock()
        private var value = Date(timeIntervalSince1970: 1_800_000_000)
        var now: Date { lock.withLock { value } }
        func advance(_ seconds: TimeInterval) { lock.withLock { value = value.addingTimeInterval(seconds) } }
    }
}
