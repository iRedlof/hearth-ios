import Foundation

// Progress transparency (roadmap "Train 2", Android `WidgetProgress.kt` #53), ChargePoint's confirm
// pattern brought to the Home Assistant widget keys:
// - the tapped key shows a moving ring at once (a timer-driven ring: WidgetKit animates nothing else);
// - the step is named ("Opening garage…"); from 3 s the line says what it waits for ("Waiting for
//   the door sensor…"); from 10 s it also counts up from the tap;
// - it closes only onto the state Home Assistant reports, never before;
// - a failure, or no answer by the action's deadline, is held in place with the key that fixes it:
//   Check again re-reads only; Try again re-sends exactly one command.

/// A widget action whose result Home Assistant confirms some time after the tap.
public enum WidgetProgressAction: String, Sendable, CaseIterable, Codable {
    case garageOpen, garageClose
    case lock, unlock
}

/// How long an action usually takes, and when it is given up as no answer.
public struct WidgetProgressTiming: Sendable, Equatable {
    /// The usual time (the garage's travel bar fills over it).
    public let expected: TimeInterval
    /// Nothing confirmed by then: no answer.
    public let deadline: TimeInterval

    public init(expected: TimeInterval, deadline: TimeInterval) {
        self.expected = expected; self.deadline = deadline
    }
}

/// From this long after the tap the line says what it waits for.
public let widgetProgressWaitingAfter: TimeInterval = 3
/// From this long after the tap it also shows how long it has been.
public let widgetProgressElapsedAfter: TimeInterval = 10
/// A failed Unlock's Try again is offered this long after the failure (security review of Android #61).
public let unlockRetryWindow: TimeInterval = 30

extension WidgetProgressAction {
    /// The pressed key's running word.
    public var keyWord: String {
        switch self {
        case .garageOpen: "Opening…"
        case .garageClose: "Closing…"
        case .lock: "Locking…"
        case .unlock: "Unlocking…"
        }
    }

    /// The step's name while it is young. A lock names its own door ("Locking front door…").
    public func word(name: String) -> String {
        switch self {
        case .garageOpen: "Opening garage…"
        case .garageClose: "Closing garage…"
        case .lock: "Locking \(name.lowercased())…"
        case .unlock: "Unlocking \(name.lowercased())…"
        }
    }

    /// What it waits for, from `widgetProgressWaitingAfter`.
    public var waitingLine: String {
        switch self {
        case .garageOpen, .garageClose: "Waiting for the door sensor…"
        case .lock, .unlock: "Waiting for the lock…"
        }
    }

    /// The short form's waiting word, where the full line does not fit.
    public static let shortWaitingLine = "Confirming…"

    /// HA refused, errored, or it settled on the wrong end.
    public var failedTitle: String {
        switch self {
        case .garageOpen: "Didn't open"
        // A Close always has its safety follow-up's words (roadmap "Garage Close at the 60 s window").
        case .garageClose: "Garage didn't close"
        case .lock: "Didn't lock"
        case .unlock: "Didn't unlock"
        }
    }

    /// Nothing from Home Assistant by the deadline: it may still go through, so it says so.
    public var noAnswerTitle: String {
        switch self {
        case .garageOpen, .garageClose: "No answer from the garage"
        case .lock, .unlock: "No answer from the lock"
        }
    }

    /// Never sent (its dispatch deadline passed first, F-62): "Open wasn't sent", "Lock wasn't sent".
    public var notSentTitle: String {
        switch self {
        case .garageOpen: "Open wasn't sent"
        case .garageClose: "Close wasn't sent"
        case .lock: "Lock wasn't sent"
        case .unlock: "Unlock wasn't sent"
        }
    }

    /// HA still reports it moving after the held no answer: neutral, never "Didn't".
    public var stillMovingTitle: String {
        switch self {
        case .garageOpen: "Still opening"
        case .garageClose: "Still closing"
        case .lock: "Still locking"
        case .unlock: "Still unlocking"
        }
    }

    /// Garage: the Wyze cover holds "opening" 25 s after a command, then polls every 10 s, so a
    /// good open confirms at 25–35 s (expected 30 s; no answer at 60 s). Lock: locking → locked
    /// p50 4.6 s, p90 8.0 s on the owner's history (n = 28).
    public var timing: WidgetProgressTiming {
        switch self {
        case .garageOpen, .garageClose: WidgetProgressTiming(expected: 30, deadline: 60)
        case .lock, .unlock: WidgetProgressTiming(expected: 8, deadline: 30)
        }
    }

    /// How often the command's own wait reads Home Assistant (Android: garage 2 s, lock 1.2 s).
    public var pollInterval: TimeInterval {
        switch self {
        case .garageOpen, .garageClose: 2
        case .lock, .unlock: 1.2
        }
    }

