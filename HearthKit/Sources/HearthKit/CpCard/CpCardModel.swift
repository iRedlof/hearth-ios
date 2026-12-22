import Foundation
import os

// MARK: - QA-73 / F-97: ONE ChargePoint card for the Lock Screen Live Activity and the widget
//
// One model, one view (`CpCardView`, QA-73 PR 3). The Live Activity content and the widget's
// snapshot are both mapped into `CpCardModel` (`CpCardModel.live`, `CpCardModel.widget`), through the
// same rules (`cpCardBase`): a single hero (the level big in orange, else the charger), one key
// vocabulary, one confirm pattern (the card stays, the key row asks), one working pattern (the
// working key and its spinner alone) and the 5-milestone tracker (F-92, F-92a, F-98). Allowed
// differences: the widget's refresh, and the Live Activity's system countdown. Every decision reads
// structure (the phase, the hold, line and done kinds, the numbers), never the card's words.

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
    /// The offer's, hold's or snooze's time ran out; also the not-charging and unplugged prompts
    /// once their deadline has passed (QA-111).
    case expired
    /// Not charging, or unplugged: it needs an answer, until its deadline (then `expired`).
    case attention
    /// Past the move-by (OVER_STAYED).
    case overdue
    /// Something's wrong with the run (F-98): blocked in line, or charging with the sign-in lapsed.
    case warning

    /// What VoiceOver says after the milestone.
    public var spoken: String {
        switch self {
        case .snoozed: "snoozed"
        case .expired: "time ran out"
        case .attention: "needs your answer"
        case .overdue: "overdue"
        case .warning: "needs attention"
        }
    }
}

public struct CpTrackerState: Equatable, Sendable {
    /// The milestone the run is on; nil: not started, every circle hollow (F-98).
    public let current: CpTrackerMilestone?
    public let marker: CpTrackerMarker?

    public init(current: CpTrackerMilestone?, marker: CpTrackerMarker?) {
        self.current = current; self.marker = marker
    }

    /// "Step 2 of 5, Your turn, snoozed"; "Not started" with every circle hollow.
    public var spoken: String {
        guard let current else { return "Not started" }
        return "Step \(current.rawValue + 1) of \(CpTrackerMilestone.allCases.count), \(current.title)"
            + (marker.map { ", \($0.spoken)" } ?? "")
    }
}

/// Not joined, or the waitlist still pending: every circle hollow (F-98, the same on Android).
public let cpTrackerNotJoined = CpTrackerState(current: nil, marker: nil)

/// The milestone a phase sits on, and its side-state marker; nil: no tracker (F-98: the line's
/// state is unknown). `line`: which in-line state (pending, blocked, unknown); `signInLapsed`:
/// charging with the account's sign-in lapsed.
public func cpTracker(phase: CpLivePhase, hold: CpLiveHoldKind?, line: CpLiveLineKind?, signInLapsed: Bool,
                      elapsed: Bool, overdue: Bool) -> CpTrackerState? {
    switch phase {
    case .inLine:
        switch line {
        case .pending?: return cpTrackerNotJoined
        case .unknown?: return nil
        case .blocked?: return CpTrackerState(current: .inLine, marker: .warning)
        case nil: return CpTrackerState(current: .inLine, marker: nil)
        }
    case .offer: return CpTrackerState(current: .yourTurn, marker: elapsed ? .expired : nil)
    // F-92a: ChargePoint puts you back in line until the snooze ends.
    case .snoozed: return CpTrackerState(current: .inLine, marker: elapsed ? .expired : .snoozed)
    case .held:
        // QA-111: not charging or unplugged asks for an answer until the deadline, then the
        // hourglass, as the offer, the hold and the snooze do (Android does the same).
        if hold == .notCharging || hold == .unplugged {
            return CpTrackerState(current: .plugIn, marker: elapsed ? .expired : .attention)
        }
        return CpTrackerState(current: .plugIn, marker: elapsed ? .expired : nil)
    case .charging: return CpTrackerState(current: .charging, marker: signInLapsed ? .warning : nil)
    case .done: return CpTrackerState(current: .done, marker: overdue ? .overdue : nil)
    }
}

// MARK: The card

public enum CpCardSurface: Sendable { case liveActivity, widget }

