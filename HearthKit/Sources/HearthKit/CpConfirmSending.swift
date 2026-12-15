import Foundation

// A confirm step after its choice (owner, 2026-12-15): "shoot a loading over there and then when
// you get an acknowledgement you go back to the old page so that you don't jump the gun and go
// back and then later on there's no way to show the failure." So the step stays on its surface
// while the command runs: the tapped key reads "Joining…" with the others off, then the card
// comes back once Hearth Brain confirms it (the brain's push, the phone's own wait, or a read),
// and a failure or a timeout is shown on the step itself, with Try again and Cancel. Never
// "Joined" before the brain says so, and never a silent return to the card.

/// The command a step's choice is running, kept on the step's App Group record.
public struct CpConfirmSending: Codable, Equatable, Sendable {
    /// The choice (`CpConfirmAnswer.wire`): what the key reads while it runs and what Try again sends.
    public let answer: String
    /// The card command whose brain feedback ends it (`CpBrainCommandRequest.feedbackName` of the
    /// last step): "join", "auto", "leave", "accept", "snooze", "rejoin", "stop".
    public let command: String
    /// This run (a Try again is a new one): only its own end changes the record.
    public let runId: String
    public let startedAt: Date
    /// How it failed; nil while it runs.
    public var failure: String? = nil
    public var endedAt: Date? = nil

    public init(answer: String, command: String, runId: String, startedAt: Date) {
        self.answer = answer; self.command = command; self.runId = runId; self.startedAt = startedAt
    }

    /// The step's look once this run ended in `failure`.
    public func failed(_ failure: String, at date: Date) -> CpConfirmSending {
        var next = self
        next.failure = failure
        next.endedAt = date
        return next
    }

    /// When a run that nothing settles is drawn as the timeout: the card's own wait.
    public var deadline: Date { startedAt.addingTimeInterval(CpBrainCommandFeedback.pendingFor) }

    /// When the step goes, its failure shown for the card's time (`failureShownFor`).
    public var shownUntil: Date {
        (endedAt ?? deadline).addingTimeInterval(CpBrainCommandFeedback.failureShownFor)
    }
}

/// What a sending step draws.
public enum CpConfirmSendPhase: Equatable, Sendable {
    /// The tapped key reads its running word; nothing on the step can be tapped.
    case loading
    /// The step says it didn't work, and why, with Try again and Cancel.
    case failed(String)
    /// Hearth Brain confirmed it: the step closes and the card shows the new state.
    case done
}

/// The phase of `sending` at `now`. `feedback`: this account's last brain command as the App
/// Group keeps it, done or not (`CpBrainCommandFeedbackStore.latest`). The brain's feedback of
/// this run done for its last step is the acknowledgement, even after a timeout was shown (an
/// earlier step done, Join before Auto, is still loading). Else a failure (this run's own, or the
/// brain's) is shown, and no acknowledgement by the deadline (the card's wait) is the timeout,
/// whether the brain still runs it or never showed it: "Hearth Brain didn't answer", never
/// "Couldn't" as if it surely failed. A run with no feedback (the phone's own ChargePoint, or one
/// not begun) loads until the deadline.
public func cpConfirmSendPhase(_ sending: CpConfirmSending, feedback: CpBrainCommandFeedback?, now: Date) -> CpConfirmSendPhase {
    let mine = feedback.flatMap { $0.startedAt >= sending.startedAt.addingTimeInterval(-cpConfirmFeedbackSlack) ? $0 : nil }
    if let mine, mine.done, mine.command == sending.command { return .done }
    if let failure = sending.failure { return .failed(failure) }
    if let mine, let failure = mine.failure, mine.endedAt != nil, failure != CpBrainCommandText.timeout {
        return .failed(failure)
    }
    return now < sending.deadline ? .loading : .failed(CpBrainCommandText.timeout)
}

/// A feedback record begun up to this long before its step's run is still that run's (the two
/// clocks are the same phone's; this only absorbs the order the two writes land in).
let cpConfirmFeedbackSlack: TimeInterval = 1

