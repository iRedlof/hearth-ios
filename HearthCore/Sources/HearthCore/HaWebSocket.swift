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

/// The whole read (bearer, connect, auth and every command) must finish within this.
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
    private let rejected: @Sendable () async -> HaError
    private let connect: @Sendable (URL) -> any HaWebSocketTransport
    private let timeout: Duration

    /// Test seam: a scripted transport and a short timeout. `rejected` runs on `auth_invalid`
    /// and supplies the error thrown.
    init(url: URL?, token: @escaping @Sendable () async throws -> String,
         rejected: @escaping @Sendable () async -> HaError,
         connect: @escaping @Sendable (URL) -> any HaWebSocketTransport, timeout: Duration) {
        self.url = url; self.token = token; self.rejected = rejected; self.connect = connect; self.timeout = timeout
    }

    /// `rest`'s bearer (provider, long-lived token or `HaAuth` access token) and its rejected
    /// sign-in handling (forget the bearer, then the copy for this config), over `connect`.
    init(_ config: HaConfig, rest: HaClient,
         connect: @escaping @Sendable (URL) -> any HaWebSocketTransport, timeout: Duration) {
        self.init(url: haWebSocketURL(config.baseUrl), token: { try await rest.bearerToken() },
                  rejected: { await rest.rejectedSignIn() }, connect: connect, timeout: timeout)
    }

    /// Sends each of `types` as a command and returns, keyed by type, the raw bytes of the reply
    /// frame (the whole `{"id":…,"type":"result","success":true,"result":…}` message). Only the
    /// envelope is decoded here; callers decode `result` with field-only `Decodable`s. Throws on
    /// `auth_invalid`, on any `success:false`, and once `timeout` passes. The timeout covers the
    /// bearer fetch too (the bearer must honour cancellation); the socket opens only after the
    /// bearer arrives and is closed on every exit (success, throw, timeout, cancellation).
    public func results(_ types: [String]) async throws -> [String: Data] {
        guard let url else { throw HaError("Bad URL") }
        let slot = HaSocketSlot()
        return try await withThrowingTaskGroup(of: [String: Data].self) { group in
            group.addTask { [token, rejected, connect] in
                let bearer = try await token()
                try Task.checkCancellation()
                guard let socket = slot.open({ connect(url) }) else { throw CancellationError() }
                return try await HaWebSocketExchange(socket: socket, rejected: rejected).run(token: bearer, types: types)
            }
            group.addTask { [timeout] in
                try await Task.sleep(for: timeout)
                throw URLError(.timedOut)
            }
            // Every exit closes the socket. Closing also ends a receive that ignores cancellation,
            // so the group can finish once the first child (result, refusal or timeout) is in.
            defer { slot.close(); group.cancelAll() }
            guard let first = try await group.next() else { throw URLError(.timedOut) }
            return first
        }
    }
}

/// The read's one socket, opened at most once and only while the read is still running: once
/// closed, `open` connects nothing, so a bearer that arrives after the timeout opens no socket.
private final class HaSocketSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var socket: (any HaWebSocketTransport)?
    private var closed = false

    func open(_ connect: () -> any HaWebSocketTransport) -> (any HaWebSocketTransport)? {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return nil }
        let opened = connect()
        socket = opened
        return opened
    }

    func close() {
        lock.lock()
        closed = true
        let open = socket
        socket = nil
        lock.unlock()
        open?.close()
    }
}

/// The message protocol over one socket: auth phase, then results matched by id. Only the small
/// envelope of each frame is decoded. Frames that are not a JSON object envelope, messages that
/// are not a `result`, and results with an id that was never sent are ignored.
private struct HaWebSocketExchange {
    let socket: any HaWebSocketTransport
    let rejected: @Sendable () async -> HaError
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()

    init(socket: any HaWebSocketTransport, rejected: @escaping @Sendable () async -> HaError) {
        self.socket = socket; self.rejected = rejected
    }

    func run(token: String, types: [String]) async throws -> [String: Data] {
        try await authenticate(token)
        var commands: [Int: String] = [:]
        for (index, type) in types.enumerated() {
            commands[index + 1] = type
            try await socket.send(try encode(HaWebSocketCommand(id: index + 1, type: type)))
        }
        var frames: [String: Data] = [:]
        var pending = Set(commands.keys)
        while !pending.isEmpty {
            let (frame, envelope) = try await nextFrame()
            guard envelope.type == "result", let id = envelope.id, pending.contains(id),
                  let type = commands[id] else { continue }
            guard envelope.success == true else {
                throw HaError("Home Assistant refused \(type): \(envelope.error?.message ?? "no reason given")")
            }
            frames[type] = frame
            pending.remove(id)
        }
        return frames
    }

    private func authenticate(_ token: String) async throws {
        while true {
            switch try await nextFrame().envelope.type {
            case "auth_required": try await socket.send(try encode(HaWebSocketAuth(accessToken: token)))
            case "auth_ok": return
            case "auth_invalid": throw await rejected()
            default: continue
            }
        }
    }

    /// The next frame whose envelope decodes; anything else is skipped (hence the `try?`).
    private func nextFrame() async throws -> (frame: Data, envelope: HaWebSocketEnvelope) {
        while true {
            let frame = Data(try await socket.receive().utf8)
            if let envelope = try? decoder.decode(HaWebSocketEnvelope.self, from: frame) { return (frame, envelope) }
        }
    }

    private func encode(_ message: some Encodable) throws -> String {
        String(decoding: try encoder.encode(message), as: UTF8.self)
    }
}

/// The only fields read from an incoming frame. JSONDecoder keeps `id` an Int and `success` a Bool.
private struct HaWebSocketEnvelope: Decodable {
    struct Failure: Decodable { let message: String? }
    let id: Int?
    let type: String?
    let success: Bool?
    let error: Failure?
}

private struct HaWebSocketCommand: Encodable {
    let id: Int
    let type: String
}

private struct HaWebSocketAuth: Encodable {
    let type = "auth"
    let accessToken: String
    enum CodingKeys: String, CodingKey { case type, accessToken = "access_token" }
}
