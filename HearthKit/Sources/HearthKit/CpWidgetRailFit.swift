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

/// `text`'s leading whole-word cuts, longest first: never the whole text, never one that ends on a
/// function word or a separator, and never one that drops a clock time (F-94: "Back in line at
/// 5:01 PM" is never "Back in line"). A kept phrase (no-break spaces) is one word.
public func cpLeadingWordCuts(_ text: String) -> [String] {
    let words = text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
    guard words.count > 1 else { return [] }
    return (1..<words.count).reversed().compactMap { count in
        guard !cpFragmentEndWords.contains(words[count - 1].lowercased()) else { return nil }
        let cut = words.prefix(count).joined(separator: " ")
        return cpKeepsClockTimes(cut, of: text) ? cut : nil
    }
}

// MARK: - Clock times (F-94)

/// A clock time as `cpClockString` writes it: "4:32 PM", "10:02 AM", or "17:05" in a 24-hour
/// locale. The time token itself, wherever it is in the line, whatever comes before it.
private let cpClockTimePattern = #"\b\d{1,2}:\d{2}(?:[ \x{00A0}]?(?:AM|PM|am|pm))?"#

/// The clock times in `text`, its no-break spaces read as spaces.
public func cpClockTimes(_ text: String) -> [String] {
    let plain = text.replacingOccurrences(of: "\u{00A0}", with: " ")
    guard let regex = try? NSRegularExpression(pattern: cpClockTimePattern) else { return [] }
    return regex.matches(in: plain, range: NSRange(plain.startIndex..., in: plain))
        .compactMap { Range($0.range, in: plain).map { String(plain[$0]) } }
}

/// Whether `text` holds a clock time (a deadline, a move-by, a back-in-line time).
public func cpContainsClockTime(_ text: String) -> Bool { !cpClockTimes(text).isEmpty }

/// Whether `shorter` keeps every clock time `text` has, each whole with its AM/PM.
public func cpKeepsClockTimes(_ shorter: String, of text: String) -> Bool {
    let kept = shorter.replacingOccurrences(of: "\u{00A0}", with: " ")
    return cpClockTimes(text).allSatisfy { kept.contains($0) }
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
    /// False: the line has no shorter forms ("A · B" dropping "B") either; it is whole or nothing.
    public let shortens: Bool
    /// The least a line that must show is drawn at (its readability floor): `CP_TEXT_FLOOR`, or the
    /// hero's own (`railWordShrink`). Never below its own smallest scale.
    public let least: Double

    public init(scales: [Double], wrapLines: Int, wrapScale: Double = 1, wrapsFirst: Bool = false,
                cuts: Bool = true, mustShow: Bool = false, shortens: Bool = true, least: Double = CP_TEXT_FLOOR) {
        self.scales = scales.isEmpty ? [1] : scales
        self.wrapLines = max(1, wrapLines)
        self.wrapScale = wrapScale
        self.wrapsFirst = wrapsFirst
        self.cuts = cuts && shortens
        self.mustShow = mustShow
        self.shortens = shortens
        self.least = min(least, scales.last ?? 1)
    }

    /// A deadline line ("Plug in by 4:32 PM", `subIsDeadline`): never shortened and never cut, so
    /// its time is never lost or left without its AM/PM. Whole on one line, else on two, else
    /// dropped whole (#265 re-review).
    public static func deadline(scales: [Double]) -> CpLineRule {
        CpLineRule(scales: scales, wrapLines: 2, wrapScale: scales.first ?? 1, shortens: false)
    }

    var floor: Double { scales.last ?? 1 }
}

/// The readability floor (#265 re-review 2): no text below 0.7 of its size, and no key label below
/// 0.75 of its own; below that a line takes a shorter form or is dropped whole. The hero keeps
/// its own rules. Never 4–5 pt text.
public let CP_TEXT_FLOOR = 0.7
public let CP_KEY_FLOOR = 0.75
/// The step a line takes below its sizes, measured, down to its floor.
public let CP_SHRINK_STEP = 0.05

/// The sizes from `from` down to `through` in `CP_SHRINK_STEP`s, rounded to the step (no 0.7499…).
func cpShrinkSteps(from: Double, through: Double) -> [Double] {
    guard from >= through - 0.0001 else { return [] }
    let count = Int(((from - through) / CP_SHRINK_STEP + 0.0001).rounded(.down))
    return (0...count).map { (((from - Double($0) * CP_SHRINK_STEP) * 100).rounded()) / 100 }
}

