import Foundation
import HearthCore

// The phones' ChargePoint widgets, kept in line with the brain within seconds (2026-12-11, owner:
// "update the widget as soon as something is updated"). Nothing here calls ChargePoint: it reads
// the phone view the runtime already has.
//
// - A WidgetKit push (iOS 26, `PushMessage.widgets`) goes to every phone of the account with a
//   widget token whenever the view's moment changes (`WidgetMoment`): a join, an offer, accepted or
//   held, snoozed, back in line, charging, the end, a lost place, signed out, Auto. The phone then
//   reloads the widget, whose timeline reads the brain. The place in line alone and the session's
//   numbers do not count: WidgetKit budgets these reloads (Apple: about 40 to 70 a day), so they
//   are kept for what the owner acts on, and the widget's own timeline catches up the rest.
// - Every alert push carries the phone view itself (`brainState`), so the phone's Notification
//   Service Extension can write the widget's cache and reload it before the alert shows, also on
//   an iOS before widget pushes.

/// What a widget push is sent for: the phone view's state, without the place in line, the plug
/// counts or the charging numbers.
struct WidgetMoment: Sendable, Equatable {
    let signedOut: Bool
    let needsReauth: Bool
    /// `notQueued`, or ChargePoint's waitlist state while in line (`IN_QUEUE`, `ACCEPT_PENDING`, ...).
    let waitlist: String
    let offer: CpOffer?
    let charging: Int64?
    let autoOn: Bool

    init(_ state: CpState) {
        signedOut = state.signedOut
        needsReauth = state.account.needsReauth
        switch state.waitlist {
        case .notQueued:
            waitlist = "notQueued"
            offer = nil
        case let .inLine(_, phase, _, offer, _):
            waitlist = phase
            self.offer = offer
        }
        charging = state.charging?.sessionId
        autoOn = state.autoOn
    }
}

extension AccountRuntime {
    /// When the run's snooze ends (`PASS` and its deadline, from the last reading), while it is to
    /// come: the loop wakes then (`nextWake`), draws the account back in line
    /// (`BrainPhone.snoozeEnded`) and pushes the widgets and the Live Activity, with no
    /// ChargePoint call of its own (a read due then is the run's own).
    func snoozeEnd() -> Date? {
        guard runRecord != nil, let identity = auto.lastIdentity, identity.phase == "PASS",
              let ms = identity.deadlineMs else { return nil }
        let end = Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
        return end > clock.now() ? end : nil
    }

    /// After each reading and each command: a widget push to the account's phones when the
    /// moment changed. The first view after a start only sets the baseline (the phones' widgets
    /// read the brain on their own timeline), so a restart pushes nothing.
    func pushWidgetsIfChanged() async {
        guard let view = phoneView(at: clock.now()) else { return }
        let moment = WidgetMoment(view.state)
        let previous = widgetMoment
        widgetMoment = moment
        guard let previous, previous != moment else { return }
        let phones = await pushes.enqueueWidgets()
        if phones > 0 { await log.debug("Widget push queued for \(phones) phone(s): the ChargePoint view changed") }
    }

    /// The phone view an alert carries for `scope` (the phone's), in the API's encoding and
    /// redacted to what the widget draws (`PushBrainRedaction`); nil before a map read has been
    /// mapped, or when it cannot be encoded.
    func pushBrainState(scope: String) -> PushBrainState? {
        let now = clock.now()
        guard let view = phoneView(at: now) else { return nil }
        let body = BrainStateJSON(now: now, scope: scope, accountId: id.rawValue, view: view,
                                  acceptMode: settings.acceptMode.rawValue, watchOnly: settings.watchOnly,
                                  plugsCheckedAt: plugCounts()?.checkedAt)
        do {
            let data = try BrainJSON.encoder(timeZone: config.timeZone).encode(body)
            return PushBrainState(json: try PushBrainRedaction.redacted(data))
        } catch {
            // Not sent rather than sent unredacted: the alert goes without it.
            return nil
        }
    }

