import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Tells the Supervisor how the `hearth_brain` integration reaches this add-on (spec §5.4):
/// `POST http://supervisor/discovery` with `Authorization: Bearer $SUPERVISOR_TOKEN` and
/// `{"service":"hearth_brain","config":{"host":<container hostname>,"port":8099,"secret":<secret>}}`.
///
/// - Retried with exponential backoff (1 s, 2 s, 4 s ... up to a minute) while the Supervisor is
///   not ready: no reply, a 5xx, 408 or 429. Any other refusal is logged once and not retried.
/// - Cancellation (the add-on stopping) ends the retries.
/// - Neither the token nor the secret is ever logged; both are in the `SecretRegistry` before
///   this runs, so even an error text that echoed them would be redacted.
/// - Sent over the process's shared AsyncHTTPClient client (`transport(over:)`), never URLSession:
///   the add-on's stop cancels discovery first, and a cancelled FoundationNetworking task can crash
///   the process on Linux (ruling R20).
public struct SupervisorDiscovery: Sendable {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    public typealias Sleep = @Sendable (Duration) async throws -> Void

    /// The discovery message's body.
    public struct Payload: Sendable, Equatable, Encodable {
        public struct Config: Sendable, Equatable, Encodable {
            public let host: String
            public let port: Int
            public let secret: String
        }

        public let service: String
        public let config: Config

        public init(host: String, port: Int, secret: String) {
            service = SupervisorDiscovery.service
            config = Config(host: host, port: port, secret: secret)
        }
    }

    public static let service = "hearth_brain"
    public static let defaultEndpoint = URL(string: "http://supervisor/discovery")!
    public static let tokenVariable = "SUPERVISOR_TOKEN"
    public static let longestBackoff: Duration = .seconds(60)
    static let requestTimeout: TimeInterval = 10

    /// The real transport: `http` with no redirects followed, and no ChargePoint headers added.
    public static func transport(over http: CpHTTPClient) -> Transport {
        brainHTTPTransport(http, deadline: requestTimeout)
    }

    public static let taskSleep: Sleep = { duration in try await Task.sleep(for: duration) }

    public let endpoint: URL
    public let payload: Payload
    private let token: String
    private let log: BrainLog
    private let transport: Transport
    private let sleep: Sleep

    public init(endpoint: URL = SupervisorDiscovery.defaultEndpoint, token: String, payload: Payload, log: BrainLog,
                transport: @escaping Transport,
                sleep: @escaping Sleep = SupervisorDiscovery.taskSleep) {
        self.endpoint = endpoint
        self.token = token
        self.payload = payload
        self.log = log
        self.transport = transport
        self.sleep = sleep
    }

    /// The add-on's discovery, or nil outside the Supervisor (no `SUPERVISOR_TOKEN`).
    public static func fromEnvironment(_ environment: [String: String], host: String, secret: String,
                                       port: Int = BrainServerSettings.addOnPort, http: CpHTTPClient,
                                       log: BrainLog) -> SupervisorDiscovery? {
        guard let token = environment[tokenVariable], !token.isEmpty else { return nil }
        return SupervisorDiscovery(token: token, payload: Payload(host: host, port: port, secret: secret), log: log,
                                   transport: transport(over: http))
    }

    /// The wait before retry `attempt` (1-based): 1 s, doubling, at most `longestBackoff`.
    static func backoff(attempt: Int) -> Duration {
        let seconds = Int64(1) << Int64(min(max(attempt - 1, 0), 16))
        return min(.seconds(seconds), longestBackoff)
    }

    /// Publishes, retrying while the Supervisor is not ready. Returns whether it was published.
    public func publish() async -> Bool {
        var attempt = 0
        while !Task.isCancelled {
            attempt += 1
            switch await send() {
            case .published:
                await log.info("Published Supervisor discovery for \(Self.service) "
                    + "(host \(payload.config.host), port \(payload.config.port))")
                return true
            case .refused(let reason):
                await log.error("The discovery message was refused (\(reason)); the "
                    + "\(Self.service) integration will not find the brain until the add-on restarts")
                return false
            case .notReady(let reason):
                let delay = Self.backoff(attempt: attempt)
                await log.warning("The Supervisor is not ready (\(reason)); retrying discovery in "
                    + "\(delay.components.seconds) s")
                do {
                    try await sleep(delay)
                } catch {
                    return false // cancelled while waiting
                }
            }
        }
        return false
    }

    private enum Outcome {
        case published
        case refused(String)
        case notReady(String)
    }

    private static let retryableStatuses: Set<Int> = [408, 429]

    private func send() async -> Outcome {
        var request = URLRequest(url: endpoint, timeoutInterval: Self.requestTimeout)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            request.httpBody = try encoder.encode(payload)
        } catch {
            return .refused("it could not be encoded: \(type(of: error))")
        }
        do {
            let (_, response) = try await transport(request)
            let status = response.statusCode
            if (200..<300).contains(status) { return .published }
            if status >= 500 || Self.retryableStatuses.contains(status) { return .notReady("HTTP \(status)") }
            return .refused("HTTP \(status)")
        } catch {
            return .notReady("no reply: \(type(of: error))")
        }
    }
}
