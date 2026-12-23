import Foundation

/// Map the core ChargePoint state onto the display snapshot. `email` is the signed-in account (its
/// local part is shown); pass nil when unknown.
public func cpSnapshot(_ state: CpState, email: String?, checkedAt: String, now: Date = Date()) -> CpSnapshot {
    let ans = cpAnswer(state)
    // The part before the "@"; an address with nothing there names no one.
    let accountName = email?.trimmingCharacters(in: .whitespaces)
        .split(separator: "@", omittingEmptySubsequences: false).first
        .map(String.init).flatMap { $0.isEmpty ? nil : $0 }
    let account: String
    if state.signedOut {
        account = "Signed out"
    } else if let local = accountName {
        account = local
    } else {
        account = "Account unknown"
    }
    var status = ""
    var offer: CpOffer?
    if case let .inLine(_, value, _, assignment, _) = state.waitlist { status = value; offer = assignment }
    let charging = state.charging != nil || status == "CHARGING"
    let configured = !state.signedOut && !state.account.needsReauth && state.location != nil
    let idle = status.isEmpty || status == "UNKNOWN"
    let showPlugs = configured && !charging && idle
    let plugsFree = (showPlugs ? state.now : nil).map { "\($0.free) of \($0.total) free" }
    let assigned = ["ACCEPT_PENDING", "PENDING_PLUG_IN", "DIB_PENDING_PLUG_IN", "CHARGING_FAULT",
                    "DIB_PLUG_OUT", "PENDING_PLUG_OUT", "OVER_STAYED", "BLOCKED"].contains(status)
    let goTo = configured && assigned ? offer?.charger.nilIfEmpty : nil
    let deadline = configured ? cpDeadline(state) : nil
    let expired = deadline.map { $0 <= now } ?? false
    var sub = ans.sub
    var unit = ans.unit
    if configured {
        if status == "ACCEPT_PENDING" { unit = "to accept" }
        if CP_HELD.contains(status) { unit = status == "DIB_PENDING_PLUG_IN" ? "to plug in again" : "to plug in" }
    }
    // Under ChargePoint's state word the lines follow Android's rail: what the clock is for, then by when.
    // The move states keep their word past their time (QA-65 / F-86a: "Overdue", "Complete").
    let worded = configured && deadline != nil && (!expired || CP_MOVE_STATES.contains(status))
        && cpRailHeadline(status) != nil
    if worded && status == "PASS" { unit = "snooze left" }
    if worded && CP_MOVE_STATES.contains(status) { unit = "to move" }
    if let deadline {
        if status == "ACCEPT_PENDING" { sub = "By \(cpClockString(deadline))" }
        if ["PENDING_PLUG_IN", "DIB_PENDING_PLUG_IN"].contains(status) {
            sub = worded ? "By \(cpClockString(deadline))" : "Plug in by \(cpClockString(deadline))"
        }
        if status == "PASS" { sub = worded ? "Back at \(cpClockString(deadline))" : "Back in line at \(cpClockString(deadline))" }
        // A move state past `untilMs` (F-86b): no capture says `untilMs` is its move-by time, so
        // no time is shown, only "Past move-by" (never "Time elapsed").
        if CP_MOVE_STATES.contains(status) {
            sub = expired ? cpPastMoveByLine
                : worded ? "By \(cpClockString(deadline))" : "Move by \(cpClockString(deadline))"
        }
    } else if configured && (status == "ACCEPT_PENDING" || CP_HELD.contains(status)) {
        sub = "Deadline unknown"
    }
    if expired && !CP_MOVE_STATES.contains(status) { sub = "Time elapsed · Refresh to check" }
    let freeDetail = showPlugs ? state.now.map {
        ["of \($0.total) plugs", "\($0.inUse) in use", "\($0.offline) offline"]
    } ?? [] : []
    if !freeDetail.isEmpty { sub = "" }
    // Sign-in is the whole answer: nothing from the last reading is repeated beside it.
    let needsSignIn = state.signedOut || state.account.needsReauth
    var notes: [String] = []
    if needsSignIn { notes = [] }
    else if charging { notes = ["Charging"] + [state.charging?.vehicle].compactMap { $0 } }
    else if status == "ACCEPT_PENDING" || CP_HELD.contains(status) {
        notes = (worded ? [] : [ans.big]) + (state.snoozesLeft.map { [$0 > 0 ? "\($0) snooze\($0 == 1 ? "" : "s") left" : "No snoozes left"] } ?? [])
    }
    // An allowance not yet confirmed is said, not left out.
    if configured && state.snoozesLeft == nil && (status == "ACCEPT_PENDING" || CP_HELD.contains(status)) {
        notes.append(cpCheckSnoozesLine)
    }
    // Snoozed keeps ChargePoint's own note beside the clock ("Place kept" / "Offer missed").
    if worded && status == "PASS" { notes = [ans.sub] }
    // Overstayed: the move-by time has passed, so no clock runs under "Overdue".
    let overdue = worded && status == "OVER_STAYED"
    // OVER_STAYED reads "Overdue / Now / Past move-by" before and after `untilMs` alike (F-86b).
    if overdue { sub = cpPastMoveByLine }
    let stats = needsSignIn ? [] : state.charging.map(cpChargingStats) ?? []
    let unknownOffer = configured && status == "ACCEPT_PENDING" && deadline == nil
    var keys = cpManualKeys(state)
    // An offer whose deadline can't be read offers a fresh check, not an Accept that may be stale.
    // With a charging session open the second key is the session's own (Stop, or Open app):
    // Leave needs no session, so it would be refused (F-86b review).
    if unknownOffer {
        keys = [CpKey(command: cpCheckAgainCommand, label: "Check again")]
            + (charging ? cpManualKeys(state) : [CpKey(command: "leave", label: "Leave")])
    }
    // An offer whose deadline has passed can't be accepted here; ChargePoint's app is the way on (Android parity).
    // With a charging session open its own key stays: Leave needs no session (F-86b review).
    if configured && status == "ACCEPT_PENDING" && expired && !charging { keys = cpElapsedKeys }
    // Past its time a fault / plug-out prompt can't be answered here: the rules refuse Keep
    // charging / I'm done once `deadlineMs <= now` (F-86a), so it never offers them, nor a Leave
    // ChargePoint isn't known to take in those phases (F-86c): Open app only. With a charging
    // session open its own key (Stop, or Open app) stays.
    if configured && CP_ASKING_STATES.contains(status) && expired && !charging { keys = cpAskingElapsedKeys }
    // While Auto runs, Accept takes the offer now rather than at Auto's time (Android "Accept now").
    if configured && !charging && state.autoOn {
        keys = keys.map { $0.command == "accept" ? CpKey(command: "accept", label: "Accept now") : $0 }
    }
    var snapshot = CpSnapshot(
        site: state.location?.title ?? "ChargePoint",
        account: account,
        bigAnswer: ans.big,
        unit: unit,
        sub: sub,
        plugsFree: plugsFree,
        autoOn: state.autoOn && configured && !charging,
        actionLabel: ans.action,
        keys: cpManualKeys(state),
        // OVER_STAYED keeps its deadline past `untilMs`: the view draws `clockText` ("Now") only
        // while one is set, so it is drawn the same before and after (F-86b).
        deadline: expired && status != "OVER_STAYED" ? nil : deadline,
        goTo: goTo,
        floors: configured && !charging && !assigned ? state.floors : [],
        checkedAt: checkedAt,
        // Charging when the session lapsed: Sign in, and ChargePoint's own app to manage the
        // charge meanwhile (Android's expired-charging keys).
        freeDetail: freeDetail, showOpen: showPlugs || (needsSignIn && charging),
        railNotes: notes, stats: stats,
        tone: .orange, autoControl: cpAutoControl(state)).withAccountName(accountName)
        .withRailHeadline(worded ? cpRailHeadline(status)
            : configured ? cpUntimedHeadline(status: status, place: cpPlace(state), charging: charging,
                                             idle: showPlugs && state.now != nil) : nil)
    snapshot.keys = keys
    snapshot.subIsDeadline = overdue || deadline != nil && !expired && (sub.hasPrefix("By ")
        || sub.hasPrefix("Back at ") || sub.hasPrefix("Plug in by ") || sub.hasPrefix("Move by "))
    if overdue { snapshot.clockText = cpOverdueClock }
    if unknownOffer { snapshot.goToLabel = cpAssignedLevelLabel }
    if configured && status == "PENDING_PLUG_OUT" {
        snapshot.goToLabel = cpRailHeadline(status) ?? cpGoToLabel
        snapshot.goToLabelIsStatus = true
    }
    snapshot.setupSentence = cpSetupSentence(needsSignIn: needsSignIn, location: state.location)
    // QA-73: the hero's kind and the one action, from the same answer as their words.
    snapshot.heroKind = ans.hero.rawValue
    snapshot.setPrimaryAction(ans.primary)
    return snapshot
}

