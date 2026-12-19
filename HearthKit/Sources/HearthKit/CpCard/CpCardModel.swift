import Foundation

// MARK: - QA-73 prototype: ONE ChargePoint card for the Lock Screen Live Activity and the widget
//
// One model, one view (Shared/CpCard/CpCardView.swift). The Live Activity content and the widget's
// snapshot are both mapped into `CpCardModel` (`CpCardModel.live`, `CpCardModel.widget`), through the
// same rules (`cpCardBase`): a single hero (the level big in orange, else the charger), one key
// vocabulary, one confirm pattern (the card stays, the key row asks), one working pattern (the
// working key and its spinner alone) and the 5-milestone tracker (F-92, F-92a). Allowed
// differences: the widget's refresh, and the Live Activity's system countdown.

// MARK: The tracker (F-92, F-92a)

/// The five milestones of a ChargePoint run, in order.
public enum CpTrackerMilestone: Int, CaseIterable, Sendable {
    case inLine, yourTurn, plugIn, charging, done

    public var title: String {
        switch self {
        case .inLine: "In line"
        case .yourTurn: "Your turn"
        case .plugIn: "Plug in"
        case .charging: "Charging"
        case .done: "Done"
        }
    }
}

/// A side state on its milestone.
public enum CpTrackerMarker: String, Sendable {
    /// Snoozed: back in line until the snooze ends (F-92a).
    case snoozed
    /// The offer's, hold's or snooze's time ran out.
    case expired
    /// Not charging, or unplugged: it needs an answer.
    case attention
    /// Past the move-by (OVER_STAYED).
    case overdue

    /// What VoiceOver says after the milestone.
    public var spoken: String {
        switch self {
        case .snoozed: "snoozed"
        case .expired: "time ran out"
        case .attention: "needs your answer"
        case .overdue: "overdue"
        }
    }
}

public struct CpTrackerState: Equatable, Sendable {
    public let current: CpTrackerMilestone
    public let marker: CpTrackerMarker?

    public init(current: CpTrackerMilestone, marker: CpTrackerMarker?) {
        self.current = current; self.marker = marker
    }

    /// "Step 2 of 5, Your turn, snoozed".
    public var spoken: String {
        "Step \(current.rawValue + 1) of \(CpTrackerMilestone.allCases.count), \(current.title)"
            + (marker.map { ", \($0.spoken)" } ?? "")
    }
}

/// The milestone a phase sits on, and its side-state marker.
public func cpTracker(phase: CpLivePhase, hold: CpLiveHoldKind?, elapsed: Bool, overdue: Bool) -> CpTrackerState {
    switch phase {
    case .inLine: return CpTrackerState(current: .inLine, marker: nil)
    case .offer: return CpTrackerState(current: .yourTurn, marker: elapsed ? .expired : nil)
    // F-92a: ChargePoint puts you back in line until the snooze ends.
    case .snoozed: return CpTrackerState(current: .inLine, marker: elapsed ? .expired : .snoozed)
    case .held:
        if hold == .notCharging || hold == .unplugged { return CpTrackerState(current: .plugIn, marker: .attention) }
        return CpTrackerState(current: .plugIn, marker: elapsed ? .expired : nil)
    case .charging: return CpTrackerState(current: .charging, marker: nil)
    case .done: return CpTrackerState(current: .done, marker: overdue ? .overdue : nil)
    }
}

// MARK: The card

public enum CpCardSurface: Sendable { case liveActivity, widget }

/// The rail's hero: the system countdown, a fixed number or word, or nothing.
public enum CpCardRailHero: Equatable, Sendable {
    case countdown(Date)
    case text(String)
    case none
}

public struct CpCardRail: Equatable, Sendable {
    public var word: String
    public var autoOn: Bool
    public var hero: CpCardRailHero
    /// Bold lines under the hero: its unit ("to accept") and the time to act by ("By 8:09 AM").
    public var strong: [String]
    /// The quiet line ("1 snooze left", "43 chargers", "6.6 kW now").
    public var note: String?
    public var account: String?
}

