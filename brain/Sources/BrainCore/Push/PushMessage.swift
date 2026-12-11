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
    /// An alert push (`CpAlertContent`, the iPhone's own copy).
    case alert(CpAlertContent, timeSensitive: Bool)

    static let startKind = "liveStart"

    /// The `push` event's word.
    var kind: String {
        switch self {
        case .liveUpdate: "liveUpdate"
        case .liveStart: Self.startKind
        case .liveEnd: "liveEnd"
        case .alert: "alert"
        }
    }

    /// How a log line names it: a Live Activity push with the phase it shows ("liveUpdate (held)").
    var logName: String {
        switch self {
        case .liveUpdate(let content, _, _), .liveStart(let content, _), .liveEnd(let content, _):
            "\(kind) (\(content.phase.rawValue))"
        case .alert: kind
        }
    }

    /// Replaced by a newer one for the same phone while still queued (never an alert).
    var supersedable: Bool {
        if case .liveUpdate(_, nil, _) = self { return true }
        return false
    }

    /// The tokens of `device` it goes to.
    func tokens(of device: PushDevice) -> [String] {
        switch self {
        case .liveUpdate, .liveEnd: device.activityTokens
        case .liveStart: device.pushToStartToken.map { [$0] } ?? []
        case .alert: device.alertToken.map { [$0] } ?? []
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
        case let .alert(content, timeSensitive):
            let notification = APNSAlertNotification(
                alert: APNSAlertNotificationContent(title: .raw(content.title), body: .raw(content.body)),
                expiration: .timeIntervalSince1970InSeconds(seconds + Int(PushPolicy.alertExpiry)),
                priority: .immediately, topic: PushPolicy.app, payload: EmptyPayload(), sound: .default,
                threadID: PushPolicy.threadId, interruptionLevel: timeSensitive ? .timeSensitive : .active)
            try await client.sendAlertNotification(Self.collapsing(notification, content.id), deviceToken: token)
        }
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

    /// The same alert replacing any earlier one with its id on the phone (`cp.offer`, ...).
    private static func collapsing(_ notification: APNSAlertNotification<EmptyPayload>, _ id: String)
        -> APNSAlertNotification<EmptyPayload> {
        var copy = notification
        copy.collapseID = id
        return copy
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
