import Foundation
import os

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
    /// Home Assistant answered 401 while the sign-in is good, and a read shows nothing changed (QA-193). The
    /// card says "wasn't sent"; for safety it is a refusal like any other: a Close's alert is owed, and Lock's
    /// approved retry (F-59) runs.
    case refusedNotSent
    /// The same 401, and nothing read says whether it went: the words of no answer, and for safety a refusal.
    case refusedUnconfirmed

    /// The words are "wasn't sent · Check again".
    public var saysNotSent: Bool { self == .notSent || self == .refusedNotSent }
    /// A definite failure, for the safety alerts.
    public var isDefiniteFailure: Bool { [.refused, .wrongEnd, .jammed, .refusedNotSent, .refusedUnconfirmed].contains(self) }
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
    case .noAnswer, .refusedUnconfirmed:
        return WidgetHeldLine(forms: [action.noAnswerTitle + widgetSeparator + widgetCheckAgain,
                                      action.noAnswerTitle, widgetNoAnswer], key: .checkAgain)
    case .stillMoving:
        return WidgetHeldLine(forms: [action.stillMovingTitle + widgetSeparator + widgetCheckAgain,
                                      action.stillMovingTitle], key: .checkAgain)
    case .notSent, .refusedNotSent:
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
    /// Stopped by its dispatch deadline before the request went (`WidgetNotSent`): never sent.
    case notSent
    /// Home Assistant answered 401, whether or not the sign-in could be renewed (QA-193, QA-292): it may have begun, so a
    /// read decides. "Wasn't sent" once that read agrees, "No answer" without one.
    case refusedNotSent
}

public func widgetSendFailure(_ error: Error) -> WidgetSendFailure {
    if error is WidgetNotSent { return .notSent }
    if let ha = error as? HaError, ha.message == HaClientText.notSent || haAnswered401(ha) { return .refusedNotSent }
    if let ha = error as? HaError, (400..<500).contains(ha.code) { return .refused(ha.message) }
    return .deliveryUnknown
}

/// Home Assistant answered 401. It can come after the change already began, a permission missing inside its
/// template, so on its own it never says the command did nothing (QA-193).
public func haAnswered401(_ error: any Error) -> Bool {
    haSignedOut(error) || (error as? HaError).map(haRefusedThoughSignedIn) == true
}

/// A step's command is sent within this long after its preflight read ends (roadmap "Dispatch
/// deadline", F-61), or never; the step then reads "<Action> wasn't sent · Check again" (F-62).
public let widgetDispatchAfterPreflight: TimeInterval = 5
/// And never later than this after the tap (the hard cap), on the continuous clock and on the wall
/// clock alike: either one expiring blocks the send. An extension frozen or a device asleep after
/// the tap must not wake and send late; a cold start plus a remote-access preflight still sends.
public let widgetDispatchHardCap: TimeInterval = 15
/// On the wall clock, an age below minus this is a clock moved back: not trusted, never sent.
public let widgetDispatchSkewTolerance: TimeInterval = 1

/// Why a send was refused, for its log line.
public enum WidgetDispatchExpiry: String, Sendable, Equatable {
    /// More than 5 s after the preflight read ended.
    case afterPreflight
    /// More than 15 s after the tap, on either clock.
    case hardCap
    /// The wall clock says the tap is in the future (beyond the tolerance).
    case clockSkew
}

/// The deadline's verdict now; nil: it may be sent. `monotonicAge`: the time since the tap on a
/// continuous clock (one that counts through device sleep), where the tap and the send are in one
/// process. The wall clock's cap and skew are always applied too (#222 re-review N2).
public func widgetDispatchExpiry(tap: Date, preflightEnded: Date?, now: Date,
                                 monotonicAge: TimeInterval? = nil) -> WidgetDispatchExpiry? {
    if let monotonicAge, monotonicAge > widgetDispatchHardCap { return .hardCap }
    let age = now.timeIntervalSince(tap)
    if age < -widgetDispatchSkewTolerance { return .clockSkew }
    if age > widgetDispatchHardCap { return .hardCap }
    if let preflightEnded, now.timeIntervalSince(preflightEnded) > widgetDispatchAfterPreflight { return .afterPreflight }
    return nil
}

/// The error a send stopped by its dispatch deadline throws (at the claim, or at the request's
/// dispatch boundary): it was never sent, so the step reads "wasn't sent", never no answer.
public struct WidgetNotSent: Error, Equatable, Sendable {
    public init() {}
}

/// A step's dispatch clock (F-61): a continuous clock from its own start (the intent's, or a
/// Safety retry attempt's: each has its own window), plus the wall clock. The store's claim checks
/// it before connecting; `inTime` again at the request's dispatch boundary. Every expiry is logged.
public final class WidgetDispatchClock: @unchecked Sendable {
    public let tap: Date
    private let start: ContinuousClock.Instant
    private let now: @Sendable () -> (Date, ContinuousClock.Instant)
    private let lock = NSLock()
    private var preflightEnded: Date?
    private var expired = false

