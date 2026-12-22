import Foundation

// F-96 (#197 folded into the phone's diagnostics): a ChargePoint confirm run in the phone's ring
// (`CpPhoneDiagnosticsStore`), not a second ring. A run is keyed by its tap: the answer intent's
// entry (`confirmAnswer`, its return), the command's own end (`confirmEnd`, its command word in
// `state`) and the widget draw that closed its step (a `reload` whose state is `confirmDone`) all
// carry the same `tapAt`. Every word is short and dot-free: the ring's scrub masks a dotted word
// as a host and a long run of letters as a token (#272 review),
// so nothing new is uploaded and the brain's schema is unchanged. Fixed words only: a command
// word, a surface, an outcome and timings; never a target, a site, a charger, an account or a token.

/// The confirm run a widget draw no longer shows loading: its tap and how its step ended.
public struct CpConfirmClosing: Equatable, Sendable {
    public let tapAt: Date
    public let outcome: String

    public init(tapAt: Date, outcome: String) { self.tapAt = tapAt; self.outcome = outcome }

    /// The close a draw of a step that was loading (`sending`, its run) shows; nil while it loads.
    public static func drawn(sending: CpConfirmSending?, phase: CpConfirmSendPhase?, stepShown: Bool) -> CpConfirmClosing? {
        guard let sending, let outcome = CpPhoneDiagnosticWords.confirmClose(phase: phase, stepShown: stepShown) else { return nil }
        return CpConfirmClosing(tapAt: sending.startedAt, outcome: outcome)
    }
}

public extension CpPhoneDiagnosticWords {
    /// The state of the widget draw that closed a confirm step.
    static let confirmDone = "confirmDone"
    /// The name of a run's command-end entry.
    static let confirmEnd = "confirmEnd"

    /// How a widget draw of a step that was loading ends it: nil while it still loads; `done`
    /// (closed onto the card, or the brain confirmed it), `finding` (confirmed, still reading the
    /// place), `noAnswer` (the deadline), or `failed` (with Try again).
    static func confirmClose(phase: CpConfirmSendPhase?, stepShown: Bool) -> String? {
        guard stepShown else { return "done" }
        switch phase {
        case .loading?, nil: return nil
        case .done?: return "done"
        case .finding?: return "finding"
        case .noAnswer?: return "noAnswer"
        case .failed?, .joinedWithoutAuto?: return "failed"
        }
    }

    /// A run's short id: its tap time in milliseconds, base 36, the last six characters. Derived
    /// from the `tapAt` its entries share, so it is never stored or sent.
    static func confirmRun(_ tapAt: Date) -> String {
        String(String(confirmRunKey(tapAt), radix: 36).suffix(6))
    }

    /// A run's key: its tap in whole milliseconds. Compared as an integer, never as a `Date`, which a
    /// seconds-since-1970 round trip does not keep exactly (#272 review).
    static func confirmRunKey(_ tapAt: Date) -> Int64 {
        Int64((tapAt.timeIntervalSince1970 * 1000).rounded())
    }

    /// A step's command as the ring names it: its command word (`leave`, `autoJoin`), never its
    /// target; dot-free, as the ring keeps it.
    static func confirmCommand(_ step: CpConfirmStep) -> String {
        switch step {
        case .perform(let name, _): return name
        case .setAuto(let mode): return "auto" + mode.rawValue.prefix(1).uppercased() + mode.rawValue.dropFirst()
        case .openExcludedChargers: return "excludedChargers"
        }
    }

    /// The run's command end in this process: `done`, `failed` or `unsettled` (the phone stopped
    /// waiting; the brain's push, a read or the deadline settles it). A failure's line is never kept.
    static func confirmEnded(_ step: CpConfirmStep, end: CpConfirmSendEnd, surface: Surface, tapAt: Date,
                             now: Date) -> CpPhoneDiagnostic {
        let outcome = switch end {
        case .done: "done"
        case .failed: "failed"
        case .noAnswer: "noAnswer"
        case .unsettled: "unsettled"
        }
        return CpPhoneDiagnostic(t: now, kind: .intent, name: confirmEnd, surface: surface.rawValue,
                                 outcome: outcome, ms: ms(from: tapAt, to: now), tapAt: tapAt, state: confirmCommand(step))
    }

    /// The widget draw that closed the run's step: what drew it (`reason`) and how it ended.
    static func confirmClosed(reason: String, outcome: String, tapAt: Date, now: Date) -> CpPhoneDiagnostic {
        CpPhoneDiagnostic(t: now, kind: .reload, name: "chargePoint", surface: Surface.widget.rawValue, outcome: outcome,
                          ms: ms(from: tapAt, to: now), tapAt: tapAt, reason: reason, state: confirmDone)
    }

    /// How many runs the on-phone view shows, newest last.
    static let confirmRunsShown = 10

    /// The on-phone view (Settings › ChargePoint › ? › Diagnostics): each recent run, its command,
    /// surface and short id, then its intent's return, its command's end and its close, with the
    /// seconds since the tap. Only confirm entries; nothing else in the ring.
    static func confirmRunsText(_ entries: [CpPhoneDiagnostic], timeZone: TimeZone) -> String {
        let confirm = entries.filter { entry in
            entry.tapAt != nil && (entry.name == "confirmAnswer" || entry.name == confirmEnd
                || (entry.kind == .reload && entry.state == confirmDone))
        }
        var order: [Int64] = []
        var runs: [Int64: [CpPhoneDiagnostic]] = [:]
        for entry in confirm {
            guard let tapAt = entry.tapAt else { continue }
            let key = confirmRunKey(tapAt)
            if runs[key] == nil { order.append(key) }
            runs[key, default: []].append(entry)
        }
        guard !order.isEmpty else { return "Confirm runs: none recorded yet" }
        var lines = ["Confirm runs (last \(confirmRunsShown), newest last)"]
        for key in order.suffix(confirmRunsShown) {
            let events = runs[key] ?? []
            let tapAt = Date(timeIntervalSince1970: Double(key) / 1000)
            let command = events.first { $0.name == confirmEnd }?.state ?? "confirm"
            let surface = events.first?.surface ?? "-"
            lines.append("\(command) · \(surface) · run \(confirmRun(tapAt)) · tap \(clock(tapAt, timeZone: timeZone))")
            for event in events { lines.append("  " + runLine(event)) }
        }
        return lines.joined(separator: "\n")
    }

    private static func runLine(_ event: CpPhoneDiagnostic) -> String {
        let after = event.ms.map { String(format: "+%.1f s", Double($0) / 1000) } ?? ""
        let outcome = event.outcome.map { " (\($0))" } ?? ""
        if event.kind == .reload { return "closed \(after) by \(event.reason ?? "timeline")\(outcome)" }
        if event.name == "confirmAnswer" { return "intent returned \(after)\(outcome)" }
        return "command ended \(after)\(outcome)"
    }

    private static func clock(_ date: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.hour, .minute, .second], from: date)
        return String(format: "%02d:%02d:%02d", parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0)
    }
}