    /// The garage's Open / Close (`DoorAction` raw values); nil for Stop and anything else.
    public init?(garage raw: String) {
        switch raw {
        case "open": self = .garageOpen
        case "close": self = .garageClose
        default: return nil
        }
    }

    /// The front door's Lock / Unlock (`LockAction` raw values); nil for anything else.
    public init?(lock raw: String) {
        switch raw {
        case "lock": self = .lock
        case "unlock": self = .unlock
        default: return nil
        }
    }
}

/// What a step draws now.
public enum WidgetProgressPhase: Equatable, Sendable {
    /// The command runs: the ring, the named step, the waiting line, the elapsed hint.
    case working
    /// Nothing confirmed by the deadline: no answer, with Check again.
    case noAnswer
}

/// The status line of a working step.
public enum WidgetProgressLine: Equatable, Sendable {
    /// Just tapped: the step's name ("Opening garage…").
    case named(String)
    /// From 3 s: what it waits for ("Waiting for the door sensor…").
    case waiting(String)
    /// From 10 s: the same, with the time since the tap counting up from the date.
    case waitingSince(String, Date)

    /// The words before any time.
    public var words: String {
        switch self {
        case .named(let words), .waiting(let words), .waitingSince(let words, _): words
        }
    }

    /// The line with its time as it reads at `now` ("Waiting for the lock… 0:12"), for measuring
    /// and for VoiceOver; the widget draws the time as a ticking timer instead.
    public func text(now: Date) -> String {
        guard case .waitingSince(let words, let since) = self else { return words }
        return words + " " + widgetElapsed(now.timeIntervalSince(since))
    }
}

/// "0:12", "1:05": minutes and two-digit seconds, rounded down, never negative.
public func widgetElapsed(_ interval: TimeInterval) -> String {
    let seconds = max(0, Int(interval.isFinite ? interval : 0))
    return "\(seconds / 60):" + String(format: "%02d", seconds % 60)
}

/// One running command's progress, drawn from the store's pending operation.
public struct WidgetProgress: Codable, Equatable, Sendable {
    public let action: WidgetProgressAction
    public let startedAt: Date
    /// The door's own name, for the lock's step name.
    public let name: String

    public init(action: WidgetProgressAction, startedAt: Date, name: String) {
        self.action = action; self.startedAt = startedAt; self.name = name
    }

    public var deadline: Date { startedAt.addingTimeInterval(action.timing.deadline) }

    public func phase(now: Date) -> WidgetProgressPhase { now < deadline ? .working : .noAnswer }

    /// A working step is drawn at most a second before its deadline, so it never reads no answer
    /// while its key still spins (Android `min(now, deadline − 1)`).
    public func drawnTime(now: Date) -> Date { min(now, deadline.addingTimeInterval(-1)) }

    public func line(now: Date) -> WidgetProgressLine {
        let age = now.timeIntervalSince(startedAt)
        if age >= widgetProgressElapsedAfter { return .waitingSince(action.waitingLine, startedAt) }
        return age >= widgetProgressWaitingAfter ? .waiting(action.waitingLine) : .named(action.word(name: name))
    }

    /// The same step in short words, where the full line does not fit.
    public func shortLine(now: Date) -> WidgetProgressLine {
        let age = now.timeIntervalSince(startedAt)
        let short = WidgetProgressAction.shortWaitingLine
        if age >= widgetProgressElapsedAfter { return .waitingSince(short, startedAt) }
        return age >= widgetProgressWaitingAfter ? .waiting(short) : .named(action.keyWord)
    }

    /// The pressed key's ring fills from the tap to the deadline (`ProgressView(timerInterval:)`).
    public var ring: ClosedRange<Date> { startedAt...deadline }
    /// The garage's travel bar fills over the usual time.
    public var travel: ClosedRange<Date> { startedAt...startedAt.addingTimeInterval(action.timing.expected) }

    /// The widget entries a working step needs after `now`: its line changes at 3 s and 10 s, and
    /// no answer at the deadline. Timer texts tick by themselves between them; these are entries
    /// of one timeline, not reloads.
    public func redrawDates(now: Date) -> [Date] {
        [widgetProgressWaitingAfter, widgetProgressElapsedAfter, action.timing.deadline]
            .map { startedAt.addingTimeInterval($0) }
            .filter { $0 > now }
    }
}

