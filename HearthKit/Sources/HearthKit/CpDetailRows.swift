import Foundation

/// One row of the ChargePoint details sheet.
public struct CpDetailRow: Equatable, Sendable, Identifiable {
    public let name: String
    public let value: String
    public var id: String { name }

    public init(name: String, value: String) { self.name = name; self.value = value }
}

/// The ChargePoint details sheet's first group, in Android's order (`cpDiscoveryRows`): the
/// building, account and Auto, what the card shows, and when it was checked. The error, vehicle,
/// run plan, levels and counts are in its "Details" section (`cpDetailsSection`, F-107).
/// `state` is the state the card was drawn from (nil when unknown); `now`, when the sheet is read.
public func cpDetailRows(_ display: CpSnapshot, state: CpState?, now: Date = Date()) -> [CpDetailRow] {
    var rows: [CpDetailRow] = []
    func add(_ name: String, _ value: String?) {
        guard let value, !value.isEmpty else { return }
        rows.append(CpDetailRow(name: name, value: value))
    }
    let signedOut = state?.signedOut ?? (display.account == "Signed out")
    add("Building", display.site)
    add("Account", signedOut ? "Signed out" : display.accountName ?? "Account unknown")
    add("Auto", display.autoOn ? "On" : "Off")
    add("Charger", display.goTo ?? state?.charging?.charger)
    add("State", display.railHeadline ?? display.bigAnswer)
    // No Deadline row for an overdue card (OVER_STAYED keeps its deadline only so "Now" is drawn,
    // F-86b), nor for a deadline already past: a past time reads as one still to meet.
    var overstayed = false
    if case .inLine(_, "OVER_STAYED", _, _, _) = state?.waitlist { overstayed = true }
    add("Deadline", display.deadline.flatMap { overstayed || $0 <= now ? nil : HearthTimeFormatter.shortTime($0) })
    if case .inLine(_, "PENDING", _, let offer?, _) = state?.waitlist, offer.startMs > 0 {
        add("Waitlist opens", HearthTimeFormatter.shortTime(Date(timeIntervalSince1970: Double(offer.startMs) / 1000)))
    }
    add("Context", display.railNotes.joined(separator: "\n"))
    add("Snoozes left", state?.snoozesLeft.map(String.init) ?? "Unknown")
    if let charging = state?.charging {
        add("Energy added", (charging.energyKwh.map { String(format: $0 < 1 ? "%.2f" : "%.1f", $0) } ?? "—") + " kWh")
        add("Power", charging.powerKw.map { String(format: "%.1f kW", $0) } ?? "Reading pending")
    }
    for stat in display.stats where stat.label != "Charger" { add(stat.label, stat.value) }
    if display.checkedAt != "—" { add("Checked at", display.checkedAt) }
    return rows
}

/// What the card knows of its Auto run beyond the state (F-107's run plan): whether one is armed,
/// whether its one snooze is spent, and why it stopped, if it did. The phone's own run knows all
/// three; Hearth Brain's answer says only whether Auto is on (`snoozeUsed` and `failure` nil).
public struct CpDetailsRun: Equatable, Sendable {
    public let armed: Bool
    /// nil: not known (brain mode). A snoozed place (PASS) is then read as the snooze spent, and
    /// anywhere else no snooze is promised.
    public let snoozeUsed: Bool?
    /// The run's last failed step, kept until a command clears it; nil: none.
    let failure: Failure?

    /// Why a step failed, and where: the phase and the offer's end it was tried in.
    struct Failure: Equatable, Sendable {
        let reason: String
        let phase: String
        let untilMs: Int64?
    }

    /// Hearth Brain's run: only whether Auto is on.
    public init(armed: Bool, snoozeUsed: Bool? = nil) {
        self.armed = armed; self.snoozeUsed = snoozeUsed; failure = nil
    }

