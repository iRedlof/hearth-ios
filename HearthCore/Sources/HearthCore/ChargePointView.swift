import Foundation

public enum CpAutoControl: String, Sendable, Codable { case stop, resume, join, signin, disabled }

public func cpAutoControl(_ state: CpState) -> CpAutoControl {
    var queued = false
    var charging = state.charging != nil
    if case let .inLine(_, status, _, _, _) = state.waitlist {
        queued = status != "UNKNOWN"
        charging = charging || status == "CHARGING"
    }
    if state.location == nil || charging { return .disabled }
    if state.signedOut || state.account.needsReauth { return .signin }
    if state.autoOn { return .stop }
    return queued ? .resume : .join
}

/// The core ChargePoint state the card is drawn from. (The Android `CpCard`/`CpRun` carry much more —
/// the full offer/accept/snooze/retry machinery, floor levels, live countdown. This models the states
/// the Beacon hero actually shows; see CpSnapshotMapping for what is summarized.)
public struct CpState: Sendable, Equatable {
    public var signedOut: Bool
    public var account: CpAccount
    public var location: CpLocation?
    public var now: CpNow?
    public var waitlist: CpWaitlist
    public var charging: CpCharging?
    public var autoOn: Bool
    public var floors: [CpFloor]
    /// nil means the allowance has not been confirmed, rather than an available snooze.
    public var snoozesLeft: Int?

    public init(signedOut: Bool, account: CpAccount, location: CpLocation?, now: CpNow?,
                waitlist: CpWaitlist, charging: CpCharging?, autoOn: Bool, floors: [CpFloor] = [],
                snoozesLeft: Int? = nil) {
        self.signedOut = signedOut; self.account = account; self.location = location; self.now = now
        self.waitlist = waitlist; self.charging = charging; self.autoOn = autoOn; self.floors = floors
        self.snoozesLeft = snoozesLeft
    }
}

/// The hero answer + unit + secondary line + action label for a core state (a faithful summary of the
/// Android `cpBeaconView` hero/detail, minus the live-countdown and offer-timing deadlines).
public struct CpAnswer: Sendable, Equatable {
    public var big: String
    public var unit: String
    public var sub: String
    /// The card's one action (QA-73): its words are `primary.label`, from the one table.
    public var primary: CpPrimaryAction
    /// What `big` is (QA-73): a count, a clock time or words.
    public var hero: CpHeroKind

    /// The action's words ("Sign in" / "Join" / "Open" / "Choose location").
    public var action: String { primary.label }

    init(big: String, unit: String, sub: String, primary: CpPrimaryAction, hero: CpHeroKind) {
        self.big = big; self.unit = unit; self.sub = sub; self.primary = primary; self.hero = hero
    }
}

private func fmt1(_ d: Double) -> String {
    String(format: "%.1f", d)
}

