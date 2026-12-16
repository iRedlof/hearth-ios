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
    /// The brain request ids this choice is sent as, in order (one; two for Join + Auto on a brain
    /// before `joinAuto`). Made before anything is sent and kept across Try again after no answer,
    /// so a re-send is the same request, which the brain never runs twice (its replay guard).
    public let requestIds: [String]
    /// This run (a Try again is a new one): only its own end changes the record.
    public let runId: String
    public let startedAt: Date
    /// How it failed; nil while it runs (and for no answer, which is the deadline's, not a fact).
    public var failure: String? = nil
    public var endedAt: Date? = nil

    public init(answer: String, requestIds: [String], runId: String, startedAt: Date) {
        self.answer = answer; self.requestIds = requestIds; self.runId = runId; self.startedAt = startedAt
    }

    /// The request whose row ends the choice (its last step's).
    public var requestId: String { requestIds.last ?? "" }

    /// The step's look once this run ended in `failure`.
    public func failed(_ failure: String, at date: Date) -> CpConfirmSending {
        var next = self
        next.failure = failure
        next.endedAt = date
        return next
    }

    /// Try again after no answer: the same requests, as run `runId`, loading from `now`.
    public func retried(runId: String, now: Date) -> CpConfirmSending {
        CpConfirmSending(answer: answer, requestIds: requestIds, runId: runId, startedAt: now)
    }

    /// When a run nothing settles shows no answer: the card's own wait.
    public var deadline: Date { startedAt.addingTimeInterval(CpBrainCommandFeedback.pendingFor) }

    /// When the step goes, its failure (or no answer) shown for the card's time (`failureShownFor`).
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
    /// No acknowledgement by the deadline: it may still go through, so the step says so ("No answer
    /// from ChargePoint"), with Try again, which checks the brain's row before sending anything.
    case noAnswer
    /// Join + Auto joined, and Auto then didn't go on (the brain's `CP_JOIN_AUTO_NOT_STARTED`, with
    /// why): its own step, "Joined · Auto didn't start", whose key turns Auto on for the run the
    /// join started (a new request), never "Couldn't join".
    case joinedWithoutAuto(String)
    /// Hearth Brain confirmed it: the step closes and the card shows the new state.
    case done
}

/// The phase of `sending` at `now`. `feedback`: this account's last brain command as the App
/// Group keeps it, done or not (`CpBrainCommandFeedbackStore.latest`); only this run's own request
/// (`requestId`) counts. Its row done is the acknowledgement, even after no answer was shown. A
/// failure (this run's, or the brain's row) is shown. A timeout is never a failure: still loading
/// until the deadline, then no answer.
public func cpConfirmSendPhase(_ sending: CpConfirmSending, feedback: CpBrainCommandFeedback?, now: Date) -> CpConfirmSendPhase {
    let mine = feedback.flatMap { $0.requestId.lowercased() == sending.requestId.lowercased() ? $0 : nil }
    if let mine, mine.done { return .done }
    if let failure = sending.failure { return cpConfirmFailurePhase(failure) }
    if let mine, let failure = mine.failure, mine.endedAt != nil, failure != CpBrainCommandText.timeout {
        return cpConfirmFailurePhase(failure)
    }
    return now < sending.deadline ? .loading : .noAnswer
}

/// A failure line's phase: a join that went through with Auto refused is its own step.
func cpConfirmFailurePhase(_ line: String) -> CpConfirmSendPhase {
    guard line.hasPrefix(CP_JOIN_AUTO_NOT_STARTED) else { return .failed(line) }
    let why = line.dropFirst(CP_JOIN_AUTO_NOT_STARTED.count).drop { $0 == ":" || $0 == " " }
    return .joinedWithoutAuto(why.isEmpty ? CpBrainCommandText.autoNotStartedLine : String(why))
}

/// How a handed-off run's own end leaves its step (`CpConfirmHandoff`).
public enum CpConfirmSendEnd: Equatable, Sendable {
    /// Hearth Brain finished it: the step closes.
    case done
    case failed(String)
    /// Not known: the phone stopped waiting (a lost 202, a row not seen in time, the brain still
    /// running it), or this process's time ran out. The step keeps loading; the brain's push, a
    /// read, or the deadline (no answer) settles it. Never the card, never a failure.
    case unsettled
}