/// The key that checks an offer again when its deadline can't be read.
public let cpCheckAgainCommand = "check"
let cpCheckSnoozesLine = "Check snoozes"
let cpPastMoveByLine = "Past move-by"
let cpOverdueClock = "Now"
let cpAssignedLevelLabel = "Assigned level"

/// The body's one sentence while there is nothing to show yet (Android's setup body).
func cpSetupSentence(needsSignIn: Bool, location: CpLocation?) -> String? {
    guard location == nil else { return nil }
    return needsSignIn ? "Sign in to join Waitlist and see your place in line."
        : "Pick the site whose plugs Auto watches"
}

private func cpPlace(_ state: CpState) -> Int? {
    if case let .inLine(place, _, _, _, _) = state.waitlist { return place }
    return nil
}

/// The state word above an untimed rail's number, so every ChargePoint rail reads word first:
/// "Join" over the plugs free, "In line" over the place, "Charging" over the energy, "Pending"
/// over the time the waitlist opens.
func cpUntimedHeadline(status: String, place: Int?, charging: Bool, idle: Bool) -> String? {
    if charging { return "Charging" }
    if idle { return "Join" }
    if status == "PENDING" { return "Pending" }
    if status == "WAITING", place != nil { return "In line" }
    return nil
}

/// ChargePoint's own state words (its app's "You're Up!", "On Hold", "Not Charging", "Charging Complete"),
/// as Hearth Android's rail names them.
let CP_MOVE_STATES: Set<String> = ["PENDING_PLUG_OUT", "OVER_STAYED"]
/// ChargePoint's questions with a deadline: answered by Keep charging / I'm done (`.still`/`.done`).
let CP_ASKING_STATES: Set<String> = ["CHARGING_FAULT", "DIB_PLUG_OUT"]