/// The rail's hero: the system countdown, a fixed number or word, the no-number dash ("—": what
/// ran out, or charging before its first reading), or nothing.
public enum CpCardRailHero: Equatable, Sendable {
    case countdown(Date)
    case text(String)
    case noNumber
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
    /// The facts the rail's words are made from, for the surfaces that word them their own way
    /// (the Lock Screen accessories): the place in line, the energy added (kWh) and the power now
    /// (kW) while charging. Nil where they don't apply or aren't known.
    public var place: Int?
    public var kwhAdded: Double?
    public var sessionKw: Double?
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
    /// The Live Activity's direct command (Keep charging, F-105 Q6): sent at once, in place.
    case liveCommand(String, origin: String)
    /// The Hearth Brain page, where the brain's sign-in lives (the lapsed sign-in's key, F-105 Q9).
    case brainPage
    /// Check ChargePoint now (the Live Activity's check; the widget's is `.widgetRoute(.checkAgain, …)`).
    case check
    /// The same without the brain, after a command with no reply: one read of ChargePoint, nothing sent.
    case phoneCheck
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
    /// A command's outcome: drawn like this where `text` doesn't fit, and never dropped.
    public let short: String?

    public init(text: String, warn: Bool, short: String? = nil) {
        self.text = text; self.warn = warn; self.short = short
    }
}

/// `caption` fitted: whole, else its `short`; without one, as `cpFitLine` has it (shortened, or dropped).
public func cpFitCaption(_ caption: CpCardCaption, scales: [Double],
                         wrap: (_ text: String, _ scale: Double, _ lines: Int) -> [String]?) -> CpFittedLine? {
    guard let short = caption.short else {
        return cpFitLine(caption.text, rule: CpLineRule(scales: scales, wrapLines: 1, cuts: false), wrap: wrap)
    }
    return cpFitLine(caption.text, rule: CpLineRule(scales: scales, wrapLines: 1, cuts: false, shortens: false), wrap: wrap)
        ?? cpFitShown(short, rule: CpLineRule(scales: scales, wrapLines: 1, cuts: false, shortens: false), wrap: wrap)
}

/// A confirmed command running: its word and spinner take the key row alone.
public struct CpCardWorking: Equatable, Sendable {
    public let title: String
    public let ring: ClosedRange<Date>?
}

/// The widget header's freshness states, as the old header's (`BeaconPanelHeader.freshness`).
public struct CpCardFreshness: Equatable, Sendable {
    /// A command of the card's own runs (its working key): the stamp reads "Checking" and the ↻ dims.
    public var checking: Bool
    /// The last check failed and the card shows kept data: the amber dot on the ↻.
    public var checkFailed: Bool

    public init(checking: Bool, checkFailed: Bool) { self.checking = checking; self.checkFailed = checkFailed }

    public static let settled = CpCardFreshness(checking: false, checkFailed: false)

    /// The dot, which a running check hides (it is about to be answered).
    public var showsCheckFailed: Bool { checkFailed && !checking }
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
    /// Nil: no tracker (F-98, the line's state unknown).
    public var tracker: CpTrackerState?
    /// The phase, for the island's tracker rule (F-92a) and the accessories.
    public var phase: CpLivePhase
    public var elapsed: CpElapsedKind?
    public var deadline: Date?
    /// The offer is at an excluded charger and Auto lets it lapse (brain 0.3.7): the flag the
    /// accessories read, never the body's warning words.
    public var offerExcluded: Bool
    /// The widget header's freshness (QA-73 PR 5): what its "Checked" stamp and ↻ say. The Live
    /// Activity, with no ↻, is always settled.
    public var freshness: CpCardFreshness = .settled

    /// The stamp's word over its time: "Checking" while a command of the card's own runs.
    public var stampWord: String { freshness.checking ? "Checking" : "Checked" }

    /// The whole card in one sentence for VoiceOver, every line whole (F-89 item 5).
    public var spoken: String {
        var parts: [String] = [rail.word]
        // The dash and no hero say nothing.
        if case .countdown(let date) = rail.hero { parts.append("Until \(HearthTimeFormatter.shortTime(date))") }
        if case .text(let words) = rail.hero { parts.append(words) }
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
        if let tracker { parts.append(tracker.spoken) }
        if let checked { parts.append("\(stampWord) \(checked)") }
        return parts.joined(separator: ". ")
    }
}

// MARK: One vocabulary

/// The sign-in key's command (charging with the sign-in lapsed, F-98a).
public let cpCardSignInCommand = "signIn"

