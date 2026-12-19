import Foundation

// QA-61, QA-62, QA-63: which lines the ChargePoint Live Activity draws, so its keys are always
// whole and every stage says something. Words only; the views lay them out
// (Shared/CpLiveLockScreenView.swift, Shared/CpLiveIslandViews.swift).

/// The detail line while charging before ChargePoint has numbers (F-81; Android's
/// ChargePointBeaconModel "Reading pending", the widget's `CpAnswer` sub).
public let cpLiveReadingPendingLine = "Reading pending"

/// QA-61: the Lock Screen's speed line (the port note) gives its place to the step's "Tap again"
/// caption, so the line above the keys never pushes them off the card.
public func cpLiveLockShowsPortNote(_ content: CpLiveContent) -> Bool {
    cpLiveDetailNote(content) != nil && cpLiveStepCaption(content) == nil
}

/// QA-61, QA-63: in the expanded island the step's "Tap again" caption takes the lead line's place.
public func cpLiveIslandShowsLead(_ content: CpLiveContent) -> Bool {
    cpLiveStepCaption(content) == nil
}

/// The rail's (and the island's) number: as `hero`, and "—" while charging with no energy yet.
public func cpLiveHero(_ content: CpLiveContent) -> String? {
    content.hero ?? (content.phase == .charging ? "—" : nil)
}

/// The line naming that number: as `unitLine`, and "kWh added" under the charging "—".
public func cpLiveUnitLine(_ content: CpLiveContent) -> String? {
    content.unitLine ?? (content.phase == .charging ? "kWh added" : nil)
}

/// The line under the charger: the brain's port note (its speed, or its "Charging numbers
/// unavailable" once it says so), else "Reading pending" while charging with no energy yet.
public func cpLiveDetailNote(_ content: CpLiveContent) -> CpPortNote? {
    if let note = content.portNote { return note }
    guard content.phase == .charging, content.kwh == nil else { return nil }
    return CpPortNote(cpLiveReadingPendingLine, slowed: false)
}

/// The expanded island's bottom lead. Charging says what the number is ("kWh added"), never the
/// word the island already shows ("Charging").
public func cpLiveIslandLeadLine(_ content: CpLiveContent) -> String {
    content.phase == .charging ? (cpLiveUnitLine(content) ?? content.islandLead) : content.islandLead
}

/// Whether the expanded island draws the detail line (`cpLiveDetailNote`): not under a time bar
/// and keys, where its 160 pt would push the keys out (`cpLiveIslandShowsPortNote`).
public func cpLiveIslandShowsDetail(_ content: CpLiveContent) -> Bool {
    cpLiveDetailNote(content) != nil && !(content.isTimed && !content.keys.isEmpty)
}

/// The compact island's trailing glyph when it has no number to show (HIG: one glyph and one
/// number), so it is never the bare mark alone.
public enum CpLiveCompactGlyph: String, Sendable {
    /// Charging before the energy is known: a bolt.
    case charging
    /// In line before the place is known: waiting.
    case inLine
}

public func cpLiveCompactGlyph(_ content: CpLiveContent) -> CpLiveCompactGlyph? {
    guard !content.isTimed, content.hero == nil else { return nil }
    switch content.phase {
    case .charging: return .charging
    case .inLine: return .inLine
    default: return nil
    }
}
