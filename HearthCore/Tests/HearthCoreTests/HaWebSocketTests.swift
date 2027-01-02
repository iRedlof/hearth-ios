import Foundation
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import HearthCore

private let entities = "config/entity_registry/list_for_display"
private let devices = "config/device_registry/list"
private let wsURL = URL(string: "wss://ha.example:8123/api/websocket")!
/// For a read that gets its answer: how busy the Mac is decides less then.
private let patientTimeout = Duration.seconds(60)
/// For a read that gets none, and must end by itself.
private let fastTimeout = Duration.milliseconds(200)

@Suite struct HaWebSocketTests {
    @Test func url() {
        #expect(haWebSocketURL("https://ha.example:8123/")?.absoluteString == "wss://ha.example:8123/api/websocket")
        #expect(haWebSocketURL("http://homeassistant.local:8123")?.absoluteString
            == "ws://homeassistant.local:8123/api/websocket")
        #expect(haWebSocketURL("ftp://ha.example") == nil)
    }

    @Test func authThenCommandsInOrder() async throws {
        let socket = ScriptedSocket([
            #"{"type":"auth_required","ha_version":"2026.12.0"}"#, #"{"type":"auth_ok"}"#,
            #"{"id":1,"type":"result","success":true,"result":[]}"#,
            #"{"id":2,"type":"result","success":true,"result":[]}"#,
        ])
        _ = try await client(socket).results([entities, devices])
        #expect(try socket.sentJSON() == [
            try canonical(#"{"type":"auth","access_token":"t"}"#),
            try canonical(#"{"id":1,"type":"\#(entities)"}"#),
            try canonical(#"{"id":2,"type":"\#(devices)"}"#),
        ])
        #expect(socket.isClosed)
    }

    @Test func resultsMatchedById() async throws {
        let deviceFrame = #"{"id":2,"type":"result","success":true,"result":[{"id":"dev1","name":"Hub"}]}"#
        let socket = ScriptedSocket([
            #"{"type":"auth_required"}"#, #"{"type":"auth_ok"}"#, deviceFrame,
            #"{"id":1,"type":"result","success":true,"result":{"entities":[{"ei":"light.desk"}]}}"#,
        ])
        let results = try await client(socket).results([entities, devices])
        #expect(try resultJSON(results[entities]) == canonical(#"{"entities":[{"ei":"light.desk"}]}"#))
        #expect(results[devices] == Data(deviceFrame.utf8), "the reply frame's own bytes, never re-encoded")
        #expect(results.count == 2)
        #expect(socket.isClosed)
    }

    @Test func ignoresOtherMessagesAndUnknownIds() async throws {
        let socket = ScriptedSocket([
            #"{"type":"auth_required"}"#, "not json", #"{"type":"auth_ok"}"#,
            #"{"id":1,"type":"event","event":{"a":1}}"#,
            #"{"id":99,"type":"result","success":true,"result":"stray"}"#,
            #"{"id":"1","type":"result","success":true,"result":"string id"}"#,
            #"{"id":true,"type":"result","success":true,"result":"boolean id"}"#,
            #"{"type":"pong"}"#,
            #"{"id":1,"type":"result","success":true,"result":["only"]}"#,
        ])
        let results = try await client(socket).results([entities])
        #expect(try resultJSON(results[entities]) == canonical(#"["only"]"#))
        #expect(results.count == 1)
    }

    @Test func authInvalidRunsTheRejectedHook() async throws {
        let socket = ScriptedSocket([#"{"type":"auth_required"}"#, #"{"type":"auth_invalid","message":"Invalid"}"#])
        let hook = Counter()
        let rejecting = HaWebSocketClient(url: wsURL, token: { "t" }, rejected: {
            await hook.increment()
            return HaError("rejected by hook")
        }, connect: { _ in socket }, timeout: patientTimeout)
        await #expect(throws: HaError("rejected by hook")) { _ = try await rejecting.results([entities, devices]) }
        #expect(await hook.value == 1)
        #expect(socket.isClosed)
        #expect(try socket.sentJSON() == [canonical(#"{"type":"auth","access_token":"t"}"#)])
    }

    @Test func authInvalidSignsOut() async throws {
        let renewals = Counter()
        let auth = HaAuth(renew: { _, _ in
            HaTokens(access: "access-\(await renewals.increment())", expiresAt: 10_000_000, refresh: nil)
        }, nowMilliseconds: { 100_000 })
        let config = HaConfig(baseUrl: "https://fixture.invalid", token: "", entityId: "", refreshToken: "inert")
        let rest = HaClient(config, auth: auth, transport: { _ in throw URLError(.notConnectedToInternet) })
        let socket = ScriptedSocket([#"{"type":"auth_required"}"#, #"{"type":"auth_invalid"}"#])
        let wired = HaWebSocketClient(config, rest: rest, connect: { _ in socket }, timeout: patientTimeout)
        await #expect(throws: HaError("Signed out: sign in again", code: 401)) {
            _ = try await wired.results([entities, devices])
        }
        #expect(try socket.sentJSON() == [canonical(#"{"type":"auth","access_token":"access-1"}"#)])
        #expect(try await rest.bearerToken() == "access-2", "the rejected access token was forgotten")
        #expect(socket.isClosed)
    }

    @Test func authInvalidWithLongLivedTokenRejectsTheToken() async throws {
        let config = HaConfig(baseUrl: "https://fixture.invalid", token: "long-lived", entityId: "")
        let rest = HaClient(config, auth: HaAuth(), transport: { _ in throw URLError(.notConnectedToInternet) })
        let socket = ScriptedSocket([#"{"type":"auth_required"}"#, #"{"type":"auth_invalid"}"#])
        let wired = HaWebSocketClient(config, rest: rest, connect: { _ in socket }, timeout: patientTimeout)
        await #expect(throws: HaError("Sign-in rejected: check the token", code: 401)) {
            _ = try await wired.results([entities])
        }
        #expect(try socket.sentJSON() == [canonical(#"{"type":"auth","access_token":"long-lived"}"#)])
        #expect(socket.isClosed)
    }

    @Test func refusedCommandNamesIt() async {
        let socket = ScriptedSocket([
            #"{"type":"auth_required"}"#, #"{"type":"auth_ok"}"#,
            #"{"id":1,"type":"result","success":false,"error":{"code":"unauthorized","message":"Unauthorized"}}"#,
        ])
        await #expect(throws: HaError("Home Assistant refused config/entity_registry/list_for_display: Unauthorized")) {
            _ = try await client(socket).results([entities, devices])
        }
        #expect(socket.isClosed)
    }

    @Test func timesOut() async {
        let socket = ScriptedSocket([#"{"type":"auth_required"}"#, #"{"type":"auth_ok"}"#])
        let started = ContinuousClock.now
        let error = await #expect(throws: URLError.self) {
            _ = try await client(socket, timeout: fastTimeout).results([entities, devices])
        }
        #expect(error?.code == .timedOut)
        #expect(ContinuousClock.now - started < .seconds(5))
        #expect(socket.isClosed)
    }

    @Test func slowBearerTimesOutWithoutASocket() async {
        let opened = ScriptedSocket([])
        let stalled = HaWebSocketClient(url: wsURL, token: {
            try await Task.sleep(for: .seconds(3600))
            return "t"
        }, rejected: { HaError("unused") }, connect: { _ in opened.markOpened() }, timeout: fastTimeout)
        let started = ContinuousClock.now
        let error = await #expect(throws: URLError.self) { _ = try await stalled.results([entities]) }
        #expect(error?.code == .timedOut)
        #expect(ContinuousClock.now - started < .seconds(5))
        #expect(!opened.wasOpened)
    }

    @Test func cancellationClosesTheSocket() async {
        let socket = ScriptedSocket([#"{"type":"auth_required"}"#])
        let read = Task { try await client(socket).results([entities]) }
        await socket.waitUntilReceiving()
        read.cancel()
        _ = await read.result
        #expect(socket.isClosed)
    }

    @Test func tokenFailureOpensNoSocket() async {
        let opened = ScriptedSocket([])
        let failing = HaWebSocketClient(url: wsURL, token: { throw HaError("Signed out: sign in again") },
                                        rejected: { HaError("unused") },
                                        connect: { _ in opened.markOpened() }, timeout: patientTimeout)
        await #expect(throws: HaError("Signed out: sign in again")) { _ = try await failing.results([entities]) }
        #expect(!opened.wasOpened)
    }

    @Test func bearerTokenIsTheLongLivedToken() async throws {
        let config = HaConfig(baseUrl: "https://fixture.invalid", token: "long-lived", entityId: "")
        #expect(try await HaClient(config).bearerToken() == "long-lived")
    }

    #if canImport(Darwin)
    /// The live task's limit, not the constant: without it every registry read fails at 1 MiB.
    /// Loopback discard port, closed at once; nothing real is contacted.
    @Test func transportAllowsLargeRegistry() throws {
        let socket = HaURLSessionSocket(url: try #require(URL(string: "ws://127.0.0.1:9/api/websocket")))
        defer { socket.close() }
        #expect(socket.taskMaximumMessageSize >= 16 * 1024 * 1024)
        #expect(socket.taskMaximumMessageSize == haWebSocketMaxMessageBytes)
    }
    #endif
}

private func client(_ socket: ScriptedSocket, timeout: Duration = patientTimeout) -> HaWebSocketClient {
    HaWebSocketClient(url: wsURL, token: { "t" }, rejected: { HaError("Signed out: sign in again") },
                      connect: { _ in socket }, timeout: timeout)
}

private actor Counter {
    private(set) var value = 0
    @discardableResult func increment() -> Int { value += 1; return value }
}

/// The `result` value of a returned reply frame, canonical (decoded here, in the test only).
private func resultJSON(_ frame: Data?) throws -> String {
    let bytes = try #require(frame)
    let envelope = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    let result = try #require(envelope["result"])
    let sorted = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .fragmentsAllowed])
    return String(decoding: sorted, as: UTF8.self)
}

/// `data` re-encoded with sorted keys, so JSON compares by value on every platform.
private func canonical(_ data: Data?) throws -> String {
    let object = try JSONSerialization.jsonObject(with: try #require(data), options: .fragmentsAllowed)
    let sorted = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .fragmentsAllowed])
    return String(decoding: sorted, as: UTF8.self)
}

private func canonical(_ text: String) throws -> String { try canonical(Data(text.utf8)) }

/// Replays `incoming` in order; once empty, `receive` waits until `close()`, as a real socket does.
/// Shared with `HaRegistryTests`.
final class ScriptedSocket: HaWebSocketTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var incoming: [String]
    private var sent: [String] = []
    private var closed = false
    private var opened = false
    private var waiter: CheckedContinuation<String, any Error>?
    private var receivingWaiters: [CheckedContinuation<Void, Never>] = []

    init(_ incoming: [String]) { self.incoming = incoming }

    var isClosed: Bool { locked { closed } }
    var wasOpened: Bool { locked { opened } }

    func markOpened() -> ScriptedSocket { locked { opened = true }; return self }

    func sentJSON() throws -> [String] { try locked { sent }.map(canonical) }

    /// Resumes once `receive` is parked with nothing left to replay.
    func waitUntilReceiving() async {
        await withCheckedContinuation { continuation in
            let ready = locked { () -> Bool in
                if waiter != nil { return true }
                receivingWaiters.append(continuation)
                return false
            }
            if ready { continuation.resume() }
        }
    }

    func send(_ text: String) async throws {
        try locked {
            guard !closed else { throw URLError(.cancelled) }
            sent.append(text)
        }
    }

    func receive() async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let next = locked { () -> Result<String, any Error>? in
                if closed { return .failure(URLError(.cancelled)) }
                if !incoming.isEmpty { return .success(incoming.removeFirst()) }
                waiter = continuation
                return nil
            }
            if let next { continuation.resume(with: next) } else { wakeReceivingWaiters() }
        }
    }

    func close() {
        let parked = locked { () -> CheckedContinuation<String, any Error>? in
            closed = true
            defer { waiter = nil }
            return waiter
        }
        parked?.resume(throwing: URLError(.cancelled))
    }

    private func wakeReceivingWaiters() {
        let waiting = locked { () -> [CheckedContinuation<Void, Never>] in
            defer { receivingWaiters = [] }
            return receivingWaiters
        }
        waiting.forEach { $0.resume() }
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }
        return try body()
    }
}
