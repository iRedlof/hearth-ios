import Foundation

/// One row of the ChargePoint details sheet.
public struct CpDetailRow: Equatable, Sendable, Identifiable {
    public let name: String
    public let value: String
    public var id: String { name }

    public init(name: String, value: String) { self.name = name; self.value = value }
}

/// The ChargePoint details sheet the card's tap opens, in Android's order (`cpDiscoveryRows`): the
/// building, account and Auto, what the card shows, the plug counts, and when it was checked.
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
        add("Vehicle", charging.vehicle)
        add("Energy added", (charging.energyKwh.map { String(format: $0 < 1 ? "%.2f" : "%.1f", $0) } ?? "—") + " kWh")
        add("Power", charging.powerKw.map { String(format: "%.1f kW", $0) } ?? "Reading pending")
    }
    for stat in display.stats where stat.label != "Charger" { add(stat.label, stat.value) }
    for floor in state?.floors ?? display.floors {
        add("Level \(floor.level)", "\(floor.free) free of \(floor.total) plugs")
    }
    if let now = state?.now {
        add("In use", "\(now.inUse) plugs")
        add("Offline", "\(now.offline) plugs")
    }
    if display.stale { add("Source error", display.statusDescription ?? display.sub) }
    if display.checkedAt != "—" { add("Checked at", display.checkedAt) }
    return rows
}

/// The card in one sentence (Android's "Summary" row): what VoiceOver reads for the rail.
public func cpDetailSummary(_ display: CpSnapshot) -> String {
    if let description = display.statusDescription, !description.isEmpty { return description }
    return [display.railHeadline, display.bigAnswer, display.unit, display.sub.replacingOccurrences(of: "\n", with: " ")]
        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ". ")
}
