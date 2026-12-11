import Foundation

// MARK: - ChargePoint Live Activity: the Dynamic Island's words
//
// The approved island (Option A, "Timer") puts one line under its clock: what the clock is for,
// by when and the snooze allowance on the left, the charger (or the site) on the right. Every
// part is the approved widget's wording (`CpLiveContent`'s words); this only composes them.

public extension CpLiveContent {
    /// The bottom line's lead: "to accept · By 7:23 AM · 1 snooze left" for your turn and on hold,
    /// "snooze left · Place kept" while snoozed, "Waiting for a charger" in line, "kWh added"
    /// while charging.
    var islandLead: String {
        switch phase {
        case .inLine: return goToLabel
        case .charging: return unitLine ?? word
        // The snoozes left beside "Place kept" once known ("0 snoozes left · Place kept").
        case .snoozed: return snoozedIslandLine ?? [unitLine, noteLine].compactMap { $0 }.joined(separator: " · ")
        case .offer, .held: return [unitLine, railByLine, noteLine].compactMap { $0 }.joined(separator: " · ")
        case .done: return [unitLine, railByLine].compactMap { $0 }.joined(separator: " · ")
        }
    }

    /// The bottom line's quiet end: the charger under its level, else the site (never the charger
    /// a second time when it is already the trailing hero).
    var islandAside: String {
        phase == .inLine ? site : bodyDetail ?? site
    }

    /// The small label over the trailing value: "Go to level", "Back in line at", "Charging at";
    /// in line, "Chargers" over the count.
    var islandValueLabel: String { phase == .inLine ? "Chargers" : goToLabel }

    /// True while the person has something to do before the clock runs out (your turn, on hold,
    /// complete). Nothing is due in line, snoozed or charging: the compact mark dims.
    var isDue: Bool { phase == .offer || phase == .held || phase == .done }
}