/// Every key's words, on both surfaces (F-88, F-91), from the vocabulary only: nil for a command
/// it doesn't know, which then draws no key (F-99), never a word made from the command's name.
/// `snoozeNow`: Auto's snooze failed, so Snooze says to do it now (`cpSnoozeNowFirst`).
public func cpCardKeyTitle(_ command: String, autoOn: Bool, snoozeNow: Bool = false) -> String? {
    switch command {
    // F-91: Auto would accept later, so tapping accepts before it does.
    case "accept": autoOn ? "Accept now" : "Accept"
    case "snooze": snoozeNow ? "Snooze now" : "Snooze"
    case "leave": "Leave"
    case "unsnooze": "Rejoin"
    case "still": "Keep charging"
    case "done": "I'm done"
    case "stop": "Stop"
    case "open": cpOpenAppKeyLabel
    case cpCheckAgainCommand: "Check again"
    case cpCardSignInCommand: "Sign in"
    default: nil
    }
}

private let cpCardLogger = Logger(subsystem: "com.rohit.hearth", category: "CpCard")

/// The keys for `commands`, in order, each in the vocabulary's words and with its surface's
/// `action`; a command outside the vocabulary draws no key, and says so in the log.
func cpCardKeys(_ commands: [String], autoOn: Bool, snoozeNow: Bool = false,
                action: (String) -> CpCardKeyAction) -> [CpCardKey] {
    commands.compactMap { command in
        guard let title = cpCardKeyTitle(command, autoOn: autoOn, snoozeNow: snoozeNow) else {
            cpCardLogger.error("no key for unknown command \(command, privacy: .public)")
            return nil
        }
        return CpCardKey(title: title, command: command, style: .orange, action: action(command))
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
        // (In the vocabulary by the guard above; the step's own words if that ever changes.)
        return CpCardKey(title: cpCardKeyTitle(command, autoOn: autoOn) ?? button.title, command: command,
                         style: button.destructive ? .alert : .orange, action: action(button))
    }
    return cancel + choices
}

private let cpCardVocabulary: Set<String> = ["accept", "snooze", "leave", "unsnooze", "still", "done", "stop"]
public let cpCardNotYet = "Not yet"

/// The question over a step's keys (the card stays visible).
func cpCardStepCaption(_ kind: CpConfirmKind, autoOn: Bool) -> String {
    switch kind {
    case .accept: "Tap \(cpCardKeyTitle("accept", autoOn: autoOn) ?? "Accept") again to confirm"
    case .snooze: "Snooze for how long?"
    case .leave: "Tap Leave again to give up your place"
    case .unsnooze: "Tap Rejoin again to go back in line"
    case .stop: "Tap Stop again to end charging"
    case .done: "Tap I'm done again to end charging"
    default: "Tap again to confirm"
    }
}

let cpCardNoAnswerCaption = "No answer yet · may still go through"

/// `notSent`: known never to have left the phone, which Keep charging says as such.
func cpCardFailedCaption(_ step: CpConfirmStep, notSent: Bool = false) -> String {
    let title = notSent && step == .perform("still") ? cpNotSentLine("still") : cpConfirmFailedTitle(step)
    return "\(title) · try again"
}

// MARK: The shared rules