public enum CpCardBodyKind: Equatable, Sendable {
    /// In line: the per-level availability.
    case floors([CpFloor])
    /// The level big in orange (else the charger, or a time), with the charger line under it.
    case hero(String, detail: String?)
    /// What ran out (F-86, F-89), in the status style, over its line ("Refresh to check").
    case status(title: String, line: String?)
    case none
}

public struct CpCardBody: Equatable, Sendable {
    public var label: String?
    /// The label is a status headline ("Complete", "Overdue"), drawn in amber.
    public var labelIsStatus: Bool
    public var kind: CpCardBodyKind
    /// The speed line (brain 0.3.9) or the brain's "numbers unavailable".
    public var note: CpPortNote?
    /// An amber line ("Excluded charger · letting it lapse").
    public var warning: String?
}

public enum CpCardKeyStyle: Sendable { case orange, plain, alert }

/// What a key does, resolved per surface; the view turns it into the surface's intent.
public enum CpCardKeyAction: Equatable, Sendable {
    /// The Live Activity's first tap: open the key's step in the row (`CpLiveConfirmOpenIntent`).
    case liveAsk(CpConfirmKind, origin: String)
    case liveAnswer(token: String, answer: CpConfirmAnswer)
    case liveCancel(token: String)
    /// The widget's key, as `CpBeaconView` routes it (`cpKeyRoute`).
    case widgetRoute(CpKeyRoute, origin: String)
    /// The widget's open step: `brain` answers in the extension (`CpConfirmWidgetAnswerIntent`).
    case widgetAnswer(token: String, answer: CpConfirmAnswer, brain: Bool)
    case widgetCancel(token: String)
    case openApp
    /// Hearth's ChargePoint page (`cpDetailsLink`): a Live Activity key with no step of its own yet.
    case openHearth
    case inert
}

public struct CpCardKey: Equatable, Sendable {
    public let title: String
    /// The command its short form is looked up by (`cpKeyLabelForms`: "Accept now" → "Accept",
    /// "Keep charging" → "Charge"); empty: none.
    public let command: String
    public let style: CpCardKeyStyle
    public let action: CpCardKeyAction

    public init(title: String, command: String, style: CpCardKeyStyle, action: CpCardKeyAction) {
        self.title = title; self.command = command; self.style = style; self.action = action
    }
}

public struct CpCardCaption: Equatable, Sendable {
    public let text: String
    public let warn: Bool
}

/// A confirmed command running: its word and spinner take the key row alone.
public struct CpCardWorking: Equatable, Sendable {
    public let title: String
    public let ring: ClosedRange<Date>?
}

public struct CpCardModel: Equatable, Sendable {
    public var surface: CpCardSurface
    public var site: String
    public var checked: String?
    public var rail: CpCardRail
    public var body: CpCardBody
    public var caption: CpCardCaption?
    public var keys: [CpCardKey]
    public var working: CpCardWorking?
    public var tracker: CpTrackerState
    /// The phase, for the island's tracker rule (F-92a) and the accessories.
    public var phase: CpLivePhase
    public var elapsed: CpElapsedKind?
    public var deadline: Date?

    /// The whole card in one sentence for VoiceOver, every line whole (F-89 item 5).
    public var spoken: String {
        var parts: [String] = [rail.word]
        switch rail.hero {
        case .countdown(let date): parts.append("Until \(HearthTimeFormatter.shortTime(date))")
        case .text(let text) where text != "—": parts.append(text)
        default: break
        }
        parts += rail.strong
        if let note = rail.note { parts.append(note) }
        parts.append(site)
        if let label = body.label { parts.append(label) }
        switch body.kind {
        case .floors(let floors): parts += floors.map { "\($0.level) \($0.free) of \($0.total) free" }
        case .hero(let hero, let detail): parts.append(hero); if let detail { parts.append(detail) }
        case .status(let title, let line): parts.append(title.replacingOccurrences(of: "\u{00A0}", with: " "))
            if let line { parts.append(line.replacingOccurrences(of: "\u{00A0}", with: " ")) }
        case .none: break
        }
        if let note = body.note { parts.append(note.text.replacingOccurrences(of: "\u{00A0}", with: " ")) }
        if let warning = body.warning { parts.append(warning) }
        if let caption { parts.append(caption.text) }
        if let working { parts.append(working.title) }
        parts.append(tracker.spoken)
        if let checked { parts.append("Checked \(checked)") }
        return parts.joined(separator: ". ")
    }
}