/// `text` with every clock time kept with its AM/PM: the space before it is no-break, so a line
/// never breaks or is cut between "4:32" and "PM".
public func cpKeepTimes(_ text: String) -> String {
    text.replacingOccurrences(of: #"(\d) (AM|PM)\b"#, with: "$1\u{00A0}$2", options: .regularExpression)
}

/// Whether `lines` break `text` between its words only, never inside one.
public func cpBreaksBetweenWords(_ lines: [String], of text: String) -> Bool {
    lines.flatMap { $0.split(separator: " ") } == text.split(separator: " ")
}

/// One way to draw a line: the text, its scale, the most lines it may take.
private struct CpLineTry {
    let text: String
    let scale: Double
    let lines: Int
}

/// `text` fitted by `rule`. `wrap` breaks a text into at most so many lines at a scale, as it is
/// drawn (`panelWrappedLines` with the card's font), or nil when it needs more. Every line breaks
/// between whole words; a word is broken by its letters only when it can't fit a line even at the
/// floor (F-82a). A time keeps its AM/PM. Nil: dropped (never for a line that must show).
public func cpFitLine(_ text: String, rule: CpLineRule,
                      wrap: (_ text: String, _ scale: Double, _ lines: Int) -> [String]?) -> CpFittedLine? {
    rule.mustShow ? cpFitShown(text, rule: rule, wrap: wrap) : cpFirstTry(cpKeepTimes(text), rule: rule, wrap: wrap)
}

/// A line that always shows (a state word, a title, a header's name): `cpFitLine` as if `rule`
/// must show, measured down to its last resort; never nil, never an unmeasured fallback.
public func cpFitShown(_ text: String, rule: CpLineRule,
                       wrap: (_ text: String, _ scale: Double, _ lines: Int) -> [String]?) -> CpFittedLine {
    let shown = CpLineRule(scales: rule.scales, wrapLines: rule.wrapLines, wrapScale: rule.wrapScale,
                           wrapsFirst: rule.wrapsFirst, cuts: rule.cuts, mustShow: true, shortens: rule.shortens,
                           least: rule.least)
    let kept = cpKeepTimes(text)
    return cpFirstTry(kept, rule: shown, wrap: wrap) ?? cpShownLastResort(kept, rule: shown, wrap: wrap)
}

/// Whether `shown`, how `text` is drawn by `cpFitShown`, is all of it on one line: decided by the room at the
/// size it is drawn at, never by its words.
public func cpShowsWhole(_ shown: CpFittedLine, of text: String,
                         wrap: (_ text: String, _ scale: Double, _ lines: Int) -> [String]?) -> Bool {
    cpFitLine(text, rule: CpLineRule(scales: [shown.scale], wrapLines: 1, shortens: false), wrap: wrap) != nil
}

/// The first of `rule`'s tries that fits, broken between whole words only.
private func cpFirstTry(_ text: String, rule: CpLineRule,
                        wrap: (_ text: String, _ scale: Double, _ lines: Int) -> [String]?) -> CpFittedLine? {
    for attempt in cpLineTries(text, rule: rule) {
        if let lines = wrap(attempt.text, attempt.scale, attempt.lines), cpBreaksBetweenWords(lines, of: attempt.text) {
            return CpFittedLine(lines: lines, scale: attempt.scale)
        }
    }
    return nil
}

/// A line that must show, when nothing above fitted: whole, smaller in measured steps down to its
/// floor (`least`); then a first word too wide for a line even at the floor broken by its letters
/// over two lines (F-82a); then its shortest form, its first word, at the largest size that fits.
/// It is never drawn below its floor; only a first word wider than the line at the floor is left
/// unmeasured. A line with a clock time never gives up the time for a shorter form.
private func cpShownLastResort(_ text: String, rule: CpLineRule,
                               wrap: (_ text: String, _ scale: Double, _ lines: Int) -> [String]?) -> CpFittedLine {
    let forms = rule.shortens ? cpRailLineForms(text).filter { cpKeepsClockTimes($0, of: text) } : [text]
    let shortest = forms.last ?? text
    let lines = cpContainsClockTime(shortest) ? max(2, rule.wrapLines) : rule.wrapLines
    for scale in cpShrinkSteps(from: rule.floor - CP_SHRINK_STEP, through: rule.least) {
        if let drawn = wrap(shortest, scale, lines), cpBreaksBetweenWords(drawn, of: shortest) {
            return CpFittedLine(lines: drawn, scale: scale)
        }
    }
    let first = shortest.split(separator: " ").first.map(String.init) ?? shortest
    if wrap(first, rule.least, 1) == nil, let broken = wrap(first, rule.least, 2) {
        return CpFittedLine(lines: broken, scale: rule.least)
    }
    for scale in rule.scales + cpShrinkSteps(from: rule.floor - CP_SHRINK_STEP, through: rule.least) {
        if let drawn = wrap(first, scale, 1) { return CpFittedLine(lines: drawn, scale: scale) }
    }
    return CpFittedLine(lines: [first], scale: rule.least)
}

private func cpLineTries(_ text: String, rule: CpLineRule) -> [CpLineTry] {
    // F-94: no shorter form drops a clock time; a line with one takes two lines before it is dropped.
    let forms = rule.shortens ? cpRailLineForms(text).filter { cpKeepsClockTimes($0, of: text) } : [text]
    let shortest = forms.last ?? text
    let wrapLines = cpContainsClockTime(text) ? max(2, rule.wrapLines) : rule.wrapLines
    var tries: [CpLineTry] = []
    if rule.wrapsFirst {
        for scale in rule.scales {
            for form in forms {
                tries.append(CpLineTry(text: form, scale: scale, lines: 1))
                if wrapLines > 1 { tries.append(CpLineTry(text: form, scale: scale, lines: wrapLines)) }
            }
        }
    } else {
        for form in forms { for scale in rule.scales { tries.append(CpLineTry(text: form, scale: scale, lines: 1)) } }
        if wrapLines > 1 { tries.append(CpLineTry(text: shortest, scale: rule.wrapScale, lines: wrapLines)) }
    }
    if rule.cuts {
        tries += cpLeadingWordCuts(shortest).map { CpLineTry(text: $0, scale: rule.floor, lines: 1) }
    }
    if rule.mustShow && wrapLines > 1 {
        // At the floor, whole on its lines.
        tries.append(CpLineTry(text: shortest, scale: rule.floor, lines: wrapLines))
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

/// Each command's short whole form (Android's `CpKeySpec.short`).
private let cpKeyShortForms: [String: String] = ["still": "Charge", "accept": "Accept", "signin": "Sign in"]

/// A key's labels, longest first: its own, then its command's short form, only while the key is
/// idle. Whether it is running is its state (`cpRunningCommand`), never its words: a running key's
/// progress copy ("Accepting…") is drawn whole (F-89 item 1, #265 re-review).
public func cpKeyLabelForms(command: String, label: String, working: Bool) -> [String] {
    guard !working, let short = cpKeyShortForms[command] else { return [label] }
    // Its short form once ("Accept" already is it).
    return [label, short].reduce(into: [String]()) { forms, form in if !forms.contains(form) { forms.append(form) } }
}

/// A key's label as drawn: each form at each of `scales` on one line, then on `wrapLines` (a key
/// beside another may take two), then the next form ("Keep charging" steps down a size, then reads
/// "Charge", F-88); nothing fits: its shortest form smaller in measured steps down to the key's
/// readability floor (`CP_KEY_FLOOR`) on one line, then on two whole-word lines, never below the
/// floor. Lines break between whole words only. Never "…", never an idle label for a working one.
public func cpKeyFit(command: String, label: String, working: Bool, scales: [Double], wrapLines: Int,
                     wrap: (_ text: String, _ scale: Double, _ lines: Int) -> [String]?) -> CpFittedLine {
    let forms = cpKeyLabelForms(command: command, label: label, working: working)
    func whole(_ text: String, _ scale: Double, _ lines: Int) -> [String]? {
        wrap(text, scale, lines).flatMap { cpBreaksBetweenWords($0, of: text) ? $0 : nil }
    }
    for form in forms {
        for scale in scales {
            if let lines = whole(form, scale, 1) { return CpFittedLine(lines: lines, scale: scale) }
        }
        guard wrapLines > 1 else { continue }
        for scale in scales {
            if let lines = whole(form, scale, wrapLines) { return CpFittedLine(lines: lines, scale: scale) }
        }
    }
    let shortest = forms.last ?? label
    let below = cpShrinkSteps(from: (scales.last ?? 1) - CP_SHRINK_STEP, through: CP_KEY_FLOOR)
    for scale in below {
        if let lines = whole(shortest, scale, 1) { return CpFittedLine(lines: lines, scale: scale) }
    }
    for scale in scales.filter({ $0 >= CP_KEY_FLOOR }) + below {
        if let lines = whole(shortest, scale, PanelKeyLines.most) { return CpFittedLine(lines: lines, scale: scale) }
    }
    // A single word wider than its key at the floor: drawn at the floor, never smaller.
    return CpFittedLine(lines: [shortest], scale: CP_KEY_FLOOR)
}

/// The most lines a key's label takes.
public enum PanelKeyLines { public static let most = 2 }

// MARK: - The body's detail line

/// The body's detail line's smaller size, and the most lines it takes. The widget's body and the
/// Live Activity's middle share these.
public let CP_BODY_NOTE_SHRINK: Double = 0.85
public let CP_BODY_NOTE_MOST_LINES = 3

/// The body's detail line (the speed line, "Charging numbers unavailable …"): one whole line at
/// its size, else a little smaller, else on as many lines as it takes at that size, up to three.
/// `fits`: whether the line fits so many lines at a scale, measured as drawn (`panelWrappedLines`).
public func cpBodyNoteLayout(fits: (_ scale: Double, _ lines: Int) -> Bool) -> (lines: Int, shrink: Double)? {
    if fits(1, 1) { return (1, 1) }
    for lines in 1...CP_BODY_NOTE_MOST_LINES where fits(CP_BODY_NOTE_SHRINK, lines) {
        return (lines, CP_BODY_NOTE_SHRINK)
    }
    // Three lines don't hold it at that size: smaller, in measured steps down to the floor.
    for scale in cpShrinkSteps(from: CP_BODY_NOTE_SHRINK - CP_SHRINK_STEP, through: CP_TEXT_FLOOR)
        where fits(scale, CP_BODY_NOTE_MOST_LINES) {
        return (CP_BODY_NOTE_MOST_LINES, scale)
    }
    // Not even at the floor: dropped whole (VoiceOver still reads it), never drawn smaller.
    return nil
}