/// A working step's line forms, longest first: the full line, its short form, then the short
/// form's first word ("Waiting for the lock… 0:12", "Confirming… 0:12", "Confirming…").
public func widgetProgressForms(_ progress: WidgetProgress, now: Date) -> [WidgetProgressLine] {
    let full = progress.line(now: now), short = progress.shortLine(now: now)
    let firstWord = short.words.split(separator: " ").first.map(String.init) ?? short.words
    var forms = [full]
    if short != full { forms.append(short) }
    // The first word alone, unless it is already the whole short form (a timed one never is).
    var timed = false
    if case .waitingSince = short { timed = true }
    if timed || firstWord != short.words { forms.append(.named(firstWord)) }
    return forms
}

/// How a held step ended (stored on the operation, so it survives the widget process).
public enum WidgetHeldOutcome: String, Codable, Sendable, CaseIterable {
    /// Home Assistant refused or errored: "Didn't open", with Try again.
    case refused
    /// It moved and settled on the wrong end ("unlocked" after Lock): "Didn't lock", with Try again.
    case wrongEnd
    /// The lock reports jammed: "Lock jammed", with Try again.
    case jammed
    /// Nothing from Home Assistant by the deadline: "No answer from the lock", with Check again.
    case noAnswer
    /// HA still reports it moving after the held no answer: "Still locking", with Check again.
    case stillMoving
    /// Its dispatch deadline passed before it was sent, so it never was (F-62): "Lock wasn't
    /// sent", with Check again; after the re-read the card's normal keys come back. "No answer" is
    /// only for a command that was sent and not confirmed.
    case notSent
}

/// What a held line's key does.
public enum WidgetHeldKey: String, Codable, Equatable, Sendable {
    /// "Check again": a re-read only, never a send.
    case checkAgain
    /// "Try again": exactly one re-send of the same command.
    case tryAgain
    /// Nothing held on the key: the row's own action (a failed Unlock past its window).
    case rowAction
    /// Not a control: Safety alerts' Lock retry runs ("Still locking"); taps wait for it (F-59).
    case busy
}

/// A held failure or progress line: its forms, longest first, and its key.
public struct WidgetHeldLine: Codable, Equatable, Sendable {
    public let forms: [String]
    public let key: WidgetHeldKey
}

public let widgetCheckAgain = "Check again"
public let widgetTryAgain = "Try again"
/// The compact key's form of Check again where the whole phrase does not fit.
public let widgetCheckShort = "Check"
public let widgetLockJammed = "Lock jammed"
public let widgetNoAnswer = "No answer"
/// The shortest whole form of a never-sent command's line.
public let widgetNotSent = "Not sent"
private let widgetSeparator = " · "

/// The held line for `action` ended as `outcome`. `retryOpen`: a failed Unlock's Try again is still
/// within `unlockRetryWindow`; past it the line drops "· Try again" and the key is the row's own.
public func widgetHeldLine(_ action: WidgetProgressAction, _ outcome: WidgetHeldOutcome,
                           retryOpen: Bool = true) -> WidgetHeldLine {
    let title: String
    let key: WidgetHeldKey
    switch outcome {
    case .noAnswer:
        return WidgetHeldLine(forms: [action.noAnswerTitle + widgetSeparator + widgetCheckAgain,
                                      action.noAnswerTitle, widgetNoAnswer], key: .checkAgain)
    case .stillMoving:
        return WidgetHeldLine(forms: [action.stillMovingTitle + widgetSeparator + widgetCheckAgain,
                                      action.stillMovingTitle], key: .checkAgain)
    case .notSent:
        // The row already names its door, so the narrowest rows may drop the action word.
        return WidgetHeldLine(forms: [action.notSentTitle + widgetSeparator + widgetCheckAgain, action.notSentTitle,
                                      widgetNotSent], key: .checkAgain)
    case .jammed: title = widgetLockJammed; key = .tryAgain
    case .refused, .wrongEnd: title = action.failedTitle; key = .tryAgain
    }
    if action == .unlock && !retryOpen { return WidgetHeldLine(forms: [title], key: .rowAction) }
    // The garage row names the garage above its line, so a narrow row may drop the word.
    let shortest = action == .garageClose && outcome != .jammed ? ["Didn't close"] : []
    return WidgetHeldLine(forms: [title + widgetSeparator + widgetTryAgain, title] + shortest, key: key)
}

/// The phrases whose words stay together on one line (roadmap "Key phrases never break").
public let widgetKeptPhrases = [
    "Still disarming", "Still unlocking", "Still locking", "Still arming", "Still opening", "Still closing",
    "Didn't disarm", "Didn't unlock", "Didn't lock", "Didn't arm", "Didn't open", "Didn't close", "didn't close",
    "Check again", "Try again", "Lock jammed", "No answer", "wasn't sent", "Not sent",
]

/// `text` with the spaces inside every kept phrase swapped for no-break spaces (U+00A0), so a
/// line can break only between phrases. VoiceOver reads the same words.
public func widgetKeepPhrases(_ text: String) -> String {
    widgetKeptPhrases.reduce(text) { result, phrase in
        result.replacingOccurrences(of: phrase, with: phrase.replacingOccurrences(of: " ", with: "\u{00A0}"))
    }
}


