import CoreGraphics
import Foundation

// QA-65 (F-86, F-88, F-89): the ChargePoint widget never cuts a line with "…" (the QA-34 / F-82
// pattern: whole, then shorter whole forms, then the leading whole words that fit), never leaves
// a fragment that ends on a function word ("Check the"), and measures each line on the lines and
// at the size it is drawn (`panelWrappedLines`), never an estimate.

/// A rail line's whole forms, longest first. "A · B · C" drops its trailing parts ("Excluded
/// charger · letting it lapse" → "Excluded charger"); "A — B" keeps its action, "B" ("Hearth Brain
/// couldn’t do that — check the ChargePoint app" → "Check the ChargePoint app").
public func cpRailLineForms(_ line: String) -> [String] {
    if let dash = line.range(of: " — ", options: .backwards) {
        let action = String(line[dash.upperBound...])
        guard let first = action.first else { return [line] }
        return [line, first.uppercased() + action.dropFirst()]
    }
    let parts = line.components(separatedBy: " · ")
    guard parts.count > 1 else { return [line] }
    return (1...parts.count).reversed().map { parts.prefix($0).joined(separator: " · ") }
}

// MARK: - Leading whole words

/// Words a shortened line may not end on (F-89 item 6): "Check the", "Back to", "Sign in to". A
/// line that would has to be dropped whole instead. Separators count as such words.
public let cpFragmentEndWords: Set<String> = [
    "a", "an", "the", "to", "of", "at", "by", "for", "from", "with", "and", "or", "but", "into", "onto",
    "as", "than", "your", "my", "our", "its", "their", "is", "are", "was", "be", "not", "no",
    "·", "—", "–", "-", ":",
]

/// `text`'s leading whole-word cuts, longest first: never the whole text, and never one that ends
/// on a function word or a separator. A kept phrase (no-break spaces) is one word.
public func cpLeadingWordCuts(_ text: String) -> [String] {
    let words = text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
    guard words.count > 1 else { return [] }
    return (1..<words.count).reversed().compactMap { count in
        guard !cpFragmentEndWords.contains(words[count - 1].lowercased()) else { return nil }
        return words.prefix(count).joined(separator: " ")
    }
}

// MARK: - Fitting a line

/// A line as it is drawn: the lines it breaks into (each measured to fit), at a scale of its size.
public struct CpFittedLine: Equatable, Sendable {
    /// The lines, joined by "\n": drawn as measured, never re-wrapped.
    public let text: String
    public let scale: Double
    public let lines: Int

    public init(lines: [String], scale: Double) {
        text = lines.joined(separator: "\n")
        self.scale = scale
        self.lines = max(1, lines.count)
    }
}

/// How a line may give way, in order: its whole forms on one line at each of `scales` (largest
/// first); then its shortest form on up to `wrapLines` (at `wrapScale`); then, with `cuts`, its
/// leading whole words at the floor; else it is dropped, unless it `mustShow` (a state word, a
/// header's name), which shrinks to the floor and breaks its words, then its letters (F-82a).
/// `wrapsFirst`: a title takes its next line before it steps down (`widgetFormCandidates`' order).
public struct CpLineRule: Sendable, Equatable {
    public let scales: [Double]
    public let wrapLines: Int
    public let wrapScale: Double
    public let wrapsFirst: Bool
    public let cuts: Bool
    public let mustShow: Bool

    public init(scales: [Double], wrapLines: Int, wrapScale: Double = 1, wrapsFirst: Bool = false,
                cuts: Bool = true, mustShow: Bool = false) {
        self.scales = scales.isEmpty ? [1] : scales
        self.wrapLines = max(1, wrapLines)
        self.wrapScale = wrapScale
        self.wrapsFirst = wrapsFirst
        self.cuts = cuts
        self.mustShow = mustShow
    }

    var floor: Double { scales.last ?? 1 }
}

/// One way to draw a line: the text, its scale, the most lines it may take.
private struct CpLineTry {
    let text: String
    let scale: Double
    let lines: Int
}

/// `text` fitted by `rule`. `wrap` breaks a text into at most so many lines at a scale, as it is
/// drawn (`panelWrappedLines` with the card's font), or nil when it needs more. Nil: dropped.
public func cpFitLine(_ text: String, rule: CpLineRule,
                      wrap: (_ text: String, _ scale: Double, _ lines: Int) -> [String]?) -> CpFittedLine? {
    for attempt in cpLineTries(text, rule: rule) {
        if let lines = wrap(attempt.text, attempt.scale, attempt.lines) { return CpFittedLine(lines: lines, scale: attempt.scale) }
    }
    guard rule.mustShow else { return nil }
    let first = text.split(separator: " ").first.map(String.init) ?? text
    return CpFittedLine(lines: [first], scale: rule.floor)
}