    public init(tap: Date = .now,
                now: @escaping @Sendable () -> (Date, ContinuousClock.Instant) = { (Date(), ContinuousClock().now) },
                start: ContinuousClock.Instant = ContinuousClock().now) {
        self.tap = tap; self.now = now; self.start = start
    }

    /// The time since its start on the continuous clock (it counts through device sleep).
    public var monotonicAge: TimeInterval {
        let elapsed = start.duration(to: now().1).components
        return Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
    }

    /// Whether `inTime` ever refused a send (a request stopped at its dispatch boundary).
    public var expiredAtBoundary: Bool { lock.withLock { expired } }

    /// The claim's verdict, with the preflight's end kept for the second check; logged when late.
    public func claimed(_ claim: WidgetDispatchClaim, preflight: Date, id: String) -> WidgetDispatchClaim {
        lock.withLock { preflightEnded = preflight }
        if case .late(let expiry) = claim { log(expiry, id: id, preflight: preflight) }
        return claim
    }

    /// A preflight read ended (a Safety retry attempt's own, just before its send).
    public func preflight(ended at: Date) { lock.withLock { preflightEnded = at } }

    /// Still within the deadline now; a late one is logged and must not be sent.
    public func inTime(id: String) -> Bool {
        let preflight = lock.withLock { preflightEnded }
        guard let expiry = widgetDispatchExpiry(tap: tap, preflightEnded: preflight, now: now().0, monotonicAge: monotonicAge)
        else { return true }
        lock.withLock { expired = true }
        log(expiry, id: id, preflight: preflight)
        return false
    }

    private func log(_ expiry: WidgetDispatchExpiry?, id: String, preflight: Date?) {
        let slow = preflight.map { $0.timeIntervalSince(tap) > widgetDispatchAfterPreflight } ?? false
        widgetDispatchLogger.notice("dispatch expired \(expiry?.rawValue ?? "jammedWindow", privacy: .public) \(String(id.prefix(8)), privacy: .public) age=\(self.monotonicAge, format: .fixed(precision: 2), privacy: .public)s slowPreflight=\(slow, privacy: .public)")
    }
}

private let widgetDispatchLogger = Logger(subsystem: "com.rohit.hearth", category: "StepDispatch")

/// Safety alerts' Lock retry (F-59) holds the card ("Still locking") until it writes its own end,
/// or at most this long after its last sign of life (its start, each attempt, each claimed send),
/// so a retry iOS killed mid-run never leaves the lock without controls (N1). Above the worst
/// gap between signs: a read and a send, each up to its 10 s timeout, plus margin (R1).
public let widgetSafetyRetryStaleAfter: TimeInterval = 25

/// Whether `operation`'s Safety retry still holds the card at `now`.
public func alarmRetryActive(_ operation: AlarmOperation?, now: Date) -> Bool {
    guard let operation, operation.retrying == true, let alive = operation.retryAliveAt else { return false }
    let age = now.timeIntervalSince(alive)
    return age >= -widgetDispatchSkewTolerance && age < widgetSafetyRetryStaleAfter
}

/// An Alarm action its dispatch deadline stopped (F-62): "Arm wasn't sent", "Disarm wasn't sent".
public func alarmNotSentTitle(_ action: String) -> String {
    AlarmAction(rawValue: action)?.isArm == true ? "Arm wasn't sent" : action == "disarm" ? "Disarm wasn't sent" : "Wasn't sent"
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
        case .refused, .notSent, .refusedNotSent: throw error
        case .deliveryUnknown: await unknown()
        }
    }
}

/// Whether Safety alerts' existing background retry for an Alarm action may run: only for an Arm
/// (the safe direction), never for Disarm (ruling F-63: a disarm only ever comes from the user's
/// own authenticated tap, as Unlock), never after a send of unknown delivery, and
/// never after a 401 (QA-193: only Lock's retry may follow one).
public func alarmSafetyRetryApplies(_ result: AlarmActionResult, action: String, sendUncertain: Bool,
                                    enabled: Bool) -> Bool {
    guard AlarmAction(rawValue: action)?.isArm == true else { return false }
    return enabled && !sendUncertain && (result == .rejected || result == .unconfirmed)
}

/// How an Arm that was rejected before anything was sent ends, by what the panel read.
public enum ArmNeverSent: Equatable, Sendable {
    /// Going off: said on the card, no alert follows.
    case left(String)
    /// Someone else armed it, or it has no such mode: "Arm wasn't sent".
    case notSent
    /// Unreadable: Safety alerts' retry may still send it.
    case unread
}

public func armNeverSent(_ state: String?) -> ArmNeverSent {
    switch state {
    case nil, "unknown"?, "unavailable"?: .unread
    case "triggered"?: .left("triggered")
    default: .notSent
    }
}

/// The rail's words for an Alarm action whose send's delivery is unknown and that HA never
/// confirmed: no answer, with Check again (a re-read only), never Try again.
public let alarmNoAnswer = "No answer from the alarm"
