import Foundation

// The confirm trace (owner, 2026-12-16): the last `cpConfirmTraceKept` confirm events on this
// phone, so a slow confirm report carries its own evidence: when the tap was, when its intent
// returned, when the command ended, and which reload closed the step (the brain's push, the
// widget's own read, Hearth coming to the foreground, the phone's own wait, the intent's return,
// or the timeout). Privacy-safe by construction: a command kind, a surface, timings, a short random
// run id and the app build; never a token, an origin, an account, a charger or a site.

/// One confirm event.
public struct CpConfirmTraceEvent: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// The choice on a step was tapped (the second tap).
        case tap
        /// The answer intent returned (WidgetKit then draws the step again).
        case intentReturned
        /// The handed-off command's own end in this process (done, failed, unsettled).
        case commandEnded
        /// The step stopped loading on screen (closed onto the card, or showing its failure).
        case closed
    }

    /// What drew the step's end.
    public enum Closer: String, Codable, Sendable {
        /// None of the phone's own reloads: Hearth Brain's widget push.
        case push
        /// The widget's own scheduled re-read of the brain.
        case extensionRead
        /// Hearth came to the foreground (its reload is not rationed).
        case appForeground
        /// The phone's own wait for the command's end.
        case ownWait
        /// The reload WidgetKit makes after an intent returns.
        case intentReturn
        /// Nothing settled it by the deadline: no answer.
        case timeout
    }

    public let kind: Kind
    public let at: Date
    /// The first 8 characters of the step's run id (a random UUID made at the tap).
    public let run: String
    /// `widget` or `liveActivity`.
    public let surface: String
    /// The command kind (`join`, `leave`, `joinAuto`, …).
    public let command: String
    /// Seconds since the tap; nil on the tap itself.
    public let sinceTap: TimeInterval?
    public let closer: Closer?
    /// `done`, `failed`, `noAnswer`, `finding`, `unsettled`; nil on a tap or an intent's return.
    public let outcome: String?
    /// The app build (`CFBundleVersion`) that recorded it.
    public let build: String

    public init(kind: Kind, at: Date, run: String, surface: String, command: String, sinceTap: TimeInterval? = nil,
                closer: Closer? = nil, outcome: String? = nil, build: String) {
        self.kind = kind; self.at = at; self.run = String(run.prefix(8)); self.surface = surface
        self.command = command; self.sinceTap = sinceTap; self.closer = closer; self.outcome = outcome
        self.build = build
    }
}

/// A step's command as the trace names it: no target, no charger, no site.
public func cpConfirmTraceCommand(_ step: CpConfirmStep) -> String {
    switch step {
    case .perform(let name, _): return name
    case .setAuto(let mode): return "auto.\(mode.rawValue)"
    case .openExcludedChargers: return "excludedChargers"
    }
}

/// How many events the trace keeps.
public let cpConfirmTraceKept = 50

/// `event` added, newest last, the oldest dropped past `cpConfirmTraceKept`.
public func cpConfirmTrace(adding event: CpConfirmTraceEvent, to events: [CpConfirmTraceEvent]) -> [CpConfirmTraceEvent] {
    Array((events + [event]).suffix(cpConfirmTraceKept))
}

/// Whether `run` already has its `closed` event (a step is closed once).
public func cpConfirmTraceClosed(_ events: [CpConfirmTraceEvent], run: String) -> Bool {
    let short = String(run.prefix(8))
    return events.contains { $0.kind == .closed && $0.run == short }
}

/// A reload the phone itself asked for, stamped just before it asked.
public struct CpConfirmReloadStamp: Codable, Equatable, Sendable {
    public let cause: CpConfirmTraceEvent.Closer
    public let at: Date

    public init(cause: CpConfirmTraceEvent.Closer, at: Date) { self.cause = cause; self.at = at }
}

/// A stamp this recent names the reload being drawn (WidgetKit answers the phone's own reload
/// requests within about a second; a push reload stamps nothing).
public let cpConfirmStampFresh: TimeInterval = 3

/// The end a widget draw saw, for the trace.
public enum CpConfirmTraceOutcome: String, Sendable {
    case done, failed, noAnswer, finding
}

/// What closed the step drawn at `now`: the timeout for no answer; else a fresh stamp of the
/// phone's own reload; else the widget's own scheduled read when it is due (`expectedReloadAt`,
/// what its last timeline asked for); else the brain's push.
public func cpConfirmCloser(outcome: CpConfirmTraceOutcome, stamp: CpConfirmReloadStamp?, expectedReloadAt: Date?,
                            now: Date) -> CpConfirmTraceEvent.Closer {
    if outcome == .noAnswer { return .timeout }
    if let stamp, now >= stamp.at, now.timeIntervalSince(stamp.at) <= cpConfirmStampFresh { return stamp.cause }
    if let expectedReloadAt, now >= expectedReloadAt.addingTimeInterval(-1) { return .extensionRead }
    return .push
}

/// The trace as Diagnostics shows it: one block per run, its events with their times since the tap.
public func cpConfirmTraceText(_ events: [CpConfirmTraceEvent], timeZone: TimeZone) -> String {
    guard !events.isEmpty else { return "Confirm log: no confirms recorded yet" }
    var lines = ["Confirm log (last \(cpConfirmTraceKept), newest last)"]
    var order: [String] = []
    var byRun: [String: [CpConfirmTraceEvent]] = [:]
    for event in events {
        if byRun[event.run] == nil { order.append(event.run) }
        byRun[event.run, default: []].append(event)
    }
    for run in order {
        guard let runEvents = byRun[run], let first = runEvents.first else { continue }
        lines.append("\(first.command) · \(first.surface) · build \(first.build) · run \(run)")
        lines += runEvents.map { "  " + cpConfirmTraceLine($0, timeZone: timeZone) }
    }
    return lines.joined(separator: "\n")
}

private func cpConfirmTraceLine(_ event: CpConfirmTraceEvent, timeZone: TimeZone) -> String {
    let after = event.sinceTap.map { String(format: " +%.1f s", $0) } ?? ""
    let outcome = event.outcome.map { " (\($0))" } ?? ""
    switch event.kind {
    case .tap: return "tap \(cpConfirmClock(event.at, timeZone: timeZone))"
    case .intentReturned: return "intent returned\(after)"
    case .commandEnded: return "command ended\(after)\(outcome)"
    case .closed: return "closed\(after) by \(event.closer?.rawValue ?? "unknown")\(outcome)"
    }
}

private func cpConfirmClock(_ date: Date, timeZone: TimeZone) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let parts = calendar.dateComponents([.hour, .minute, .second], from: date)
    return String(format: "%02d:%02d:%02d", parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0)
}