private func cpLineTries(_ text: String, rule: CpLineRule) -> [CpLineTry] {
    let forms = cpRailLineForms(text)
    let shortest = forms.last ?? text
    var tries: [CpLineTry] = []
    if rule.wrapsFirst {
        for scale in rule.scales {
            for form in forms {
                tries.append(CpLineTry(text: form, scale: scale, lines: 1))
                if rule.wrapLines > 1 { tries.append(CpLineTry(text: form, scale: scale, lines: rule.wrapLines)) }
            }
        }
    } else {
        for form in forms { for scale in rule.scales { tries.append(CpLineTry(text: form, scale: scale, lines: 1)) } }
        if rule.wrapLines > 1 { tries.append(CpLineTry(text: shortest, scale: rule.wrapScale, lines: rule.wrapLines)) }
    }
    if rule.cuts {
        tries += cpLeadingWordCuts(shortest).map { CpLineTry(text: $0, scale: rule.floor, lines: 1) }
    }
    if rule.mustShow {
        // At the floor, its words then its letters broken over two lines (never "…").
        let lines = max(2, rule.wrapLines)
        tries.append(CpLineTry(text: shortest, scale: rule.floor, lines: lines))
        if let first = shortest.split(separator: " ").first.map(String.init), first != shortest {
            tries.append(CpLineTry(text: first, scale: rule.floor, lines: lines))
        }
    }
    return tries
}

// MARK: - The elapsed body (stage 18, F-86c, F-89 item 9)

/// What ran out, from ChargePoint's own state (never the words drawn): an offer, a hold, a snooze,
/// or a fault / plug-out question. Carried through the widget's timeline entry to its view.
public enum CpElapsedKind: String, Sendable, Codable, CaseIterable {
    case offer, hold, snooze, prompt

    /// The body's title, in the status style. The last words are held together (NBSP).
    public var title: String {
        switch self {
        case .offer: "Offer time ran\u{00A0}out"
        case .hold: "Hold time ran\u{00A0}out"
        case .snooze: "Snooze\u{00A0}ended"
        case .prompt: "Time ran\u{00A0}out"
        }
    }

    /// The keys a card past its time offers, as HearthCore's elapsed overlay sets them.
    public var keys: [CpKey] { self == .prompt ? cpAskingElapsedKeys : cpElapsedKeys }
}

/// The line under the elapsed title.
public let cpElapsedBodyLine = "Refresh to\u{00A0}check"

/// ChargePoint's timed states whose body clears once their time passes (HearthCore's
/// `cpElapsingStates`): the offer, the holds, the snooze, and the fault / plug-out questions.
private func cpElapsingKind(_ phase: String) -> CpElapsedKind? {
    switch phase {
    case "ACCEPT_PENDING": .offer
    case "PENDING_PLUG_IN", "DIB_PENDING_PLUG_IN": .hold
    case "PASS": .snooze
    case "CHARGING_FAULT", "DIB_PLUG_OUT": .prompt
    default: nil
    }
}

/// The deadline of `state`'s timed queue entry, with what runs out at it; nil when the card shows
/// none (signed out, no site, a charging session, no deadline).
private func cpElapsingDeadline(_ state: CpState?) -> (until: Date, kind: CpElapsedKind)? {
    guard let state, !state.signedOut, !state.account.needsReauth, state.location != nil, state.charging == nil,
          case .inLine(_, let phase, _, let offer?, _) = state.waitlist, phase != "CHARGING",
          offer.untilMs > 0, let kind = cpElapsingKind(phase) else { return nil }
    return (Date(timeIntervalSince1970: Double(offer.untilMs) / 1_000), kind)
}

/// What ran out on `state`'s card at `now`; nil while its clock still runs, or when nothing timed.
public func cpElapsedKind(_ state: CpState?, now: Date) -> CpElapsedKind? {
    guard let timed = cpElapsingDeadline(state), timed.until <= now else { return nil }
    return timed.kind
}

