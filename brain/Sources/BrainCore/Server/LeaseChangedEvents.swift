import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// QA-72, ruling F-90: the brain tells Home Assistant the moment an account's published Auto owner
/// is set or cleared, so the integration polls that instance at once instead of on its next poll.
/// A join the brain makes on its own (no command through the integration) reaches HA this way.
///
/// `leaseChanged` returns at once: the send is the implementation's own task, so an act never
/// waits on it, and a failed send is logged and never retried (the integration's poll is the
/// fallback).
public protocol AutoLeaseEvents: Sendable {
    /// `owner`: what is now published. It is for the log only and is never sent.
    func leaseChanged(account: AccountId, owner: Bool)
}

/// Fires `hearth_brain_lease_changed` through the Supervisor's Home Assistant API proxy:
/// `POST http://supervisor/core/api/events/hearth_brain_lease_changed` with
/// `Authorization: Bearer $SUPERVISOR_TOKEN` and `{"account_id":…,"instance":…}`. Only those two
/// fields: no key, no lease time, no owner. The add-on needs `homeassistant_api: true`.
///
/// - One try, `requestTimeout` at most, never retried: the event only brings HA's poll forward.
/// - A failure logs one warning (the status or the error's type), never the token.
/// - Sent over the process's shared AsyncHTTPClient client, never URLSession (ruling R20).
public struct SupervisorLeaseEvents: AutoLeaseEvents {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    /// The wire body: the instance and the account, nothing else.
    struct Payload: Encodable, Equatable {
        let accountId: String
        let instance: String

        enum CodingKeys: String, CodingKey {
            case accountId = "account_id"
            case instance
        }
    }

    public static let eventType = "hearth_brain_lease_changed"
    public static let defaultEndpoint = URL(string: "http://supervisor/core/api/events/\(eventType)")!
    static let requestTimeout: TimeInterval = 5

    public let endpoint: URL
    public let instance: BrainRole
    private let token: String
    private let log: BrainLog
    private let transport: Transport

    public init(endpoint: URL = SupervisorLeaseEvents.defaultEndpoint, token: String, instance: BrainRole,
                log: BrainLog, transport: @escaping Transport) {
        self.endpoint = endpoint
        self.token = token
        self.instance = instance
        self.log = log
        self.transport = transport
    }

    /// The add-on's events, or nil outside the Supervisor (no `SUPERVISOR_TOKEN`).
    public static func fromEnvironment(_ environment: [String: String], instance: BrainRole, http: CpHTTPClient,
                                       log: BrainLog) -> SupervisorLeaseEvents? {
        guard let token = environment[SupervisorDiscovery.tokenVariable], !token.isEmpty else { return nil }
        return SupervisorLeaseEvents(token: token, instance: instance, log: log,
                                     transport: brainHTTPTransport(http, deadline: requestTimeout))
    }

    public func leaseChanged(account: AccountId, owner: Bool) {
        Task.detached { _ = await send(account: account) }
    }

    /// One send; whether Home Assistant took it (2xx).
    @discardableResult
    func send(account: AccountId) async -> Bool {
        var request = URLRequest(url: endpoint, timeoutInterval: Self.requestTimeout)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let body = try? encoder.encode(Payload(accountId: account.rawValue, instance: instance.rawValue)) else {
            await log.warning("The lease-changed event could not be encoded; Home Assistant sees the change on its next poll")
            return false
        }
        request.httpBody = body
        do {
            let (_, response) = try await transport(request)
            if (200..<300).contains(response.statusCode) { return true }
            await log.warning("Home Assistant refused the lease-changed event (HTTP \(response.statusCode)); "
                + "it sees the change on its next poll")
        } catch {
            await log.warning("The lease-changed event did not reach Home Assistant (\(type(of: error))); "
                + "it sees the change on its next poll")
        }
        return false
    }
}