// MARK: One vocabulary

/// Every key's words, on both surfaces (F-88, F-91).
public func cpCardKeyTitle(_ command: String, autoOn: Bool) -> String {
    switch command {
    // F-91: Auto would accept later, so tapping accepts before it does.
    case "accept": autoOn ? "Accept now" : "Accept"
    case "snooze": "Snooze"
    case "leave": "Leave"
    case "unsnooze": "Rejoin"
    case "still": "Keep charging"
    case "done": "I'm done"
    case "stop": "Stop"
    case "open": cpOpenAppKeyLabel
    default: command.prefix(1).uppercased() + command.dropFirst()
    }
}

/// The command a confirm step's choice performs ("perform:accept" → "accept").
func cpCardCommand(_ step: CpConfirmStep) -> String? {
    if case .perform(let name, _) = step { return name }
    return nil
}

/// The step's "Not yet" and choices as keys, "Not yet" first (one confirm pattern): a choice in
/// the key's own words, Leave and Stop in the alert colour.
func cpCardStepKeys(_ buttons: [CpPendingConfirmButton], autoOn: Bool,
                    action: (CpPendingConfirmButton) -> CpCardKeyAction) -> [CpCardKey] {
    let cancel = buttons.filter { !$0.isChoice }.map {
        CpCardKey(title: cpCardNotYet, command: "", style: .plain, action: action($0))
    }
    let choices = buttons.filter(\.isChoice).map { button -> CpCardKey in
        guard case .choose(let step) = button.answer, let command = cpCardCommand(step),
              cpCardVocabulary.contains(command), case .perform(_, nil) = step else {
            return CpCardKey(title: button.title, command: "", style: button.destructive ? .alert : .orange,
                             action: action(button))
        }
        return CpCardKey(title: cpCardKeyTitle(command, autoOn: autoOn), command: command,
                         style: button.destructive ? .alert : .orange, action: action(button))
    }
    return cancel + choices
}

private let cpCardVocabulary: Set<String> = ["accept", "snooze", "leave", "unsnooze", "still", "done", "stop"]
public let cpCardNotYet = "Not yet"

/// The question over a step's keys (the card stays visible).
func cpCardStepCaption(_ kind: CpConfirmKind, autoOn: Bool) -> String {
    switch kind {
    case .accept: "Tap \(cpCardKeyTitle("accept", autoOn: autoOn)) again to confirm"
    case .snooze: "Snooze for how long?"
    case .leave: "Tap Leave again to give up your place"
    case .unsnooze: "Tap Rejoin again to go back in line"
    case .stop: "Tap Stop again to end charging"
    default: "Tap again to confirm"
    }
}

let cpCardNoAnswerCaption = "No answer yet · may still go through"

func cpCardFailedCaption(_ step: CpConfirmStep) -> String { "\(cpConfirmFailedTitle(step)) · try again" }

// MARK: The shared rules

