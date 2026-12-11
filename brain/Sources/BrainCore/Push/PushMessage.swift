import APNSCore
import Foundation
import HearthCore

/// One push the runtime decided on, for one phone. The center turns it into APNSwift messages for
/// the phone's tokens at send time, so a token dropped meanwhile is never used.
enum PushMessage: Sendable, Equatable {
    /// A Live Activity content update; `alert` lights the screen (an offer), `urgent` is
    /// priority 10 (anything the owner sees changed), else 5 (only the "Checked" time moved).
    case liveUpdate(CpLiveContent, alert: CpAlertContent?, urgent: Bool)
    /// Push-to-start, for a run the phone did not start.
    case liveStart(CpLiveContent, accountName: String?)
    /// The run ended: the Complete card stays a while; anything else goes at once.
    case liveEnd(CpLiveContent, dismissNow: Bool)
    /// An alert push (`CpAlertContent`, the iPhone's own copy). `state`, when given, rides along
    /// for the phone's Notification Service Extension, which writes it to the widget's cache and
    /// reloads the ChargePoint widget before the alert shows.
    case alert(CpAlertContent, timeSensitive: Bool, state: PushBrainState? = nil)
    /// A WidgetKit push (iOS 26): the phone reloads its push-enabled widgets, whose timeline then
    /// reads the brain. It carries nothing of the account.
    case widgets

    static let startKind = "liveStart"

    /// Every `kind`, for the event store's vocabulary (`StoreVocabulary.pushKinds`): a kind added
    /// here is a `push` event the store takes (0.3.3 logged `invalidPushKind("widgets")`).
    static let allKinds = ["liveUpdate", startKind, "liveEnd", "alert", "widgets"]

    /// The `push` event's word.
    var kind: String {
        switch self {
        case .liveUpdate: "liveUpdate"
        case .liveStart: Self.startKind
        case .liveEnd: "liveEnd"
        case .alert: "alert"
        case .widgets: "widgets"
        }
    }

    /// How a log line names it: a Live Activity push with the phase it shows ("liveUpdate (held)").
    var logName: String {
        switch self {
        case .liveUpdate(let content, _, _), .liveStart(let content, _), .liveEnd(let content, _):
            "\(kind) (\(content.phase.rawValue))"
        case .alert, .widgets: kind
        }
    }

    /// A Live Activity update replaced by a newer one (or an end) for the same phone while still
    /// queued (never one carrying an alert).
    var supersedable: Bool {
        if case .liveUpdate(_, nil, _) = self { return true }
        return false
    }

    /// Whether this message, queued for a phone, replaces `queued` for the same phone: a Live
    /// Activity update or end replaces a queued plain update; a widget push a queued widget push
    /// (one reload is all the phone needs). Nothing replaces an alert.
    func supersedes(_ queued: PushMessage) -> Bool {
        switch (self, queued) {
        case (.widgets, .widgets): true
        case (.liveUpdate(_, nil, _), _), (.liveEnd, _): queued.supersedable
        default: false
        }
    }

    /// The tokens of `device` it goes to.
    func tokens(of device: PushDevice) -> [String] {
        switch self {
        case .liveUpdate, .liveEnd: device.activityTokens
        case .liveStart: device.pushToStartToken.map { [$0] } ?? []
        case .alert: device.alertToken.map { [$0] } ?? []
        case .widgets: device.widgetToken.map { [$0] } ?? []
        }
    }

    /// Sends it to `token` through `client` (APNSwift builds the request and its headers).
    func send(with client: any APNSClientProtocol, token: String, at now: Date) async throws {
        let seconds = Int(now.timeIntervalSince1970)
        let liveExpiry = APNSNotificationExpiration.timeIntervalSince1970InSeconds(seconds + Int(PushPolicy.liveExpiry))
        switch self {
        case let .liveUpdate(content, alert, urgent):
            let notification = APNSLiveActivityNotification(
                expiration: liveExpiry, priority: urgent || alert != nil ? .immediately : .consideringDevicePower,
                appID: PushPolicy.app, contentState: content, event: .update,
                alert: alert.map(Self.liveAlert), timestamp: Self.timestamp(content, at: now),
                staleDate: Self.staleDate(content, at: now))
            try await client.sendLiveActivityNotification(notification, deviceToken: token)
        case let .liveStart(content, accountName):
            let notification = APNSStartLiveActivityNotification(
                expiration: liveExpiry, priority: .immediately, appID: PushPolicy.app, contentState: content,
                timestamp: Self.timestamp(content, at: now), staleDate: Self.staleDate(content, at: now),
                attributes: LiveActivityAttributesWire(accountName: accountName),
                attributesType: PushPolicy.attributesType,
                alert: APNSAlertNotificationContent(title: .raw(content.word), body: .raw(content.site)),
                inputPushMethod: .token)
            try await client.sendStartLiveActivityNotification(notification, pushToStartToken: token)
        case let .liveEnd(content, dismissNow):
            let notification = APNSLiveActivityNotification(
                expiration: liveExpiry, priority: .immediately, appID: PushPolicy.app, contentState: content,
                event: .end, timestamp: Self.timestamp(content, at: now), dismissalDate: dismissNow ? .immediately : .none)
            try await client.sendLiveActivityNotification(notification, deviceToken: token)
        case let .alert(content, timeSensitive, state):
            let notification = Self.alertNotification(content, timeSensitive: timeSensitive, state: state, at: seconds)
            try await client.sendAlertNotification(notification, deviceToken: token)
        case .widgets:
            try await client.sendWidgetsNotification(APNSWidgetsNotification(appID: PushPolicy.app), deviceToken: token)
        }
    }

