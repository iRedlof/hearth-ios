import Foundation

// QA-65 (F-86): the ChargePoint widget never cuts a line with "…" (the QA-34 / F-82 pattern:
// whole, then shorter whole forms, then the leading whole words that fit; the first word always
// shows), and an elapsed offer, hold or snooze says what ran out in its body.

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

/// The first of `line`'s whole forms that `fits`; else the leading whole words of its shortest
/// form that do, and always at least its first word. Never "…".
public func cpRailLineFit(_ line: String, fits: (String) -> Bool) -> String {
    let forms = cpRailLineForms(line)
    if let form = forms.first(where: fits) { return form }
    let words = (forms.last ?? line).split(separator: " ", omittingEmptySubsequences: true).map(String.init)
    guard let first = words.first else { return line }
    var kept = first
    for word in words.dropFirst() {
        let longer = kept + " " + word
        guard fits(longer) else { break }
        kept = longer
    }
    return kept
}

// MARK: - The elapsed body (stage 18)

/// What ran out, in the body's status style (F-86): an offer, a hold, a snooze. The last words
/// are held together (NBSP), so they never break apart.
public let cpElapsedOfferTitle = "Offer time ran\u{00A0}out"
public let cpElapsedHoldTitle = "Hold time ran\u{00A0}out"
public let cpElapsedSnoozeTitle = "Snooze\u{00A0}ended"
public let cpElapsedBodyTitles: Set<String> = [cpElapsedOfferTitle, cpElapsedHoldTitle, cpElapsedSnoozeTitle]
/// The line under it.
public let cpElapsedBodyLine = "Refresh to\u{00A0}check"

/// The body's title when an offer's, hold's or snooze's time has passed (the elapsed card that
/// `cpApplyReadingOverlays` draws: Android's `unavailableTime`), from ChargePoint's own state,
/// never the words drawn. Overdue and done keep their body.
public func cpElapsedBodyTitle(_ state: CpState, now: Date) -> String? {
    guard state.charging == nil, case .inLine(_, let phase, _, let offer?, _) = state.waitlist,
          offer.untilMs > 0, Double(offer.untilMs) <= now.timeIntervalSince1970 * 1_000 else { return nil }
    switch phase {
    case "ACCEPT_PENDING": return cpElapsedOfferTitle
    case "PENDING_PLUG_IN", "DIB_PENDING_PLUG_IN": return cpElapsedHoldTitle
    case "PASS": return cpElapsedSnoozeTitle
    default: return nil
    }
}

/// `display` with the elapsed body's title, in the status style, when its body names nowhere
/// to go; anything else unchanged.
public func cpApplyElapsedBody(_ display: CpSnapshot, state: CpState, now: Date) -> CpSnapshot {
    guard display.goTo == nil, let title = cpElapsedBodyTitle(state, now: now) else { return display }
    var next = display
    next.goToLabel = title
    next.goToLabelIsStatus = true
    return next
}

/// A rail line on one line in its first whole form that fits, else its shortest form whole on two
/// lines (`fitsTwo`, the room for two), else its leading whole words on one (QA-65: "Check the
/// ChargePoint app" over "Check the").
public func cpRailLineLayout(_ line: String, fitsOne: (String) -> Bool,
                             fitsTwo: (String) -> Bool) -> (text: String, lines: Int) {
    let forms = cpRailLineForms(line)
    if let form = forms.first(where: fitsOne) { return (form, 1) }
    if let last = forms.last, fitsTwo(last) { return (last, 2) }
    return (cpRailLineFit(line, fits: fitsOne), 1)
}

// MARK: - Keys' short whole forms (Android's `CpKeySpec.short`)

/// A key's labels, longest first: its own, then Android's short form for that command.
public func cpKeyLabelForms(command: String, label: String) -> [String] {
    let short: String? = switch command {
    case "still": "Keep on"
    case "accept": label == "Accept" ? nil : "Accept"
    case "signin": label == "Sign in" ? nil : "Sign in"
    default: nil
    }
    return short.map { [label, $0] } ?? [label]
}

/// The first of the key's labels that `fits`; else its shortest, which the key shrinks, never cuts.
public func cpKeyLabel(command: String, label: String, fits: (String) -> Bool) -> String {
    let forms = cpKeyLabelForms(command: command, label: label)
    return forms.first(where: fits) ?? forms[forms.count - 1]
}

// MARK: - The body's detail line

/// The body's detail line's smaller size (its old shrink factor), and the most lines it takes.
public let CP_BODY_NOTE_SHRINK: Double = 0.85
public let CP_BODY_NOTE_MOST_LINES = 3

/// The body's detail line (the speed line, "Charging numbers unavailable …"): one whole line at
/// its size, else a little smaller, else as many lines as its words take (a margin for where
/// they break), up to three; measured, never cut with "…".
public func cpBodyNoteLayout(textWidth: Double, iconWidth: Double, width: Double) -> (lines: Int, shrink: Double) {
    if iconWidth + textWidth <= width { return (1, 1) }
    let shrink = CP_BODY_NOTE_SHRINK
    if (iconWidth + textWidth) * shrink <= width { return (1, shrink) }
    let room = max(1, (width - iconWidth * shrink) * 0.85)
    return (min(CP_BODY_NOTE_MOST_LINES, Int((textWidth * shrink / room).rounded(.up))), shrink)
}