/// The facts both surfaces share, built from the Live Activity's content (the widget builds the
/// same content from the state its snapshot was drawn from: `CpCardModel.widget`).
func cpCardBase(_ c: CpLiveContent, surface: CpCardSurface, account: String?, elapsed: CpElapsedKind?,
                now: Date) -> CpCardModel {
    let overdue = c.overdue == true
    let asking = c.hold == .notCharging || c.hold == .unplugged
    var rail = CpCardRail(word: c.word, autoOn: c.autoOn, hero: .none, strong: [], note: c.noteLine, account: account)
    if c.isTimed, let deadline = c.deadline { rail.hero = .countdown(deadline) }
    if let hero = cpLiveHero(c) { rail.hero = .text(hero) }
    rail.strong = [cpLiveUnitLine(c), c.railByLine].compactMap { $0 }
    var body = CpCardBody(label: c.goToLabel, labelIsStatus: c.goToLabelIsStatus, kind: .none,
                          note: c.offerExcluded == true ? nil : c.portNote, warning: nil)
    // One hero rule: the level, else the charger; snoozed, the time it ends.
    if let hero = c.bodyHero, c.phase != .inLine { body.kind = .hero(hero, detail: c.bodyDetail) }
    switch c.phase {
    case .inLine:
        rail.strong = [c.place == nil ? "No place yet" : "place in line"]
        rail.note = c.chargersLine
        if let floors = c.floors, !floors.isEmpty { body.kind = .floors(floors) }
        else if let hero = c.bodyHero { body.kind = .hero(hero, detail: c.bodyDetail) }
    case .offer:
        if c.offerExcluded == true { body.warning = cpExcludedOfferLine }
    case .snoozed:
        rail.note = "Place kept"
        body.kind = c.bodyHero.map { .hero($0, detail: nil) } ?? .none
    case .held where asking:
        rail.strong = ["to answer"] + (c.railByLine.map { [$0] } ?? [])
        rail.note = "Still need to charge?"
    case .charging:
        rail.strong = [cpLiveKwhAddedLine]
        rail.note = c.kw.map { "\(cpKwText($0)) kW now" } ?? cpLiveReadingPendingLine
        body.label = nil   // the rail already says Charging
        if let level = c.level, let charger = c.charger {
            let length = c.kwh == nil ? nil : c.minutes.map { String(format: "%dh %02dm", $0 / 60, $0 % 60) }
            body.kind = .hero(level, detail: [charger, length].compactMap { $0 }.joined(separator: " · "))
        }
    case .done where overdue:
        rail.hero = .text("Now")
        rail.strong = ["to move"]
        rail.note = "Past move-by"
    default: break
    }
    if let elapsed {
        // F-86, F-89: the phase word over "—"; the body says what ran out and what to do.
        rail.hero = .text("—")
        rail.strong = []
        rail.note = nil
        body = CpCardBody(label: nil, labelIsStatus: false, kind: .status(title: elapsed.title, line: cpElapsedBodyLine),
                          note: nil, warning: nil)
    }
    let tracker = cpTracker(phase: c.phase, hold: c.hold, elapsed: elapsed != nil, overdue: overdue)
    return CpCardModel(surface: surface, site: c.site, checked: c.checkedTime, rail: rail, body: body, caption: nil,
                       keys: [], working: nil, tracker: tracker, phase: c.phase, elapsed: elapsed, deadline: c.deadline)
}

/// The commands a stage offers, the same on both surfaces.
func cpCardCommands(_ c: CpLiveContent, elapsed: CpElapsedKind?) -> [String] {
    if let elapsed { return elapsed.keys.map(\.command) }
    let second = (c.snoozesLeft ?? 0) > 0 ? "snooze" : "leave"
    switch c.phase {
    case .inLine: return ["leave"]
    case .offer: return c.offerExcluded == true ? [second] : ["accept", second]
    case .held:
        if c.hold == .notCharging || c.hold == .unplugged { return ["still", "done"] }
        return ["open", second]
    case .snoozed: return ["unsnooze", "leave"]
    case .charging: return ["stop"]
    case .done: return ["open"]
    }
}

/// What ran out on content drawn at `now`: a timed offer, hold or snooze (or a fault / plug-out
/// prompt) past its deadline. Overdue and the done states keep the move body (F-86a/b).
public func cpCardElapsed(_ c: CpLiveContent, now: Date) -> CpElapsedKind? {
    guard let deadline = c.deadline, deadline <= now else { return nil }
    switch c.phase {
    case .offer: return .offer
    case .snoozed: return .snooze
    case .held: return c.hold == .notCharging || c.hold == .unplugged ? .prompt : .hold
    default: return nil
    }
}