    /// `message` with the phone view for `deviceId`'s scope when it is an alert without one.
    func withBrainState(_ message: PushMessage, for deviceId: String) async -> PushMessage {
        guard case let .alert(content, timeSensitive, nil) = message,
              let scope = await pushes.device(deviceId)?.scope else { return message }
        return .alert(content, timeSensitive: timeSensitive, state: pushBrainState(scope: scope))
    }
}

/// An alert's `brainState` before redaction: the keys of `GET /v1/phone/snapshot` the phone's
/// brain read decodes (`now`, `phone`, `capabilities`, `location.plugs.checkedAt`, and
/// `settings.acceptMode`/`watchOnly`, which the record keeps for the join sheet), each as the
/// snapshot writes it, plus the phone's `scope` and the brain's `accountId`, so a phone signed in
/// to another Home Assistant account, or linked to another brain account, writes nothing. No
/// `target` or `stopTarget`: they name device and session ids, and the phone keeps its own until
/// its next read.
struct BrainStateJSON: Encodable {
    let now: Date
    let scope: String
    let accountId: String
    let view: BrainPhoneView
    let acceptMode: String
    let watchOnly: Bool
    let plugsCheckedAt: Date?

    private enum CodingKeys: String, CodingKey {
        case now, scope, accountId, phone, capabilities, location, settings
    }
    private struct Location: Encodable { let plugs: Plugs? }
    private struct Plugs: Encodable { let checkedAt: Date }
    private struct Settings: Encodable { let acceptMode: String; let watchOnly: Bool }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(now, forKey: .now)
        try c.encode(scope, forKey: .scope)
        try c.encode(accountId, forKey: .accountId)
        try c.encode(PhoneJSON(view: view), forKey: .phone)
        try c.encode(CapabilitiesJSON.current, forKey: .capabilities)
        try c.encode(Settings(acceptMode: acceptMode, watchOnly: watchOnly), forKey: .settings)
        try c.encodeIfPresent(plugsCheckedAt.map { Location(plugs: Plugs(checkedAt: $0)) }, forKey: .location)
    }
}

/// What an alert's phone view never carries (2026-12-11 privacy ruling): only what the widget
/// draws goes on the wire, through Apple. Out: the email's local part (`display.account`,
/// `display.accountName`), the street address and the bounds, every device id, and the status
/// prose (`state.account.text`, `display.statusDescription`). The phone puts its own stored
/// values back (`CpBrainPushedState`).
enum PushBrainRedaction {
    /// Key paths removed, from the `brainState` root.
    static let removed: [[String]] = [
        ["phone", "display", "account"], ["phone", "display", "accountName"],
        ["phone", "display", "statusDescription"], ["phone", "display", "origin"],
        ["phone", "display", "brainOrigin"],
        ["phone", "state", "account", "text"],
        ["phone", "state", "location", "address"], ["phone", "state", "location", "city"],
        ["phone", "state", "location", "state"], ["phone", "state", "location", "bounds"],
        ["phone", "state", "location", "deviceIds"],
        ["phone", "state", "waitlist", "offer", "deviceId"],
    ]

    /// The JSON text of `data` without `removed`, keys sorted, slashes unescaped.
    static func redacted(_ data: Data) throws -> String {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw RedactionFailed()
        }
        let kept = removed.reduce(object) { without($1[...], in: $0) }
        let text = try JSONSerialization.data(withJSONObject: kept, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(decoding: text, as: UTF8.self)
    }

    private static func without(_ path: ArraySlice<String>, in object: [String: Any]) -> [String: Any] {
        guard let key = path.first else { return object }
        var copy = object
        if path.count == 1 {
            copy[key] = nil
        } else if let child = object[key] as? [String: Any] {
            copy[key] = without(path.dropFirst(), in: child)
        }
        return copy
    }

    struct RedactionFailed: Error {}
}
