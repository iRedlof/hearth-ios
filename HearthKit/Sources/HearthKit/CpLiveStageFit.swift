import Foundation

// QA-61, QA-62, QA-63: which lines the ChargePoint Live Activity draws, so its keys are always
// whole and every stage says something. Words only; the island lays them out
// (Shared/CpLiveIslandViews.swift); the Lock Screen draws the one card (`CpCardView`, QA-73).

/// The detail line while charging before ChargePoint has numbers (F-81; Android's
/// ChargePointBeaconModel "Reading pending", the widget's `CpAnswer` sub).
public let cpLiveReadingPendingLine = "Reading pending"
/// What the charging number is.
public let cpLiveKwhAddedLine = "kWh added"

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
    content.phase == .charging ? cpLiveKwhAddedLine : content.unitLine
}

/// The line under the charger: the brain's port note, else "Reading pending" while charging with
/// the power unknown. The brain sends a charging line only with the power (`cpChargingPortNote`)
/// or, once ChargePoint gives no numbers, its "Charging numbers unavailable" line, so with no
/// line the power is unknown (Android: `charging && powerKw == null`); the phone's own store
/// passes the same line (`CpLiveActivityController.readStore`).
public func cpLiveDetailNote(_ content: CpLiveContent) -> CpPortNote? {
    if let note = content.portNote { return note }
    return content.phase == .charging ? CpPortNote(cpLiveReadingPendingLine, slowed: false) : nil
}

/// The expanded island's bottom lead. Charging says what the number is ("kWh added"), never the
/// word the island already shows ("Charging").
public func cpLiveIslandLeadLine(_ content: CpLiveContent) -> String {
    content.phase == .charging ? cpLiveKwhAddedLine : content.islandLead
}

/// Whether the expanded island draws the detail line (`cpLiveDetailNote`): not under a time bar
/// and keys, where ActivityKit's 160 pt would push the keys out (render 08, review of #173). The
/// Lock Screen always draws it unless "Tap again" takes its place.
public func cpLiveIslandShowsDetail(_ content: CpLiveContent) -> Bool {
    cpLiveDetailNote(content) != nil && !(content.isTimed && cpLiveIslandHasKeys(content))
}

/// Whether the island draws a key row at all (F-101a, as approved): in the timed stages and while
/// a key's step is open; never in line or charging, where the tracker and the facts show.
public func cpLiveIslandDrawsKeys(_ content: CpLiveContent) -> Bool {
    content.pendingStep != nil || (content.phase != .inLine && content.phase != .charging)
}

/// Whether the island draws a key row: where it shows keys (`cpLiveIslandDrawsKeys`), the card's
/// keys (F-101: which keys and routes are the card's), or a running command's word.
public func cpLiveIslandHasKeys(_ content: CpLiveContent, now: Date = Date()) -> Bool {
    guard cpLiveIslandDrawsKeys(content) else { return false }
    let island = cpLiveIslandKeys(content, now: now)
    return island.working != nil || !island.keys.isEmpty
}

/// The line over the island's keys: an early tap's "Tap again" (QA-61).
public func cpLiveIslandCaption(_ content: CpLiveContent) -> String? { cpLiveStepCaption(content) }

/// A failed or unanswered step's words beside its keys ("Couldn't accept", "No response").
public func cpLiveIslandFailure(_ content: CpLiveContent) -> String? { cpLiveFailedButtons(content)?.title }

/// The expanded island's detail line: two lines only with no keys (a charging card's "Charging
/// numbers unavailable from ChargePoint · move by …"); beside keys one, as an offer, hold or done
/// stage without a timer has them, where two lines are not measured against 160 pt.
public func cpLiveIslandNoteLines(_ content: CpLiveContent) -> Int {
    cpLiveIslandHasKeys(content) ? 1 : 2
}

/// Whether the expanded island draws its "Checked" line. In timed stages with keys it gives way,
/// so the keys keep the widget's 34 pt tap height within 160 pt (QA-63 review item 5); the Lock
/// Screen card still shows it.
public func cpLiveIslandShowsStamp(_ content: CpLiveContent) -> Bool {
    !(content.isTimed && cpLiveIslandHasKeys(content))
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