    /// An alert, with `state` for the phone's Notification Service Extension (`mutable-content`)
    /// when the whole payload stays within APNs' limit; else without it (the extension then has
    /// nothing to write, and the widget push and the widget's own timeline still bring it in line).
    static func alertNotification(_ content: CpAlertContent, timeSensitive: Bool, state: PushBrainState?,
                                  at seconds: Int) -> APNSAlertNotification<AlertPayload> {
        func make(_ state: PushBrainState?) -> APNSAlertNotification<AlertPayload> {
            var notification = APNSAlertNotification(
                alert: APNSAlertNotificationContent(title: .raw(content.title), body: .raw(content.body)),
                expiration: .timeIntervalSince1970InSeconds(seconds + Int(PushPolicy.alertExpiry)),
                priority: .immediately, topic: PushPolicy.app, payload: AlertPayload(brainState: state?.json),
                sound: .default, threadID: PushPolicy.threadId, mutableContent: state == nil ? nil : 1,
                interruptionLevel: timeSensitive ? .timeSensitive : .active)
            notification.collapseID = content.id
            return notification
        }
        let full = make(state)
        guard state != nil else { return full }
        let size = (try? ApnsClients.encoder.encode(full).count) ?? Int.max
        return size <= PushPolicy.alertPayloadLimit ? full : make(nil)
    }

    /// The Live Activity's own alert: it lights the screen and sounds.
    private static func liveAlert(_ content: CpAlertContent) -> APNSAlertNotificationContent {
        APNSAlertNotificationContent(title: .raw(content.title), body: .raw(content.body), sound: .default)
    }

    /// ActivityKit's `timestamp`: the brain's time for the state the content shows
    /// (`CpLiveContent.updatedAt`, `LiveRevision`), not the moment it is sent. The phone stamps its
    /// own updates of a state with the same time, so ActivityKit keeps whichever state is newer
    /// whatever order they arrive in (2026-12-11: a send-time stamp lost to the phone's local
    /// update of the older state made a second later). Content with no brain time: now.
    static func timestamp(_ content: CpLiveContent, at now: Date) -> Int {
        Int((content.activityTimestamp ?? now).timeIntervalSince1970.rounded(.down))
    }

    /// The content's stale date as the phone sets it too (`activityStaleDate`: an offer's deadline,
    /// else 30 minutes after the brain's time for the state), else `staleAfter` from now.
    static func staleDate(_ content: CpLiveContent, at now: Date) -> Int {
        Int((content.activityStaleDate ?? now + PushPolicy.staleAfter).timeIntervalSince1970)
    }

}

/// The account's phone view as the phone reads it from `GET /v1/phone/snapshot` (`now`, `phone`,
/// `target`, `stopTarget`, `capabilities`, `location.plugs.checkedAt`), plus the phone's `scope`,
/// in the API's own encoding: the JSON text an alert carries as `brainState`
/// (`AccountRuntime.pushBrainState`). The phone decodes it with the snapshot's own decoder.
struct PushBrainState: Sendable, Equatable {
    let json: String
}

/// An alert's custom keys: `brainState`, left out when there is none.
struct AlertPayload: Encodable, Sendable {
    let brainState: String?

    private enum CodingKeys: String, CodingKey { case brainState }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(brainState, forKey: .brainState)
    }
}

/// `CpLiveActivityAttributes` as the iPhone's synthesized `Codable` writes it: `accountName` left
/// out when nil.
struct LiveActivityAttributesWire: Encodable, Sendable {
    let accountName: String?
}

/// Which Live Activity push of which run a job is (the runtime's `PushTrack.generation`), so its
/// result can be reported back (`PushCenter.takeOutcomes`).
struct PushTicket: Sendable, Equatable {
    let run: Date
    let generation: Int
}

/// What became of a ticketed push: sent to at least one token, or not (refused, skipped).
struct PushOutcome: Sendable, Equatable {
    let ticket: PushTicket
    let kind: String
    let ok: Bool
}

/// One push waiting in the center's queue.
struct PushJob: Sendable {
    let deviceId: String
    let message: PushMessage
    var ticket: PushTicket? = nil
}
