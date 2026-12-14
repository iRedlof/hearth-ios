import Foundation
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import HearthCore

private let entities = "config/entity_registry/list_for_display"
private let devices = "config/device_registry/list"
private let wsURL = URL(string: "wss://ha.example:8123/api/websocket")!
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
        let socket = ScriptedSocket([
            #"{"type":"auth_required"}"#, #"{"type":"auth_ok"}"#,
            #"{"id":2,"type":"result","success":true,"result":[{"id":"dev1","name":"Hub"}]}"#,
            #"{"id":1,"type":"result","success":true,"result":{"entities":[{"ei":"light.desk"}]}}"#,
        ])
        let results = try await client(socket).results([entities, devices])
        #expect(try canonical(results[entities]) == canonical(#"{"entities":[{"ei":"light.desk"}]}"#))
        #expect(try canonical(results[devices]) == canonical(#"[{"id":"dev1","name":"Hub"}]"#))
        #expect(results.count == 2)
        #expect(socket.isClosed)
    }

    @Test func ignoresOtherMessagesAndUnknownIds() async throws {
        let socket = ScriptedSocket([
            #"{"type":"auth_required"}"#, #"{"type":"auth_ok"}"#,
            #"{"id":1,"type":"event","event":{"a":1}}"#,
            #"{"id":99,"type":"result","success":true,"result":"stray"}"#,
            #"{"type":"pong"}"#,
            #"{"id":1,"type":"result","success":true,"result":["only"]}"#,
        ])
        let results = try await client(socket).results([entities])
        #expect(try canonical(results[entities]) == canonical(#"["only"]"#))
        #expect(results.count == 1)
    }

    @Test func authInvalidSignsOut() async throws {
        let socket = ScriptedSocket([
            #"{"type":"auth_required"}"#, #"{"type":"auth_invalid","message":"Invalid access token or password"}"#,
        ])
        await #expect(throws: HaError("Signed out: sign in again")) {
            _ = try await client(socket).results([entities, devices])
        }
        #expect(socket.isClosed)
        #expect(try socket.sentJSON() == [canonical(#"{"type":"auth","access_token":"t"}"#)])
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
        await #expect(throws: URLError.self) {
            _ = try await client(socket).results([entities, devices])
        }
        #expect(ContinuousClock.now - started < .seconds(5))
        #expect(socket.isClosed)
    }

    @Test func cancellationClosesTheSocket() async {
        let socket = ScriptedSocket([#"{"type":"auth_required"}"#])
        let read = Task { try await client(socket, timeout: .seconds(60)).results([entities]) }
        await socket.waitUntilReceiving()
        read.cancel()
        _ = await read.result
        #expect(socket.isClosed)
    }

    @Test func tokenFailureOpensNoSocket() async {
        let opened = ScriptedSocket([])
        let failing = HaWebSocketClient(url: wsURL, token: { throw HaError("Signed out: sign in again") },
                                        connect: { _ in opened.markOpened() }, timeout: fastTimeout)
        await #expect(throws: HaError("Signed out: sign in again")) { _ = try await failing.results([entities]) }
        #expect(!opened.wasOpened)
    }

    @Test func bearerTokenIsTheLongLivedToken() async throws {
        let config = HaConfig(baseUrl: "https://fixture.invalid", token: "long-lived", entityId: "")
        #expect(try await HaClient(config).bearerToken() == "long-lived")
    }

    #if canImport(Darwin)
    @Test func transportAllowsLargeRegistry() {
        #expect(HaURLSessionSocket.maximumMessageSize >= 16 * 1024 * 1024)
        #expect(haWebSocketMaxMessageBytes == 16 * 1024 * 1024)
    }
    #endif
}

private func client(_ socket: ScriptedSocket, timeout: Duration = fastTimeout) -> HaWebSocketClient {
    HaWebSocketClient(url: wsURL, token: { "t" }, connect: { _ in socket }, timeout: timeout)
}

/// `data` re-encoded with sorted keys, so JSON compares by value on every platform.
private func canonical(_ data: Data?) throws -> String {
    let object = try JSONSerialization.jsonObject(with: try #require(data), options: .fragmentsAllowed)
    let sorted = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .fragmentsAllowed])
    return String(decoding: sorted, as: UTF8.self)
}

private func canonical(_ text: String) throws -> String { try canonical(Data(text.utf8)) }

/// Replays `incoming` in order; once empty, `receive` waits until `close()`, as a real socket does.
private final class ScriptedSocket: HaWebSocketTransport, @unchecked Sendable {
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
