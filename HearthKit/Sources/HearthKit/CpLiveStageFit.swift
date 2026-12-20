import Foundation

// QA-61, QA-62, QA-63: which lines the ChargePoint Live Activity draws, so its keys are always
// whole and every stage says something. Words only; the views lay them out
// (Shared/CpLiveLockScreenView.swift, Shared/CpLiveIslandViews.swift).

/// The detail line while charging before ChargePoint has numbers (F-81; Android's
/// ChargePointBeaconModel "Reading pending", the widget's `CpAnswer` sub).
public let cpLiveReadingPendingLine = "Reading pending"
/// What the charging number is.
public let cpLiveKwhAddedLine = "kWh added"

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

/// A failed or unanswered step's words beside its keys ("Couldn't accept", "No answer").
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

// MARK: - The Lock Screen middle's steps (QA-61, QA-63 review item 1)

/// The level's sizes, largest first; the view measures which fit the body's width.
public let cpLiveHeroSizes: [Double] = [52, 46, 40, 34, 28]

/// The largest of `cpLiveHeroSizes` that `fits` the body's width, else the smallest (which
/// shrinks to fit: a long charger name with no level).
public func cpLiveWidestHero(fits: (Double) -> Bool) -> Double {
    cpLiveHeroSizes.first(where: fits) ?? cpLiveHeroSizes[cpLiveHeroSizes.count - 1]
}

/// One way the Lock Screen's middle can be drawn: the level at most `heroCap`, with or without
/// the label, the detail line and the charger.
public struct CpLiveMiddleStep: Equatable, Hashable, Sendable {
    public let heroCap: Double
    public let label: Bool
    public let note: Bool
    public let detail: Bool
    /// The most steps a card has: the view offers them to one `ViewThatFits` (the widget memory
    /// guard: never a fan-out of candidates, TestFlight 80).
    public static let most = 6

    public init(heroCap: Double, label: Bool, note: Bool, detail: Bool) {
        self.heroCap = heroCap; self.label = label; self.note = note; self.detail = detail
    }
}

/// The middle's steps, the first that fits the room above the keys being drawn. In order: all of
/// it at the widest level (`widest`, measured), then at 40; then at 34 without the label when
/// there is a detail line (it says more; with none the label stays); then without the detail
/// line, at 28 with the label, then without it; last the level alone. Charging keeps its detail
/// line over the charger's name and is never the level alone (no keys need the room); in line
/// never drops "chargers" (a bare "43" says nothing). No step is larger than `widest`, and none repeats.
public func cpLiveMiddleSteps(_ content: CpLiveContent, widest: Double) -> [CpLiveMiddleStep] {
    let note = cpLiveLockShowsPortNote(content)
    let small = min(widest, 28)
    var steps = [
        CpLiveMiddleStep(heroCap: widest, label: true, note: note, detail: true),
        CpLiveMiddleStep(heroCap: min(widest, 40), label: true, note: note, detail: true),
        // The label gives way only to the detail line; with none it stays.
        CpLiveMiddleStep(heroCap: min(widest, 34), label: !note, note: note, detail: true),
    ]
    let charging = content.phase == .charging
    // Charging has no keys and its detail line matters most (the brain's "Charging numbers
    // unavailable …" takes three lines at the largest text): it outlasts the charger's name.
    if charging, note { steps.append(CpLiveMiddleStep(heroCap: small, label: false, note: true, detail: false)) }
    steps += [
        CpLiveMiddleStep(heroCap: small, label: true, note: false, detail: true),
        CpLiveMiddleStep(heroCap: small, label: false, note: false, detail: true),
    ]
    // Last the level alone, so the keys keep their room; never in line ("43 chargers") or charging.
    if content.phase != .inLine, !charging {
        steps.append(CpLiveMiddleStep(heroCap: small, label: false, note: false, detail: false))
    }
    var seen = Set<CpLiveMiddleStep>()
    return steps.filter { seen.insert($0).inserted }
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
