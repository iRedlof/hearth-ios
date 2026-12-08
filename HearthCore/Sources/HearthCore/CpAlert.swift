import Foundation

/// Which ChargePoint alerts the user wants (ported from Android's `note_*` prefs — all default ON).
/// The five events here are the Alerts page's switches; `move` is Android's `note_move` ("Done
/// charging"). Drive-now / failed / signed-out / done / plugged-in are not represented: they always
/// fire (see `cpAlertAllowed`), matching Android's "Always sent" row.
public struct CpAlertPrefs: Sendable, Equatable {
    public var offer: Bool
    public var accepted: Bool
    public var snoozed: Bool
    public var second: Bool
    public var move: Bool

    public init(offer: Bool = true, accepted: Bool = true, snoozed: Bool = true, second: Bool = true,
                move: Bool = true) {
        self.offer = offer
        self.accepted = accepted
        self.snoozed = snoozed
        self.second = second
        self.move = move
    }
}

/// ChargePoint's phase once the car has finished charging and should be moved.
public let CP_DONE_CHARGING_PHASE = "PENDING_PLUG_OUT"

/// "Done charging" fires once, when a read sees the session reach `PENDING_PLUG_OUT` from another
/// known phase. The first read after sign-in (no earlier phase) and repeated reads of the same phase
/// stay quiet, so a refresh never repeats it.
public func cpDoneChargingReached(previousPhase: String?, phase: String) -> Bool {
    guard let previousPhase else { return false }
    return phase == CP_DONE_CHARGING_PHASE && previousPhase != CP_DONE_CHARGING_PHASE
}

/// Should this alert be posted given the user's prefs? The four gated events honor their toggle; the
/// operational ones always fire. Mirrors Android `cpAutoShouldNotify`.
public func cpAlertAllowed(_ alert: CpAlert, prefs: CpAlertPrefs) -> Bool {
    switch alert {
    case .offer: return prefs.offer
    case .secondOffer: return prefs.second
    case .accepted: return prefs.accepted
    case .snoozed: return prefs.snoozed
    case .doneCharging: return prefs.move
    case .driveNow, .failed, .signedOut, .done, .pluggedIn: return true
    }
}

/// A ready-to-post local notification: title/body already substituted, plus a stable id for de-dupe.
public struct CpAlertContent: Sendable, Equatable {
    public let title: String
    public let body: String
    public let id: String

    public init(title: String, body: String, id: String) {
        self.title = title
        self.body = body
        self.id = id
    }
}

/// The verbatim ChargePoint auto copy (ported from Android `cpAutoNote`). `who` = short charger name
/// or "your charger"; `by` = the deadline clock or "the deadline" (see `cpAlertSubjects`).
public func cpAlertContent(_ alert: CpAlert, who: String, by: String) -> CpAlertContent {
    switch alert {
    case .offer:
        return CpAlertContent(title: "Your turn", body: "I'll accept \(who) at the deadline.", id: "cp.offer")
    case .secondOffer:
        return CpAlertContent(title: "Your turn again", body: "I'll accept — no snooze left after this.", id: "cp.second")
    case .accepted:
        return CpAlertContent(title: "Accepted \(who)", body: "Held — plug in by \(by). I'll take the next step.", id: "cp.accepted")
    case .snoozed:
        return CpAlertContent(title: "Snoozed", body: "Back in line about an hour. Still automating.", id: "cp.snoozed")
    case .driveNow:
        return CpAlertContent(title: "🚗 Drive now", body: "Spot held — plug in by \(by). No snooze left.", id: "cp.driveNow")
    case .failed:
        return CpAlertContent(title: "Couldn't do it — your turn", body: "Tap to handle it yourself before \(by).", id: "cp.failed")
    case .signedOut:
        return CpAlertContent(title: "Signed out of ChargePoint", body: "Sign in again to keep the widget live.", id: "cp.signedOut")
    case .done:
        return CpAlertContent(title: "Charging — all set", body: "Auto-waitlist done.", id: "cp.done")
    case .doneCharging:
        // Android `cpMoveDoneNote`: "Charging complete", "<charger> · move by 2:15 PM" / "move soon".
        let move = by == CP_ALERT_UNKNOWN_DEADLINE ? "move soon" : "move by \(by)"
        return CpAlertContent(title: "Charging complete", body: "\(cpCapitalized(who)) · \(move)", id: "cp.doneCharging")
    case .pluggedIn:
        // Android `CpAutoEvent.PluggedIn`.
        return CpAlertContent(title: "Car's plugged in. Start charging by \(by)",
            body: "\(cpCapitalized(who)). Auto won't snooze this hold while the car reads plugged in at Work; "
                + "if its reading goes old, Auto snoozes as before. Start in the ChargePoint app by \(by).",
            id: "cp.pluggedIn")
    }
}

/// What `by` says when the deadline is not known.
public let CP_ALERT_UNKNOWN_DEADLINE = "the deadline"

private func cpCapitalized(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }

/// Derive the `who` / `by` substitutions from a `userStatus` body: the current offer's charger
/// short-name and deadline clock, each with a graceful fallback when the offer isn't present.
public func cpAlertSubjects(_ statusJson: String) -> (who: String, by: String) {
    guard case let .inLine(_, _, _, offer?, _) = cpWaitlistFrom(statusJson, nil) else {
        return ("your charger", CP_ALERT_UNKNOWN_DEADLINE)
    }
    let short = cpChargerShort(offer.charger)
    let who = short.isEmpty ? "your charger" : short
    let by = offer.untilMs > 0
        ? cpClockString(Date(timeIntervalSince1970: Double(offer.untilMs) / 1000))
        : CP_ALERT_UNKNOWN_DEADLINE
    return (who, by)
}