    /// The phone's own run.
    public init(_ run: CpRun) {
        armed = run.armed
        snoozeUsed = run.snoozeUsed
        failure = run.failedReason.isEmpty
            ? nil : Failure(reason: run.failedReason, phase: run.failedState, untilMs: run.failedUntil)
    }

    /// Why the armed run is stopped now: its failure, while `state` is still the phase and offer it
    /// failed in (the engine's own test, `cpAutoDecide`). An older one says nothing about this card.
    func currentFailure(_ state: CpState?) -> String? {
        guard armed, let failure, case .inLine(_, let phase, _, let offer, _) = state?.waitlist,
              failure.phase == phase,
              // An offer with no end is kept as nil, as the engine keeps it.
              failure.untilMs == offer.flatMap({ $0.untilMs > 0 ? $0.untilMs : nil }) else { return nil }
        return failure.reason
    }
}

/// F-107's "Details" section of the ChargePoint details sheet, in its order and only the items
/// present: the full error text, the vehicle, the run plan, every level, then the in-use and
/// offline counts. The widget opens nothing (F-103), so this sheet is the one place they show.
public func cpDetailsSection(_ display: CpSnapshot, state: CpState?, run: CpDetailsRun?) -> [CpDetailRow] {
    var rows: [CpDetailRow] = []
    func add(_ name: String, _ value: String?) {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return }
        rows.append(CpDetailRow(name: name, value: value))
    }
    // The whole sentence, never the rail's short line, when it has one.
    if display.stale { add("Source error", display.statusDescription ?? display.sub) }
    add("Run failure", run?.currentFailure(state))
    add("Vehicle", state?.charging?.vehicle)
    if let run, run.armed { add("Run plan", cpRunPlanSentence(state, run: run)) }
    for floor in state?.floors ?? display.floors {
        add("Level \(floor.level)", "\(floor.free) free of \(floor.total) plugs")
    }
    if let now = state?.now {
        add("In use", "\(now.inUse) plugs")
        add("Offline", "\(now.offline) plugs")
    }
    return rows
}

/// What an armed Auto run does next, in Android's words (`cpDiscoveryRows`' "Run plan"). nil state:
/// the card couldn't be read, so its plan isn't known.
public func cpRunPlanSentence(_ state: CpState?, run: CpDetailsRun) -> String? {
    guard let state else { return nil }
    var phase: String?
    if case .inLine(_, let status, _, _, _) = state.waitlist { phase = status }
    if state.signedOut || state.account.needsReauth { return "Run waiting for sign-in" }
    if state.location == nil { return "Choose location first" }
    if state.charging != nil || phase == "CHARGING" { return "Run completed" }
    if run.snoozeUsed ?? (phase == "PASS") { return "Snooze used. Next offer is kept" }
    switch state.snoozesLeft {
    case nil: return "Accept; check snoozes"
    case 0?: return "Accept; no snoozes"
    // ChargePoint's count isn't the run's: the brain may have used its one snooze already.
    case _? where run.snoozeUsed == nil: return "Accept; check snoozes"
    default: return "Accept, snooze once for \(CP_AUTO_SNOOZE_SECONDS / 60) min, then keep the next offer"
    }
}

/// What the details sheet says when there is no card to show: in brain mode, that Hearth Brain
/// hasn't sent one yet (this iPhone isn't where ChargePoint is set up); else that it isn't set up.
public func cpDetailsEmptyMessage(brainMode: Bool) -> String {
    brainMode ? CpBrainText.notReadYet : "ChargePoint isn't set up on this iPhone yet."
}

/// The card in one sentence (Android's "Summary" row): what VoiceOver reads for the rail.
public func cpDetailSummary(_ display: CpSnapshot) -> String {
    if let description = display.statusDescription, !description.isEmpty { return description }
    return [display.railHeadline, display.bigAnswer, display.unit, display.sub.replacingOccurrences(of: "\n", with: " ")]
        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ". ")
}
