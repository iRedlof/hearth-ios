import APNS
import APNSCore
import Foundation
import HearthCore

/// The fixed values of the brain's pushes (Phase 3b plan, Global Constraints).
public enum PushPolicy {
    /// The iPhone app (bundle id). Alert pushes use it as the topic; Live Activity pushes use
    /// `<app>.push-type.liveactivity` (APNSwift adds the suffix from `appID`).
    public static let app = "com.rohit.hearth"
    public static let liveActivityTopic = app + ".push-type.liveactivity"
    /// The iPhone's `ActivityAttributes` type name and its one field: a wire contract with the app.
    static let attributesType = "CpLiveActivityAttributes"
    /// Alerts group under one thread on the phone.
    static let threadId = "cp"

    /// One send gives up after this (APNSwift's own deadline is `.distantFuture`).
    static let sendTimeout: Duration = .seconds(15)
    /// Attempts in all for a 429, a 5xx or a transport error, and the pauses between them. A 4xx
    /// other than 429 is never retried.
    static let maxAttempts = 3
    static let retryPauses: [Duration] = [.seconds(1), .seconds(5)]
    /// At most this many sends per token in any `tokenWindow` seconds.
    static let tokenLimit = 12
    static let tokenWindow: TimeInterval = 60
    /// After a 429 the token gets nothing for this long.
    static let holdAfterTooMany: TimeInterval = 60
    /// A widget push that is not a command's result or an offer waits this long after the phone's
    /// last widget push: WidgetKit rations push reloads (the Simulator's chronod logged "Reduced
    /// budget for com.rohit.hearth.widgets to: 8", 2026-12-15), so a burst becomes one push and the
    /// pushes the owner waits on (a tap's result, an offer) are never the ones rationed.
    static let widgetGap: TimeInterval = 20

    /// When a push is no use any more: a Live Activity update is soon stale, an alert lasts longer.
    static let liveExpiry: TimeInterval = 5 * 60
    static let alertExpiry: TimeInterval = 60 * 60
    /// A pushed state with no deadline of its own goes stale this long after the push, so the Lock
    /// Screen shows it as old if the brain stops; `refreshAfter` keeps a live run fresh.
    static let staleAfter: TimeInterval = CP_LIVE_BRAIN_STALE_SECONDS
    /// An update that changes only the "Checked" time waits until the last push is this old.
    static let refreshAfter: TimeInterval = 10 * 60
}

/// Makes the APNs client of one environment for a key. Production is APNSwift's `APNSClient`
/// (HTTP/2 over AsyncHTTPClient, ES256 JWT refreshed every 55 min by its token manager); tests
/// stub `APNSClientProtocol`, so no test reaches Apple.
public struct ApnsClients: Sendable {
    let make: @Sendable (ApnsKey, PushEnvironment) throws -> any APNSClientProtocol

    public init(make: @escaping @Sendable (ApnsKey, PushEnvironment) throws -> any APNSClientProtocol) {
        self.make = make
    }

    /// The body encoder: a default `JSONEncoder`, so the content state's dates are what
    /// ActivityKit's default `JSONDecoder` reads (seconds since 2001, `deferredToDate`).
    static var encoder: JSONEncoder { JSONEncoder() }

    /// The APNs host for a phone's tokens: a sandbox (development) token only works at
    /// api.sandbox.push.apple.com, a production one only at api.push.apple.com.
    static func apnsEnvironment(_ environment: PushEnvironment) -> APNSEnvironment {
        environment == .sandbox ? .development : .production
    }

    public static let production = ApnsClients { key, environment in
        let method = APNSClientConfiguration.AuthenticationMethod.jwt(
            privateKey: try key.signingKey(), keyIdentifier: key.keyId, teamIdentifier: key.teamId)
        let configuration = APNSClientConfiguration(
            authenticationMethod: method, environment: apnsEnvironment(environment))
        return APNSClient(configuration: configuration, responseDecoder: JSONDecoder(), requestEncoder: encoder)
    }
}
