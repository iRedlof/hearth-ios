import Foundation
import HearthCore

// While the owner is in a ChargePoint queue, the widget and the Live Activity follow it on their own
// (0.3.23, owner 2026-12-16). Nothing here calls ChargePoint itself: it sets when the loop's own
// reads are due, and which widget pushes go.
//
// - A queue with no run (joined in ChargePoint's own app: "seen, not owned") is read at the in-line
//   period in production (`RunCadence.inLine`: 60 s, never faster), not every 5 min. Without a run
//   nothing acts on a deadline (Auto needs one), so there is no near-deadline rate. The sandbox
//   keeps its compiled rule: no read at all without a run (`SandboxRules.allowsIdleReads`).
// - The place in line (account host) is read at a state change and at most every `placeEvery`,
//   run or not. Every extra account-host call is DataDome risk on the owner's real account.
// - A new place alone pushes the widgets, within WidgetKit's budget (`WidgetPlacePolicy`). Offers,
//   other state changes and command results are never rationed by it.

/// The reads while in a queue.
public enum QueueReadPolicy {
    /// The place in line while in line: at a state change, and at most this long after the last.
    public static let placeEvery: TimeInterval = ReadPolicy.mapEvery
    /// The waitlist phases that are a queue the owner waits in or answers: not a finished session
    /// waiting to be unplugged, nor a phase this build does not know.
    static let queuePhases: Set<String> = ["WAITING", "PENDING", "ACCEPT_PENDING", "PENDING_PLUG_IN",
                                           "DIB_PENDING_PLUG_IN", "PASS", "CHARGING_FAULT", "DIB_PLUG_OUT"]

    /// The phases at a charger: the hold before the plug-in and the prompts after it. A run reads
    /// them at `RunCadence.active` (the plug-in is detected within 30 s, 0.3.15), not the in-line floor.
    static let atChargerPhases: Set<String> = ["PENDING_PLUG_IN", "DIB_PENDING_PLUG_IN", "CHARGING_FAULT",
                                               "DIB_PLUG_OUT", "CHARGING"]

    /// Whether a reading shows a queue, with no live session (a charge is read at its own pace).
    static func queued(_ identity: CpObservedIdentity) -> Bool {
        identity.sessionID == nil && queuePhases.contains(identity.phase)
    }

    /// The phases whose deadline gets the near-deadline reads: an offer and a hold, as in
    /// HearthCore's `cpNextReload`. Never a snooze's end (PASS), a still-here prompt or a move-by.
    static let deadlinePhases: Set<String> = CP_HELD.union(["ACCEPT_PENDING"])

    /// The deadline the near-deadline reads lead up to, for an offer or a hold; nil otherwise.
    static func fastReadDeadline(_ identity: CpObservedIdentity) -> Date? {
        guard deadlinePhases.contains(identity.phase), let ms = identity.deadlineMs else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
    }

    /// Whether a run's reading is waiting in line (read at `RunCadence.inLine`): not charging and
    /// not at a charger.
    static func waitsInLine(_ identity: CpObservedIdentity) -> Bool {
        identity.sessionID == nil && !atChargerPhases.contains(identity.phase)
    }
}

/// The widget pushes for a new place in line alone. Apple gives a widget about 40 to 70 reloads a
/// day, and fewer when it rations (the Simulator logged a budget of 8, 2026-12-15). A charging
/// day's moments (join, offer, held, charging, done, Auto, a snooze and back) are about 10, 20 on a
/// day of two charges; 16 place pushes beside them stay under the low end, so the pushes the owner
/// acts on are never the ones WidgetKit drops. A 4-hour queue gets a place push every 15 min.
public enum WidgetPlacePolicy {
    /// At most one place-only push this often per account (so per phone).
    public static let gap: TimeInterval = 15 * 60
    /// At most this many place-only pushes in any `window`.
    public static let perDay = 16
    public static let window: TimeInterval = 24 * 3600
}

/// The place-only widget pushes made in the last `WidgetPlacePolicy.window`. A value type: each
/// push returns a new budget. In memory only: a restart's first view pushes once anyway.
struct WidgetPlaceBudget: Sendable, Equatable {
    let sent: [Date]

    init(sent: [Date] = []) { self.sent = sent }

    /// Whether a place-only push may go at `now`.
    func allows(at now: Date) -> Bool {
        let counted = recent(at: now)
        guard counted.count < WidgetPlacePolicy.perDay else { return false }
        return counted.last.map { now.timeIntervalSince($0) >= WidgetPlacePolicy.gap } ?? true
    }

    /// The budget after a place-only push at `now`.
    func spent(at now: Date) -> WidgetPlaceBudget { WidgetPlaceBudget(sent: recent(at: now) + [now]) }

    /// The pushes that count at `now`. One "in the future" (the clock was stepped back) no longer
    /// counts, so a clock step never stalls the pushes.
    private func recent(at now: Date) -> [Date] {
        sent.filter { $0 <= now && now.timeIntervalSince($0) < WidgetPlacePolicy.window }
    }
}

extension AccountRuntime {
    /// After a good map read with no run, in production: while the reading shows a queue, the next
    /// read at the in-line period (60 s, `RunCadence.inLine`). A failed read keeps the 5-min period, and the map host's
    /// back-off (ruling R15) always wins.
    func planQueueReads(after outcome: CpReadOutcome, readAt now: Date) {
        guard runRecord == nil, freshSessionRefusals == 0, let schedule, schedule.idleReads,
              case .ok = outcome, let identity = auto.lastIdentity, QueueReadPolicy.queued(identity) else { return }
        self.schedule = schedule.withNextMap(min(schedule.nextMap, now + runCadence.inLine))
    }

    /// The view's moment differs from the one pushed only by its place in line: one widget push,
    /// when the budget allows. Otherwise the pushed moment is kept, so the newest place goes at the
    /// first reading after the gap.
    func pushPlaceIfBudgeted(_ moment: WidgetMoment) async {
        let now = clock.now()
        guard widgetPlaceBudget.allows(at: now) else { return }
        let phones = await pushes.enqueueWidgets(urgent: false)
        widgetMoment = moment
        guard phones > 0 else { return }
        widgetPlaceBudget = widgetPlaceBudget.spent(at: now)
        await log.debug("Widget push queued for \(phones) phone(s): a new place in line")
    }
}
