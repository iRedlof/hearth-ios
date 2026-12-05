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
    let worded = configured && deadline != nil && !expired && cpRailHeadline(status) != nil
    if worded && status == "PASS" { unit = "snooze left" }
    if worded && CP_MOVE_STATES.contains(status) { unit = "to move" }
    if let deadline {
        if status == "ACCEPT_PENDING" { sub = "By \(cpClockString(deadline))" }
        if ["PENDING_PLUG_IN", "DIB_PENDING_PLUG_IN"].contains(status) {
            sub = worded ? "By \(cpClockString(deadline))" : "Plug in by \(cpClockString(deadline))"
        }
        if status == "PASS" { sub = worded ? "Back at \(cpClockString(deadline))" : "Back in line at \(cpClockString(deadline))" }
        if CP_MOVE_STATES.contains(status) { sub = worded ? "By \(cpClockString(deadline))" : "Move by \(cpClockString(deadline))" }
    } else if configured && (status == "ACCEPT_PENDING" || CP_HELD.contains(status)) {
        sub = "Deadline unknown"
    }
    if expired { sub = "Time elapsed · Refresh to check" }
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
    // Snoozed keeps ChargePoint's own note beside the clock ("Place kept" / "Offer missed").
    if worded && status == "PASS" { notes = [ans.sub] }
    let stats = needsSignIn ? [] : state.charging.map(cpChargingStats) ?? []
    return CpSnapshot(
        site: state.location?.title ?? "ChargePoint",
        account: account,
        bigAnswer: ans.big,
        unit: unit,
        sub: sub,
        plugsFree: plugsFree,
        autoOn: state.autoOn && configured && !charging,
        actionLabel: ans.action,
        keys: cpManualKeys(state),
        deadline: expired ? nil : deadline,
        goTo: goTo,
        floors: configured && !charging && !assigned ? state.floors : [],
        checkedAt: checkedAt,
        freeDetail: freeDetail, showOpen: showPlugs,
        railNotes: notes, stats: stats,
        tone: .orange, autoControl: cpAutoControl(state)).withAccountName(accountName)
        .withRailHeadline(worded ? cpRailHeadline(status) : nil)
}

/// ChargePoint's own state words (its app's "You're Up!", "On Hold", "Not Charging", "Charging Complete"),
/// as Hearth Android's rail names them.
let CP_MOVE_STATES: Set<String> = ["PENDING_PLUG_OUT", "OVER_STAYED"]

func cpRailHeadline(_ status: String) -> String? {
    switch status {
    case "ACCEPT_PENDING": return "You're up"
    case "PENDING_PLUG_IN", "DIB_PENDING_PLUG_IN": return "On hold"
    case "PASS": return "Snoozed"
    case "CHARGING_FAULT": return "Not charging"
    case "DIB_PLUG_OUT": return "Unplugged"
    case "PENDING_PLUG_OUT": return "Complete"
    case "OVER_STAYED": return "Overdue"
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
        rows.append(CpStat(label: "Est. distance", value: miles < 10 ? String(format: "%.1f mi", miles) : "\(Int(miles)) mi"))
    }
    if let seconds = session.seconds ?? session.minutes.map({ $0 * 60 }) {
        let time = seconds >= 3600 ? String(format: "%d h %02d", seconds / 3600, (seconds % 3600) / 60)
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