/// How a step's one service call failed (roadmap "Delivery-unknown is not a refusal", from the
/// #222 safety review): only Home Assistant's own 4xx reply is a definite refusal ("Didn't … ·
/// Try again"). A client timeout, a lost connection, a 5xx or anything else means delivery is
/// unknown: the step keeps reading and ends as no answer (Check again, a re-read only), since on a
/// toggle relay a re-send could reverse a door that is moving.
public enum WidgetSendFailure: Equatable, Sendable {
    case refused(String)
    case deliveryUnknown
}

public func widgetSendFailure(_ error: Error) -> WidgetSendFailure {
    if let ha = error as? HaError, (400..<500).contains(ha.code) { return .refused(ha.message) }
    return .deliveryUnknown
}

/// When a step's command may still be sent (roadmap "Dispatch deadline", F-61): within 5 s after
/// its preflight read ends, and never later than 15 s after the tap. Otherwise it is never sent and
/// the step reads "No answer · Check again". An extension frozen after the tap must not wake and
/// send late; a cold start plus a remote-access preflight still sends an ordinary tap.
public let widgetDispatchAfterPreflight: TimeInterval = 5
public let widgetDispatchHardCap: TimeInterval = 15
/// On a wall clock (no monotonic one across processes), an age below this is a clock moved back.
public let widgetDispatchSkewTolerance: TimeInterval = 1

/// Why a send was refused, for its log line.
public enum WidgetDispatchExpiry: String, Sendable, Equatable {
    /// More than 5 s after the preflight read ended.
    case afterPreflight
    /// More than 15 s after the tap.
    case hardCap
    /// The wall clock says the tap is in the future (beyond the tolerance): not trusted.
    case clockSkew
}

/// The deadline's verdict now; nil: it may be sent. `monotonicAge`: the time since the tap on a
/// monotonic clock, where the tap and the send are in one process (it then decides the cap, and
/// the wall clock's skew no longer matters); else the wall clock's `now − tap` does.
public func widgetDispatchExpiry(tap: Date, preflightEnded: Date?, now: Date,
                                 monotonicAge: TimeInterval? = nil) -> WidgetDispatchExpiry? {
    if let monotonicAge {
        if monotonicAge > widgetDispatchHardCap { return .hardCap }
    } else {
        let age = now.timeIntervalSince(tap)
        if age < -widgetDispatchSkewTolerance { return .clockSkew }
        if age > widgetDispatchHardCap { return .hardCap }
    }
    if let preflightEnded, now.timeIntervalSince(preflightEnded) > widgetDispatchAfterPreflight { return .afterPreflight }
    return nil
}

/// The store's answer to a step asking to send its one command.
public enum WidgetDispatchClaim: Equatable, Sendable {
    /// Send now (the store has marked it dispatched).
    case claimed
    /// Past the dispatch deadline (or a jammed Unlock's window): never sent; the step reads no answer.
    case late(WidgetDispatchExpiry?)
    /// The step is no longer this card's: nothing more.
    case notCurrent
}

/// Runs one service call for a path that keeps reading after it (the Alarm card's arm and disarm,
/// `executeAlarmAction`): HA's own 4xx is rethrown (a definite refusal); a send of unknown delivery
/// (a timeout, a lost connection, a 5xx) is reported to `unknown` and swallowed, so the caller goes
/// on reading HA instead of treating it as a refusal (roadmap "Delivery-unknown is not a refusal").
public func widgetSendClassifying(_ send: () async throws -> Void, unknown: () async -> Void) async throws {
    do {
        try await send()
    } catch let error as CancellationError {
        throw error
    } catch {
        if Task.isCancelled { throw CancellationError() }
        switch widgetSendFailure(error) {
        case .refused: throw error
        case .deliveryUnknown: await unknown()
        }
    }
}

/// Whether Safety alerts' existing background retry for an Alarm action may run: only for an Arm
/// (the safe direction), never for Disarm (ruling F-63: a disarm only ever comes from the user's
/// own authenticated tap, as Unlock), and never after a send of unknown delivery.
public func alarmSafetyRetryApplies(_ result: AlarmActionResult, action: String, sendUncertain: Bool,
                                    enabled: Bool) -> Bool {
    guard AlarmAction(rawValue: action)?.isArm == true else { return false }
    return enabled && !sendUncertain && (result == .rejected || result == .unconfirmed)
}

/// The rail's words for an Alarm action whose send's delivery is unknown and that HA never
/// confirmed: no answer, with Check again (a re-read only), never Try again.
public let alarmNoAnswer = "No answer from the alarm"