/// How a handed-off run's own end leaves its step (`CpConfirmHandoff`): the brain's feedback read
/// once the command path returned.
public enum CpConfirmSendEnd: Equatable, Sendable {
    /// Done (or no brain feedback: the phone's own ChargePoint, whose card shows its outcome): the
    /// step closes.
    case done
    case failed(String)
    /// The phone stopped waiting while the brain still runs it: the step keeps loading; a later
    /// read, the brain's push or the wait's end settles it.
    case unsettled
}

public func cpConfirmSendEnd(_ sending: CpConfirmSending, feedback: CpBrainCommandFeedback?, now: Date) -> CpConfirmSendEnd {
    guard let feedback, feedback.startedAt >= sending.startedAt.addingTimeInterval(-cpConfirmFeedbackSlack) else {
        return .done
    }
    switch cpConfirmSendPhase(sending, feedback: feedback, now: now) {
    case .done: return .done
    case .failed(let line): return .failed(line)
    case .loading: return feedback.isRunning ? .unsettled : .done
    }
}

/// The card command a choice's brain feedback is named for (its last step's).
public func cpConfirmCommand(_ step: CpConfirmStep) -> String {
    switch step {
    case .perform(let name, let minutes):
        return CpBrainCommandRequest.action(name, snoozeMinutes: minutes)?.feedbackName ?? name
    case .setAuto(let mode): return CpBrainCommandRequest.autoSteps(mode.rawValue)?.last?.feedbackName ?? "auto"
    case .openExcludedChargers: return "excludedChargers"
    }
}

/// The tapped key's running word: the card's ("Joining…", `cpApplyingOperation`); Join + Auto
/// joins first.
public func cpConfirmWorkingLabel(_ step: CpConfirmStep) -> String {
    switch step {
    case .perform(let name, _):
        switch name {
        case "join": return "Joining…"
        case "unsnooze", "rejoin": return "Rejoining…"
        case "stop": return "Stopping…"
        default: return cpLiveWorkingWord(name)
        }
    case .setAuto(.join): return "Joining…"
    case .setAuto: return "Enabling Auto…"
    case .openExcludedChargers: return "Working…"
    }
}

/// The failed step's title ("Couldn't join"); its message is the failure line.
public func cpConfirmFailedTitle(_ step: CpConfirmStep) -> String {
    switch step {
    case .perform(let name, _):
        switch name {
        case "join": return "Couldn't join"
        case "leave": return "Couldn't leave"
        case "accept": return "Couldn't accept"
        case "snooze": return "Couldn't snooze"
        case "unsnooze", "rejoin": return "Couldn't rejoin"
        case "stop": return "Couldn't stop"
        default: return "Didn't work"
        }
    case .setAuto(.join): return "Couldn't join"
    case .setAuto: return "Couldn't start Auto"
    case .openExcludedChargers: return "Didn't work"
    }
}

/// The failed step's keys, Try again (the same choice) beside Cancel.
public let cpConfirmTryAgainTitle = "Try again"

/// The loading step's small line, in place of the site's.
public let cpConfirmWorkingEyebrow = "ChargePoint · Working…"

/// A sending step's widget entries: its look now, then at each moment it changes by itself (a
/// loading one reads as the timeout at its deadline), then the card at its end. Dates after `now`.
public func cpConfirmSendRedrawDates(_ record: CpPendingConfirm, phase: CpConfirmSendPhase?, now: Date) -> [Date] {
    guard let sending = record.sending, let phase else { return [] }
    let dates: [Date] = phase == .loading ? [sending.deadline, record.expiresAt] : [record.expiresAt]
    return dates.filter { $0 > now }
}

/// How soon a widget showing a loading step reads Hearth Brain again, should neither the brain's
/// push nor the phone's own wait settle it first: `CpBrainCommandFeedback.recheckAfter`, never past
/// the deadline. Nil once it is not loading.
public func cpConfirmSendReloadBy(_ record: CpPendingConfirm, phase: CpConfirmSendPhase?, now: Date) -> Date? {
    guard phase == .loading, let sending = record.sending else { return nil }
    return min(now.addingTimeInterval(CpBrainCommandFeedback.recheckAfter), sending.deadline)
}

/// A loading step younger than this is drawn without reading the brain first (it was just
/// answered: the read can only slow the loading look down); an older one reads the brain, which
/// settles its feedback, before it is drawn.
public let cpConfirmSendFreshSeconds: TimeInterval = 3