public func cpAnswer(_ s: CpState) -> CpAnswer {
    // Signed out / join-session expired → the hero is the sign-in prompt.
    if s.signedOut || s.account.needsReauth {
        // A chosen site means this account was signed in: say why, and what signing in is for.
        // Otherwise the hint keeps "sign-in" whole on its line (a non-breaking hyphen).
        if s.account.text.contains("Signed out") || s.location != nil {
            return CpAnswer(big: "Sign in", unit: "Session expired", sub: "Sign in to join", primary: .signIn, hero: .words)
        }
        return CpAnswer(big: "Sign in", unit: "", sub: "Use its own sign\u{2011}in page", primary: .signIn, hero: .words)
    }
    // Charging → the hero is the live session.
    if let c = s.charging {
        let sub = c.powerKw.map { "\(fmt1($0)) kW now" } ?? "Reading pending"
        let energy = c.energyKwh.map { String(format: $0 < 1 ? "%.2f" : "%.1f", $0) } ?? "—"
        return CpAnswer(big: energy, unit: "kWh added", sub: sub, primary: .open, hero: .count)
    }
    // In line / offered / held.
    if case let .inLine(place, state, stations, offer, auto) = s.waitlist {
        // The holds and the done states come from their one tables (F-98b).
        if let hold = cpLiveHoldStatuses[state] {
            switch hold {
            case .held:
                return CpAnswer(big: state == "DIB_PENDING_PLUG_IN" ? "Held again" : "Held for you",
                                unit: "", sub: "Plug in", primary: .open, hero: .words)
            case .notCharging:
                return CpAnswer(big: "Not charging", unit: "to answer", sub: "Still need to charge?", primary: .open, hero: .words)
            case .unplugged:
                return CpAnswer(big: "Unplugged", unit: "to answer", sub: "Still need to charge?", primary: .open, hero: .words)
            }
        }
        if let done = cpLiveDoneStatuses[state] {
            switch done {
            case .complete:
                return CpAnswer(big: "Done charging", unit: "Done", sub: "Move your car", primary: .open, hero: .words)
            case .overdue:
                return CpAnswer(big: "Move your car", unit: "to move", sub: "Move your car", primary: .open, hero: .words)
            }
        }
        switch state {
        case "ACCEPT_PENDING":
            let who = offer.map { $0.charger }.flatMap { $0.isEmpty ? nil : cpChargerShort($0) }
            return CpAnswer(big: "You're up", unit: "", sub: who ?? "Respond now", primary: .open, hero: .words)
        case "PASS":
            return CpAnswer(big: "Snoozed", unit: "", sub: auto ? "Offer missed" : "Place kept", primary: .open, hero: .words)
        case "CHARGING":
            return CpAnswer(big: "—", unit: "kWh added", sub: "Reading pending", primary: .open, hero: .count)
        case "BLOCKED":
            return CpAnswer(big: "Blocked", unit: "ChargePoint says so", sub: "Check its app", primary: .open, hero: .words)
        case "PENDING":
            let opens = offer.flatMap { $0.startMs > 0 ? Date(timeIntervalSince1970: Double($0.startMs) / 1000) : nil }
            return CpAnswer(big: opens.map(cpClockString) ?? "Soon", unit: "waitlist opens",
                            sub: "\(stations > 0 ? stations : s.location?.deviceIds.count ?? 0) chargers", primary: .open,
                            hero: opens == nil ? .words : .time)
        default: // WAITING and the like
            let chargers = stations > 0 ? stations : (s.location?.deviceIds.count ?? 0)
            return CpAnswer(big: place.map { "#\($0)" } ?? "In line",
                            unit: place != nil ? "place in line" : "",
                            sub: "\(chargers) charger\(chargers == 1 ? "" : "s")", primary: .open,
                            hero: place == nil ? .words : .count)
        }
    }
    // Signed in, idle. Without a chosen location we can't show plug counts → prompt to set one.
    if s.location == nil {
        return CpAnswer(big: "Set up", unit: "Choose a location", sub: "Address, building or ZIP", primary: .location,
                        hero: .words)
    }
    guard let reading = s.now else {
        return CpAnswer(big: "—", unit: "plugs free", sub: "Reading pending", primary: .join, hero: .count)
    }
    return CpAnswer(big: "\(reading.free)", unit: "plugs free", sub: "of \(reading.total) plugs", primary: .join, hero: .count)
}

/// A state-specific manual command button on the ChargePoint card (the iOS take on Android's key
/// row). Held spots open the companion app; only a confirmed allowance exposes Snooze.
public struct CpKey: Sendable, Equatable, Codable {
    public let command: String   // accept | snooze | leave | unsnooze
    public let label: String
    public init(command: String, label: String) { self.command = command; self.label = label }
}

/// The deadline to count down to, for timed states that carry an offer/hold/snooze clock.
public func cpDeadline(_ s: CpState) -> Date? {
    guard case let .inLine(_, state, _, offer?, _) = s.waitlist,
          ["ACCEPT_PENDING", "PENDING_PLUG_IN", "DIB_PENDING_PLUG_IN", "PASS", "CHARGING_FAULT",
           "DIB_PLUG_OUT", "PENDING_PLUG_OUT", "OVER_STAYED"].contains(state),
          offer.untilMs > 0 else { return nil }
    return Date(timeIntervalSince1970: Double(offer.untilMs) / 1000)
}

/// How far apart the Simulator's countdown entries are. On an iPhone the system ticks a widget's
/// timer text every second by itself; the Simulator leaves it still, so there the widget is
/// given an entry per step instead (see `CpProvider.laterDates`).
public let CP_COUNTDOWN_STEP_SECONDS: TimeInterval = 15
/// At most this many countdown entries per timeline (30 minutes at 15 s): a timeline is drawn
/// up front inside the widget extension's small time and memory allowance.
public let CP_COUNTDOWN_MAX_STEPS = 120