/// The facts both surfaces share, built from the Live Activity's content (the widget builds the
/// same content from the state its snapshot was drawn from: `CpCardModel.widget`).
func cpCardBase(_ c: CpLiveContent, surface: CpCardSurface, account: String?, elapsed: CpElapsedKind?,
                now: Date) -> CpCardModel {
    // The done kind from the content (brain 0.3.40, or the phone's own `cpLiveContent`, which takes
    // it from the status code through HearthCore's one table); absent (an older brain's push), no
    // kind is claimed: no overdue marker, and past its move-by the F-86b rail all the same.
    let overdue = c.done == .overdue
    let pastMoveBy = cpCardPastMoveBy(c, now: now)
    let asking = c.hold == .notCharging || c.hold == .unplugged
    var rail = CpCardRail(word: c.word, autoOn: c.autoOn, hero: .none, strong: [], note: c.noteLine, account: account,
                          place: c.phase == .inLine ? c.place : nil,
                          kwhAdded: c.phase == .charging ? c.kwh : nil,
                          sessionKw: c.phase == .charging ? c.sessionKw : nil)
    if c.isTimed, let deadline = c.deadline { rail.hero = .countdown(deadline) }
    // Charging before its first reading: the dash, by the missing number (never by its glyph).
    if c.phase == .charging, c.kwh == nil { rail.hero = .noNumber }
    else if let hero = cpLiveHero(c) { rail.hero = .text(hero) }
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
        rail.note = c.sessionKw.map { "\(cpKwText($0)) kW now" } ?? cpLiveReadingPendingLine
        body.label = nil   // the rail already says Charging
        if let level = c.level, let charger = c.charger {
            let length = c.kwh == nil ? nil : c.sessionMinutes.map(cpCardSessionLength)
            body.kind = .hero(level, detail: [charger, length].compactMap { $0 }.joined(separator: " · "))
        }
    case .done where pastMoveBy:
        // F-86b: past its move-by, no clock and no "By …", only "Past move-by".
        rail.hero = .text("Now")
        rail.strong = ["to move"]
        rail.note = cpCardPastMoveByLine
    default: break
    }
    if let elapsed {
        // F-86, F-89: the phase word over the dash; the body says what ran out and what to do.
        rail.hero = .noNumber
        rail.strong = []
        rail.note = nil
        body = CpCardBody(label: nil, labelIsStatus: false, kind: .status(title: elapsed.title, line: cpElapsedBodyLine),
                          note: nil, warning: nil)
    }
    let tracker = cpTracker(phase: c.phase, hold: c.hold, line: c.line,
                            signInLapsed: c.signInLapsed == true, elapsed: elapsed != nil, overdue: overdue)
    return CpCardModel(surface: surface, site: c.site, checked: c.checkedTime, rail: rail, body: body, caption: nil,
                       keys: [], working: nil, tracker: tracker, phase: c.phase, elapsed: elapsed, deadline: c.deadline,
                       offerExcluded: c.offerExcluded == true)
}

/// The rail's line for a move state past its move-by (F-86b, HearthCore's `cpPastMoveByLine`).
public let cpCardPastMoveByLine = "Past move-by"

/// A session's length: "1h 05m".
func cpCardSessionLength(_ minutes: Int) -> String { String(format: "%dh %02dm", minutes / 60, minutes % 60) }

/// A move state past its move-by (F-86b): overdue, or complete with its time passed. The card and
/// the island both draw it as Now, to move, Past move-by: never a clock or "By …".
public func cpCardPastMoveBy(_ c: CpLiveContent, now: Date) -> Bool {
    c.phase == .done && (c.done == .overdue || (c.deadline.map { $0 <= now } ?? false))
}

/// The commands a stage offers: the ONE key rule both mappings use, over the content's structure
/// only (both build it with `cpLiveContent`), so both surfaces' keys are the same by construction
/// (F-99, F-99a): `canStop` (false: Open app, never a Stop that would be refused) and
/// `autoSnoozeFailed` (Snooze first, in HearthCore's own order, `cpSnoozeNowFirst`) included.
func cpCardCommands(_ c: CpLiveContent, elapsed: CpElapsedKind?) -> [String] {
    // F-98a: charging with the sign-in lapsed: sign in again, and ChargePoint's app meanwhile.
    if c.signInLapsed == true { return [cpCardSignInCommand, "open"] }
    if let elapsed { return elapsed.keys.map(\.command) }
    let commands = cpCardStageCommands(c)
    guard c.autoSnoozeFailed == true else { return commands }
    return cpSnoozeNowFirst(commands.map { CpKey(command: $0, label: "") }).map(\.command)
}

/// The stage's own commands, before Auto's failed snooze reorders them. The second key is Snooze
/// unless ChargePoint said no snooze is left: an unknown count is Snooze (QA-104, F-105 Q5).
private func cpCardStageCommands(_ c: CpLiveContent) -> [String] {
    let second = cpSnoozeMayBeLeft(c.snoozesLeft) ? "snooze" : "leave"
    switch c.phase {
    case .inLine: return ["leave"]
    // An offer whose deadline is unknown: a fresh check, not an Accept that may be stale.
    case .offer where c.deadline == nil: return [cpCheckAgainCommand, "leave"]
    case .offer: return c.offerExcluded == true ? [second] : ["accept", second]
    case .held:
        if c.hold == .notCharging || c.hold == .unplugged { return ["still", "done"] }
        return ["open", second]
    case .snoozed: return ["unsnooze", "leave"]
    case .charging: return [c.canStop == false ? "open" : "stop"]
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