/// The end the command path's own result says (`CpBrainCommandResult`); nil: no result (cancelled,
/// or the run ended without one).
public func cpConfirmSendEnd(result: CpBrainCommandResult?) -> CpConfirmSendEnd {
    switch result {
    case .done?: return .done
    case .failed(let line)? where line == CpBrainCommandText.timeout: return .unsettled
    case .failed(let line)?: return .failed(line)
    case .stillRunning?, nil: return .unsettled
    }
}

/// What Try again after no answer does, from the brain's row of the run's request.
public enum CpConfirmRetryStep: Equatable, Sendable {
    /// The brain is still running it: keep loading, send nothing.
    case wait
    /// It ended: show that, send nothing.
    case settled(CpConfirmSendEnd)
    /// No row (the brain never had it, or it could not be read): send the SAME request again,
    /// which the brain runs at most once.
    case resend
}

public func cpConfirmRetryStep(_ row: CpBrainRequestRow.Outcome?) -> CpConfirmRetryStep {
    switch row {
    case .running?: return .wait
    case .finished?: return .settled(.done)
    case .ended(let note)?: return .settled(.failed(CpBrainRequestRow.ownerLine(note)))
    case nil: return .resend
    }
}

/// How many brain requests `step` is sent as: Join + Auto is one `joinAuto` on a brain that takes
/// it, else its two steps; everything else one.
public func cpConfirmRequestCount(_ step: CpConfirmStep, joinAuto: Bool) -> Int {
    if case .setAuto(let mode) = step {
        return CpBrainCommandRequest.autoSteps(mode.rawValue, joinAuto: joinAuto)?.count ?? 1
    }
    return 1
}

/// Join + Auto's request plan, decided at the tap (its request ids, `cpConfirmRequestCount`): one id
/// is one `joinAuto`; two, the join then `autoOn`. Try again sends the same plan, whatever the brain
/// says it takes by then.
public func cpConfirmJoinAuto(_ step: CpConfirmStep, requestIds: [String]) -> Bool {
    if case .setAuto(.join) = step { return requestIds.count == 1 }
    return false
}

/// "Joined · Auto didn't start"'s words and key.
public let cpConfirmJoinedNoAutoTitle = "Joined · Auto didn't start"
public let cpConfirmTurnAutoOnTitle = "Turn Auto on"
public let cpConfirmTurningAutoOnLine = "Turning Auto on for this run."

/// No answer's words on a step.
public let cpConfirmNoAnswerTitle = "No answer from ChargePoint"
public let cpConfirmNoAnswerLine = "It may still go through. Try again checks with Hearth Brain before sending."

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
    let dates: [Date] = phase == .loading
        ? [sending.startedAt.addingTimeInterval(cpConfirmConfirmingAfter),
           sending.startedAt.addingTimeInterval(cpConfirmElapsedAfter), sending.deadline, record.expiresAt]
        : [record.expiresAt]
    return dates.filter { $0 > now }
}

/// A loading step never sits on a still label (owner, 2026-12-15): its key's ring runs over the
/// whole wait (`cpConfirmLoadingRing`), and its line says more as the wait grows.
public enum CpConfirmLoadingLine: Equatable, Sendable {
    /// Just sent: the step's own line stays.
    case sent
    /// "Confirming with ChargePoint…".
    case confirming
    /// The same, with the time since the tap counting up from `since`.
    case confirmingSince(Date)
}

/// From this long after the tap, the step says it is confirming with ChargePoint.
public let cpConfirmConfirmingAfter: TimeInterval = 3
/// From this long after the tap, it also shows how long it has been.
public let cpConfirmElapsedAfter: TimeInterval = 10
public let cpConfirmConfirmingLine = "Confirming with ChargePoint…"

public func cpConfirmLoadingLine(_ sending: CpConfirmSending, now: Date) -> CpConfirmLoadingLine {
    let age = now.timeIntervalSince(sending.startedAt)
    if age >= cpConfirmElapsedAfter { return .confirmingSince(sending.startedAt) }
    return age >= cpConfirmConfirmingAfter ? .confirming : .sent
}

/// The wait the loading key's ring fills over: tap to deadline. WidgetKit animates only
/// timer-driven views, so this (`ProgressView(timerInterval:)`) moves where a spinner would not.
public func cpConfirmLoadingRing(_ sending: CpConfirmSending) -> ClosedRange<Date> {
    sending.startedAt...sending.deadline
}

/// The same for a Live Activity step, which keeps only its deadline (`stepUntil`).
public func cpConfirmLoadingRing(until: Date) -> ClosedRange<Date> {
    until.addingTimeInterval(-CpBrainCommandFeedback.pendingFor)...until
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
