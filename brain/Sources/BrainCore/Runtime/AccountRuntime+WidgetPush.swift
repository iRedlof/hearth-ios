import Foundation
import HearthCore

// The phones' ChargePoint widgets, kept in line with the brain within seconds (2026-12-11, owner:
// "update the widget as soon as something is updated"). Nothing here calls ChargePoint: it reads
// the phone view the runtime already has.
//
// - A WidgetKit push (iOS 26, `PushMessage.widgets`) goes to every phone of the account with a
//   widget token whenever the view's moment changes (`WidgetMoment`): a join, an offer, accepted or
//   held, snoozed, back in line, charging, the end, a lost place, signed out, Auto. The phone then
//   reloads the widget, whose timeline reads the brain. The session's numbers do not count:
//   WidgetKit budgets these reloads (Apple: about 40 to 70 a day), so they are kept for what the
//   owner acts on, and the widget's own timeline catches up the rest. A new place in line alone
//   pushes within its own budget (0.3.23, `WidgetPlacePolicy`).
// - An alert carries only its own words (0.3.5): the widget push is how the widget learns.

/// What a widget push is sent for: the phone view's state and its place in line (a change of the
/// place alone is budgeted, `WidgetPlacePolicy`), without the plug counts or the charging numbers.
struct WidgetMoment: Sendable, Equatable {
    let signedOut: Bool
    let needsReauth: Bool
    /// `notQueued`, or ChargePoint's waitlist state while in line (`IN_QUEUE`, `ACCEPT_PENDING`, ...).
    let waitlist: String
    let offer: CpOffer?
    let charging: Int64?
    let autoOn: Bool
    /// 0.3.9: the offer's speed line (stable for an offer), whether the session's line is the slowed
    /// one (never its kW, which moves every read), and every charger excluded.
    var offerNote: CpPortNote?
    var slowed = false
    /// 0.3.41 (F-66): the session is not drawing power. It takes the place of `slowed` (false while
    /// it holds), so a stop and its end are each one moment, whatever the slowdown does meanwhile.
    var notDrawing = false
    /// 0.3.42 (QA-181): the surfaces say the session's numbers are unavailable: one push as the words
    /// come and one as they go (never the numbers themselves).
    var numbersUnavailable = false
    var zeroIncluded = false
    /// The place in line, while in line and known.
    var place: Int?

    init(_ view: BrainPhoneView) {
        self.init(view.state)
        if view.state.charging == nil { offerNote = view.display.portNote }
        notDrawing = view.chargingPower?.notDrawing ?? false
        slowed = !notDrawing && (view.chargingPower?.slowed ?? false)
        numbersUnavailable = view.chargingNumbersUnavailable
        zeroIncluded = view.zeroIncluded
    }

    init(_ state: CpState) {
        signedOut = state.signedOut
        needsReauth = state.account.needsReauth
        switch state.waitlist {
        case .notQueued:
            waitlist = "notQueued"
            offer = nil
        case let .inLine(place, phase, _, offer, _):
            waitlist = phase
            self.offer = offer
            self.place = place
        }
        charging = state.charging?.sessionId
        autoOn = state.autoOn
    }

    /// The moment without its place in line: what a state push is sent for.
    var withoutPlace: WidgetMoment {
        var moment = self
        moment.place = nil
        return moment
    }
}

/// The widget pushes for "numbers unavailable" alone (QA-181): replies that alternate would push on every
/// read, out of WidgetKit's day (`WidgetPlacePolicy`).
enum WidgetNumbersPolicy {
    /// After the words came and went on the widgets, they get no push of their own for this long. Their going is
    /// pushed whenever a phone may have drawn them (`AccountRuntime.widgetNumbersDrawn`), once, and every other
    /// push and read shows what is true.
    static let gap: TimeInterval = 30 * 60

    /// Whether `moment` differs from the pushed `previous` by the words' coming alone, too soon after `backAt`.
    /// A time ahead of `now` (the clock went back) holds nothing.
    static func holds(_ moment: WidgetMoment, after previous: WidgetMoment, backAt: Date?, now: Date) -> Bool {
        guard moment.numbersUnavailable, !previous.numbersUnavailable, let backAt, now >= backAt,
              now.timeIntervalSince(backAt) < gap else { return false }
        var without = moment
        without.numbersUnavailable = false
        return without.withoutPlace == previous.withoutPlace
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
    /// moment changed. The first view after a start pushes once, unhurried (0.3.12): a delayed
    /// push the restart lost is made good.
    /// `urgent`: a command's result. A new offer is always urgent; any other change waits out
    /// `PushPolicy.widgetGap` after the phone's last widget push (`PushCenter.enqueueWidgets`).
    /// A new place in line alone goes within its budget (`pushPlaceIfBudgeted`); an unknown place
    /// (its read failed) is no change.
    func pushWidgetsIfChanged(urgent: Bool = false) async {
        // While a confirmed command's re-read is owed the view is the one from before it: no push.
        guard reReadRetry == nil, let view = phoneView(at: clock.now()) else { return }
        let moment = WidgetMoment(view)
        guard let previous = widgetMoment else {
            widgetsCarry(moment)
            // The first view after a start: once, unhurried, so a push a restart lost is made good.
            await pushes.enqueueWidgets(urgent: false)
            return
        }
        let wordsWent = widgetNumbersDrawn && !moment.numbersUnavailable
        guard previous.withoutPlace == moment.withoutPlace, !wordsWent else {
            // The pushed moment is kept: the words go at the first reading after the gap, if still true.
            if WidgetNumbersPolicy.holds(moment, after: previous, backAt: widgetNumbersBackAt, now: clock.now()) {
                return
            }
            widgetsCarry(moment)
            return await pushStateChange(moment, from: previous, urgent: urgent)
        }
        guard let place = moment.place, place != previous.place else { return }
        await pushPlaceIfBudgeted(moment)
    }

    /// A widget push of `moment` goes out. The words went with it when a phone may have shown them until now.
    func widgetsCarry(_ moment: WidgetMoment) {
        if widgetNumbersDrawn, !moment.numbersUnavailable { widgetNumbersBackAt = clock.now() }
        widgetNumbersDrawn = moment.numbersUnavailable
        widgetMoment = moment
    }

    /// A phone draws `view` now, by its own read or after a push that is not for its moment.
    func phonesMayDraw(_ view: BrainPhoneView?) {
        if view?.chargingNumbersUnavailable == true { widgetNumbersDrawn = true }
    }

    /// The widget push for a phone command's result alone: the widget then draws the view as it is.
    /// `ofNewView`: the command changed the view too, so this is also that change's one push.
    func pushWidgetsForResult(ofNewView: Bool = false) async {
        let view = phoneView(at: clock.now())
        if ofNewView, let view { widgetsCarry(WidgetMoment(view)) } else { phonesMayDraw(view) }
        await pushes.enqueueWidgets(urgent: true)
    }

    private func pushStateChange(_ moment: WidgetMoment, from previous: WidgetMoment, urgent: Bool) async {
        let offer = moment.offer != nil && moment.offer != previous.offer
        let phones = await pushes.enqueueWidgets(urgent: urgent || offer)
        if phones > 0 { await log.debug("Widget push queued for \(phones) phone(s): the ChargePoint view changed") }
    }
}
