import Foundation

// Apple platforms only: the Linux brain never reads the websocket, and swift-corelibs-foundation's
// websocket support depends on how libcurl was built. The protocol and client stay platform-neutral.
#if canImport(Darwin)

/// The default websocket transport: a `URLSessionWebSocketTask` that accepts registry-sized messages.
public final class HaURLSessionSocket: HaWebSocketTransport {
    public static let maximumMessageSize = haWebSocketMaxMessageBytes
    private let task: URLSessionWebSocketTask

    public init(url: URL, session: URLSession = .shared) {
        task = session.webSocketTask(with: url)
        task.maximumMessageSize = Self.maximumMessageSize
        task.resume()
    }

    /// The live task's limit, so a test pins what the socket really accepts.
    var taskMaximumMessageSize: Int { task.maximumMessageSize }

    public func send(_ text: String) async throws { try await task.send(.string(text)) }

    public func receive() async throws -> String {
        switch try await task.receive() {
        case .string(let text): return text
        case .data(let data): return String(decoding: data, as: UTF8.self)
        @unknown default: return ""
        }
    }

    /// Cancelling the task also fails a `receive()` that is waiting.
    public func close() { task.cancel(with: .normalClosure, reason: nil) }
}

extension HaWebSocketClient {
    /// The app's client: `HaClient`'s bearer and rejected sign-in handling over
    /// `HaURLSessionSocket`, 10 s for the whole read.
    public init(_ config: HaConfig) {
        self.init(config, rest: HaClient(config), connect: { HaURLSessionSocket(url: $0) },
                  timeout: haWebSocketTimeout)
    }
}

#endif
