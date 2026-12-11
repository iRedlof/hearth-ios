import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Hearth Brain pushes, the phone's half (Phase 3b, I4): the phone tells the brain where to push,
// with `POST /api/hearth_brain/push` (Home Assistant, allowlisted), forwarded to the add-on's
// `POST /v1/push/register`. The body is the phone's whole push state; one with no token at all
// makes the brain forget the phone. Tokens are secrets: never logged, never in an error line.

/// The APNs environment a token belongs to: sandbox for a development-signed build, production
/// for TestFlight and the App Store. The brain sends each token through the matching gateway.
public enum CpPushEnvironment: String, Sendable, Codable, Equatable {
    case sandbox, production
}

/// One registration: the install id, where its tokens are valid, the Home Assistant account the
/// pushed keys must carry (`CpBrainKeyOrigin.scope`), and the tokens themselves (hex, lowercase).
public struct CpPushRegistration: Sendable, Equatable {
    /// The brain takes at most this many Live Activity update tokens.
    public static let maxActivityTokens = 4

    public let deviceId: String
    public let environment: CpPushEnvironment
    public let scope: String
    /// For alert pushes (`registerForRemoteNotifications`).
    public let alertToken: String?
    /// For starting the Live Activity by push (iOS 17.2+).
    public let pushToStartToken: String?
    /// One per Live Activity showing, for its updates and its end.
    public let activityTokens: [String]
    /// When this phone started the newest of those activities, by its own clock (brain 0.3.2):
    /// ActivityKit stamps a start with the phone's clock, so the brain's first push to it must be
    /// later. nil: none the phone started (the brain's by push), or a brain that does not take it
    /// (the key is then left out: 0.3.1 refuses an unknown key).
    public let activityStartedAt: Date?
    /// The WidgetKit push token (iOS 26's `WidgetPushHandler`), for the brain's widget pushes.
    /// Only sent to a brain whose snapshot says it takes one (`capabilities.widgetPush`, 0.3.2):
    /// an older brain refuses the key.
    public let widgetToken: String?

    public init(deviceId: String, environment: CpPushEnvironment, scope: String, alertToken: String?,
                pushToStartToken: String?, activityTokens: [String], activityStartedAt: Date? = nil,
                widgetToken: String? = nil) {
        self.deviceId = deviceId; self.environment = environment; self.scope = scope
        self.alertToken = alertToken; self.pushToStartToken = pushToStartToken
        self.activityTokens = Array(activityTokens.prefix(Self.maxActivityTokens))
        self.activityStartedAt = self.activityTokens.isEmpty ? nil : activityStartedAt
        self.widgetToken = widgetToken
    }

    /// No token at all: the brain forgets this phone.
    public var forgetsDevice: Bool {
        alertToken == nil && pushToStartToken == nil && activityTokens.isEmpty && widgetToken == nil
    }

    /// The same phone with no token: sent on leaving brain mode.
    public func forgetting() -> CpPushRegistration {
        CpPushRegistration(deviceId: deviceId, environment: environment, scope: scope, alertToken: nil,
                           pushToStartToken: nil, activityTokens: [])
    }

    /// The JSON body, keys sorted; a missing token is `null`, as the brain reads it. The start
    /// time is seconds since 1970, and `widgetToken` the hex token, each left out when there is
    /// none, so a brain before 0.3.2 takes the body as before.
    public func body() throws -> Data {
        var payload: [String: Any] = [
            "deviceId": deviceId, "environment": environment.rawValue, "scope": scope,
            "alertToken": alertToken ?? NSNull(), "pushToStartToken": pushToStartToken ?? NSNull(),
            "activityTokens": activityTokens,
        ]
        if let activityStartedAt { payload["activityStartedAt"] = activityStartedAt.timeIntervalSince1970 }
        if let widgetToken { payload["widgetToken"] = widgetToken }
        return try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    }
}

/// The brain's answer to a registration.
public enum HaBrainPushReply: Sendable, Equatable {
    /// 204: kept (or, for an empty registration, forgotten).
    case registered
    /// 400 or 413: the brain's rule (it names the rule only, never the value).
    case refused(String)
}

extension HaClient {
    /// Sends the phone's push state to this install's account (the registration's `deviceId` is
    /// the install id the route names). A refusal the brain explains is a reply; no brain to take
    /// it throws `HaBrainText` lines (403 is the Home Assistant user line, 404 a brain from before
    /// pushes), and a 401 the Home Assistant sign-in prompt.
    public func brainRegisterPush(_ registration: CpPushRegistration,
                                  instance: HaBrainInstance) async throws -> HaBrainPushReply {
        let (data, code) = try await brainSend("POST", .push, body: try registration.body(), instance: instance,
                                               install: registration.deviceId)
        return try Self.pushReply(code: code, data: data)
    }

    /// Today's registration on the legacy route (production, no install header).
    func brainRegisterPush(_ registration: CpPushRegistration) async throws -> HaBrainPushReply {
        let (data, code) = try await send("POST", HaBrainPath.push, try registration.body())
        return try Self.pushReply(code: code, data: data)
    }

    static func pushReply(code: Int, data: Data) throws -> HaBrainPushReply {
        switch code {
        case 200..<300:
            HaContactStore.recordContact(Date())
            return .registered
        case 400, 413:
            return .refused(Self.brainReason(data) ?? HaBrainText.pushRefused)
        case 404 where brainReason(data) == nil:
            // Home Assistant's own plain 404: no push route (a brain from before pushes).
            throw HaError(HaBrainText.pushNeedsUpdate, code: code)
        case 404:
            // A 0.3 brain's own 404 (e.g. `unknown-account`): its line, never "Update Hearth Brain".
            throw Self.accountFailure(code, data)
        default:
            throw Self.brainFailure(code, data)
        }
    }
}
