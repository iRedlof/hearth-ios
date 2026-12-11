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

    /// The phone view an alert carries for `scope` (the phone's), in the API's encoding; nil
    /// before a map read has been mapped.
    func pushBrainState(scope: String) -> PushBrainState? {
        let now = clock.now()
        guard let view = phoneView(at: now) else { return nil }
        let body = BrainStateJSON(now: now, scope: scope, view: view, target: currentTarget(),
                                  stopTarget: currentStopTarget(), plugsCheckedAt: plugCounts()?.checkedAt)
        guard let data = try? BrainJSON.encoder(timeZone: config.timeZone).encode(body) else { return nil }
        return PushBrainState(json: String(decoding: data, as: UTF8.self))
    }

    /// `message` with the phone view for `deviceId`'s scope when it is an alert without one.
    func withBrainState(_ message: PushMessage, for deviceId: String) async -> PushMessage {
        guard case let .alert(content, timeSensitive, nil) = message,
              let scope = await pushes.device(deviceId)?.scope else { return message }
        return .alert(content, timeSensitive: timeSensitive, state: pushBrainState(scope: scope))
    }
}

/// An alert's `brainState`: the keys of `GET /v1/phone/snapshot` the phone's brain read decodes
/// (`now`, `phone`, `target`, `stopTarget`, `capabilities`, `location.plugs.checkedAt`), each as
/// the snapshot writes it, and the phone's `scope`, so a phone signed in to another Home Assistant
/// account writes nothing.
struct BrainStateJSON: Encodable {
    let now: Date
    let scope: String
    let view: BrainPhoneView
    let target: CommandTarget?
    let stopTarget: StopTarget?
    let plugsCheckedAt: Date?

    private enum CodingKeys: String, CodingKey { case now, scope, phone, target, stopTarget, capabilities, location }
    private struct Location: Encodable { let plugs: Plugs? }
    private struct Plugs: Encodable { let checkedAt: Date }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(now, forKey: .now)
        try c.encode(scope, forKey: .scope)
        try c.encode(PhoneJSON(view: view), forKey: .phone)
        try c.encodeExplicitly(target.map(TargetJSON.init), forKey: .target)
        try c.encodeExplicitly(stopTarget.map { StopTargetJSON(sessionId: $0.sessionId) }, forKey: .stopTarget)
        try c.encode(CapabilitiesJSON.current, forKey: .capabilities)
        try c.encodeIfPresent(plugsCheckedAt.map { Location(plugs: Plugs(checkedAt: $0)) }, forKey: .location)
    }
}