/// The moments before `deadline` at which a whole number of steps is left ("14:45", "14:30", …),
/// soonest first. The deadline itself is not one of them: the card changes there, not the clock.
public func cpCountdownStepDates(until deadline: Date, after now: Date,
                                 step: TimeInterval = CP_COUNTDOWN_STEP_SECONDS,
                                 limit: Int = CP_COUNTDOWN_MAX_STEPS) -> [Date] {
    let left = deadline.timeIntervalSince(now)
    guard step > 0, limit > 0, left > step else { return [] }
    // Whole steps still ahead, not counting the one that would land on `now` or on the deadline.
    let ahead = Int((left / step).rounded(.up)) - 1
    return (1...ahead).reversed().prefix(limit).map { deadline.addingTimeInterval(-Double($0) * step) }
}

/// SwiftUI timer ranges must remain ordered, including when a cached offer has expired.
public func cpCountdownInterval(until deadline: Date, now: Date = Date()) -> ClosedRange<Date>? {
    deadline > now ? now...deadline : nil
}

/// The key that leaves Hearth for ChargePoint's own app. It sits on the ChargePoint card, so
/// "app" can only mean that one, and it is short enough to share a row on one line
/// ("Open ChargePoint" wrapped beside "Leave").
public let cpOpenAppKeyLabel = "Open app"

/// ChargePoint's own app, which every "Open app" key opens (`chargepoint://`).
public let cpAppScheme = "chargepoint"
/// ChargePoint's App Store page, opened when the app isn't installed.
public let cpAppStoreURL = URL(string: "https://apps.apple.com/app/id356866743")!

/// Where Hearth sends a link it was opened with, in order of preference, when the link belongs to
/// another app. A widget or Live Activity link always launches Hearth first (WidgetKit can't open
/// another app itself), so Hearth hands `chargepoint://…` on to ChargePoint, else its App Store page.
/// nil: the link is Hearth's own.
public func cpExternalOpenTargets(for url: URL) -> [URL]? {
    guard url.scheme?.lowercased() == cpAppScheme else { return nil }
    return [url, cpAppStoreURL]
}
/// What VoiceOver says for that key: off the card, the app has to be named.
public let cpOpenAppKeySpokenLabel = "Open the ChargePoint app"
/// The longest label that fits half the key row on one line at the standard text size
/// ("Keep charging"). A longer label for a shared row needs a shorter word, not a second line.
public let cpSharedRowKeyLabelLimit = 13

public func cpManualKeys(_ s: CpState) -> [CpKey] {
    if s.signedOut || s.account.needsReauth { return [] }
    if let charging = s.charging {
        return [charging.canStop ? CpKey(command: "stop", label: "Stop") : CpKey(command: "open", label: cpOpenAppKeyLabel)]
    }
    guard case let .inLine(_, state, _, _, _) = s.waitlist else { return [] }
    switch state {
    case "ACCEPT_PENDING":
        return [CpKey(command: "accept", label: "Accept"),
                cpSnoozeMayBeLeft(s.snoozesLeft) ? CpKey(command: "snooze", label: "Snooze") : CpKey(command: "leave", label: "Leave")]
    case "PENDING_PLUG_IN", "DIB_PENDING_PLUG_IN":
        return [CpKey(command: "open", label: cpOpenAppKeyLabel),
                cpSnoozeMayBeLeft(s.snoozesLeft) ? CpKey(command: "snooze", label: "Snooze") : CpKey(command: "leave", label: "Leave")]
    case "PASS": return [CpKey(command: "unsnooze", label: "Rejoin"), CpKey(command: "leave", label: "Leave")]
    case "CHARGING", "PENDING_PLUG_OUT", "OVER_STAYED": return [CpKey(command: "open", label: cpOpenAppKeyLabel)]
    case "CHARGING_FAULT", "DIB_PLUG_OUT": return [CpKey(command: "still", label: "Keep charging"), CpKey(command: "done", label: "I'm done")]
    default: return [CpKey(command: "leave", label: "Leave")]
    }
}