/// `display` with the keys of a card past its time (`CpElapsedKind.keys`), as the brain's own
/// overlay sets them once it reads again: a widget entry drawn at the deadline, before that read,
/// offers no Accept or Keep charging the brain would refuse. Unchanged when nothing ran out.
func cpElapsedKeysApplied(_ display: CpSnapshot, kind: CpElapsedKind?) -> CpSnapshot {
    guard let kind else { return display }
    var next = display
    next.keys = kind.keys
    return next
}

public extension CpBrainCard {
    /// What ran out on the brain's card at `now`, from its state (phase and deadline), never its words.
    static func elapsedKind(_ record: CpBrainViewRecord, now: Date) -> CpElapsedKind? {
        cpElapsedKind(record.state, now: now)
    }

    /// When the brain's card changes by itself after `now`: its timed entry's deadline, the moment
    /// its body says what ran out (a widget entry is drawn then, should iOS be late to reload).
    static func elapsedDates(_ record: CpBrainViewRecord, after now: Date) -> [Date] {
        guard let timed = cpElapsingDeadline(record.state), timed.until > now else { return [] }
        return [timed.until]
    }
}

// MARK: - Keys' short whole forms (Android's `CpKeySpec.short`)

/// Each command's idle label and its short whole form. Only that idle label shortens: a working
/// label ("Accepting…") or a failed one is copy, drawn whole (F-89 item 1).
private let cpKeyShortForms: [String: (idle: String, short: String)] = [
    "still": ("Keep charging", "Charge"),
    "accept": ("Accept now", "Accept"),
    "signin": ("Sign in to ChargePoint", "Sign in"),
]

/// A key's labels, longest first: its own, then Android's short form when it is the idle label.
public func cpKeyLabelForms(command: String, label: String, working: Bool = false) -> [String] {
    guard !working, let forms = cpKeyShortForms[command], forms.idle == label else { return [label] }
    return [label, forms.short]
}

/// A key's label as drawn: each form at each of `scales` on one line, then on `wrapLines` (a key
/// beside another may take two), then the next form ("Keep charging" steps down a size, then reads
/// "Charge", F-88); nothing fits: its shortest at `floor`, then smaller in steps down to `least`
/// (measured, so it is drawn as measured), else at `least`. Never "…", never an idle label for a
/// working one.
public func cpKeyFit(command: String, label: String, working: Bool, scales: [Double], floor: Double,
                     least: Double? = nil, wrapLines: Int,
                     wrap: (_ text: String, _ scale: Double, _ lines: Int) -> [String]?) -> CpFittedLine {
    let forms = cpKeyLabelForms(command: command, label: label, working: working)
    for form in forms {
        for scale in scales {
            if let lines = wrap(form, scale, 1) { return CpFittedLine(lines: lines, scale: scale) }
        }
        guard wrapLines > 1 else { continue }
        for scale in scales {
            if let lines = wrap(form, scale, wrapLines) { return CpFittedLine(lines: lines, scale: scale) }
        }
    }
    let shortest = forms.last ?? label
    let lowest = min(floor, least ?? floor)
    for scale in stride(from: floor, through: lowest, by: -CP_KEY_SHRINK_STEP) {
        if let lines = wrap(shortest, scale, wrapLines) { return CpFittedLine(lines: lines, scale: scale) }
    }
    return CpFittedLine(lines: [shortest], scale: lowest)
}

/// How far a key's label steps below its floor at a time, when nothing fits there.
public let CP_KEY_SHRINK_STEP = 0.05

// MARK: - The body's detail line

/// The body's detail line's smaller size, and the most lines it takes. The widget's body and the
/// Live Activity's middle share these.
public let CP_BODY_NOTE_SHRINK: Double = 0.85
public let CP_BODY_NOTE_MOST_LINES = 3

/// The body's detail line (the speed line, "Charging numbers unavailable …"): one whole line at
/// its size, else a little smaller, else on as many lines as it takes at that size, up to three.
/// `fits`: whether the line fits so many lines at a scale, measured as drawn (`panelWrappedLines`).
public func cpBodyNoteLayout(fits: (_ scale: Double, _ lines: Int) -> Bool) -> (lines: Int, shrink: Double) {
    if fits(1, 1) { return (1, 1) }
    for lines in 1...CP_BODY_NOTE_MOST_LINES where fits(CP_BODY_NOTE_SHRINK, lines) {
        return (lines, CP_BODY_NOTE_SHRINK)
    }
    return (CP_BODY_NOTE_MOST_LINES, CP_BODY_NOTE_SHRINK)
}
