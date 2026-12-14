import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One open text websocket. `close()` must also end a `receive()` that is waiting.
public protocol HaWebSocketTransport: Sendable {
    func send(_ text: String) async throws
    func receive() async throws -> String
    func close()
}

/// Largest single websocket message read. The owner's entity registry (~3,000 entries) arrives as
/// one message of several MB; `URLSessionWebSocketTask`'s 1 MiB default would fail every read.
public let haWebSocketMaxMessageBytes = 16 * 1024 * 1024

/// The whole exchange (auth plus every command) must finish within this.
let haWebSocketTimeout = Duration.seconds(10)

/// Home Assistant's websocket endpoint for `baseUrl`: http → ws, https → wss, path `/api/websocket`.
public func haWebSocketURL(_ baseUrl: String) -> URL? {
    guard var parts = URLComponents(string: baseUrl.trimmedTrailingSlash + "/api/websocket") else { return nil }
    switch parts.scheme?.lowercased() {
    case "http": parts.scheme = "ws"
    case "https": parts.scheme = "wss"
    default: return nil
    }
    return parts.url
}

/// Reads Home Assistant's websocket API: one connection, `auth`, then commands with ids 1…n.
/// Used by the app only (the registry read behind the hidden-light suggester), never the widget.
/// Never logs the token or a payload.
public struct HaWebSocketClient: Sendable {
    private let url: URL?
    private let token: @Sendable () async throws -> String
    private let connect: @Sendable (URL) -> any HaWebSocketTransport
    private let timeout: Duration

    /// Test seam: a scripted transport and a short timeout.
    init(url: URL, token: @escaping @Sendable () async throws -> String,
         connect: @escaping @Sendable (URL) -> any HaWebSocketTransport, timeout: Duration) {
        self.init(optionalURL: url, token: token, connect: connect, timeout: timeout)
    }

    init(optionalURL url: URL?, token: @escaping @Sendable () async throws -> String,
         connect: @escaping @Sendable (URL) -> any HaWebSocketTransport, timeout: Duration) {
        self.url = url; self.token = token; self.connect = connect; self.timeout = timeout
    }

    /// Sends each of `types` as a command and returns every `result` value as raw JSON, keyed by
    /// its type. Throws on `auth_invalid`, on any `success:false`, and after the timeout. The
    /// socket is closed on every exit (success, throw, timeout, cancellation).
    public func results(_ types: [String]) async throws -> [String: Data] {
        guard let url else { throw HaError("Bad URL") }
        let bearer = try await token()
        try Task.checkCancellation()
        let socket = connect(url)
        return try await withThrowingTaskGroup(of: [String: Data].self) { group in
            group.addTask { try await HaWebSocketExchange(socket: socket).run(token: bearer, types: types) }
            group.addTask { [timeout] in
                try await Task.sleep(for: timeout)
                throw URLError(.timedOut)
            }
            // Every exit closes the socket. Closing also ends a receive that ignores cancellation,
            // so the group can finish once the first child (result, refusal or timeout) is in.
            defer { socket.close(); group.cancelAll() }
            guard let first = try await group.next() else { throw URLError(.timedOut) }
            return first
        }
    }
}

/// The message protocol over one socket: auth phase, then results matched by id. Messages that
/// are not a `result`, and results with an id that was never sent, are ignored.
private struct HaWebSocketExchange {
    let socket: any HaWebSocketTransport

    func run(token: String, types: [String]) async throws -> [String: Data] {
        try await authenticate(token)
        var commands: [Int: String] = [:]
        for (index, type) in types.enumerated() {
            commands[index + 1] = type
            try await socket.send(try encode(["id": index + 1, "type": type]))
        }
        var results: [String: Data] = [:]
        var pending = Set(commands.keys)
        while !pending.isEmpty {
            let message = try await nextMessage()
            guard message["type"] as? String == "result", let id = jsonInt(message["id"]),
                  pending.contains(id), let type = commands[id] else { continue }
            guard jsonBool(message["success"]) == true else { throw refusal(type, message["error"]) }
            results[type] = try JSONSerialization.data(withJSONObject: message["result"] ?? NSNull(),
                                                       options: .fragmentsAllowed)
            pending.remove(id)
        }
        return results
    }

    private func authenticate(_ token: String) async throws {
        while true {
            switch try await nextMessage()["type"] as? String {
            case "auth_required": try await socket.send(try encode(["type": "auth", "access_token": token]))
            case "auth_ok": return
            case "auth_invalid": throw HaError("Signed out: sign in again")
            default: continue
            }
        }
    }

    /// The next message that is a JSON object; anything else is skipped (hence the `try?`).
    private func nextMessage() async throws -> [String: Any] {
        while true {
            let text = try await socket.receive()
            if let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] {
                return object
            }
        }
    }

    private func refusal(_ type: String, _ error: Any?) -> HaError {
        let reason = ((error as? [String: Any])?["message"] as? String) ?? "no reason given"
        return HaError("Home Assistant refused \(type): \(reason)")
    }

    private func encode(_ object: [String: Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    private func jsonInt(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, !number.isJSONBoolean else { return nil }
        return number.intValue
    }

    private func jsonBool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, number.isJSONBoolean else { return nil }
        return number.boolValue
    }
}