func cpRailHeadline(_ status: String) -> String? {
    // The holds and the done states come from their one tables (F-98b), so the words, the Live
    // Activity's phase and its kinds can't drift apart.
    if let hold = cpLiveHoldStatuses[status] {
        switch hold {
        case .held: return "On hold"
        case .notCharging: return "Not charging"
        case .unplugged: return "Unplugged"
        }
    }
    if let done = cpLiveDoneStatuses[status] {
        switch done {
        case .complete: return "Complete"
        case .overdue: return "Overdue"
        }
    }
    switch status {
    case "ACCEPT_PENDING": return "You're up"
    case "PASS": return "Snoozed"
    default: return nil
    }
}

/// The rail's detail lines. Beside the account footer there is one line fewer, so the last two
/// ("9 in use", "4 offline") share a line.
public func cpRailDetailLines(_ lines: [String], withAccount: Bool) -> [String] {
    guard withAccount, lines.count >= 3 else { return lines }
    return Array(lines.dropLast(2)) + [lines.suffix(2).joined(separator: " · ")]
}

private func cpChargingStats(_ session: CpCharging) -> [CpStat] {
    var rows: [CpStat] = []
    if let miles = session.miles {
        rows.append(CpStat(label: "Est. distance", value: miles < 10 ? String(format: "%.1f mi", miles) : String(format: "%.0f mi", miles.rounded(.towardZero))))
    }
    if let seconds = session.seconds ?? session.minutes.map({ $0 * 60 }) {
        let time = seconds >= 3600 ? String(format: "%dh %02dm", seconds / 3600, (seconds % 3600) / 60)
            : seconds >= 60 ? String(format: "%dm %02ds", seconds / 60, seconds % 60) : "\(seconds)s"
        rows.append(CpStat(label: "Time elapsed", value: time))
    }
    if let charger = session.charger, !charger.isEmpty {
        let name = [cpChargerShort(charger), cpLevelOf(charger)].compactMap { $0 }.joined(separator: " · ")
        rows.append(CpStat(label: "Charger", value: name))
    }
    return rows
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
