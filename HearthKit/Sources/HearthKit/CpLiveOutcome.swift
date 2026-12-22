import Foundation

// QA-182: how a command tapped on the Live Activity ended, always shown there. The step rides in
// the activity's content (`CpLiveContent.pendingStep`), but any newer content replaces it: the
// brain's push, which never carries one, or the phone's own re-read just after the command. The
// step's App Group record outlives both, so the activity's step is made from the record on
// whatever content it has now: running, failed, or no answer. Only on the offer, hold or session
// it was tapped on, while that still stands and its key is still the card's.

/// How far two readings of one deadline may differ; a newer offer's is minutes later.
private let cpLiveSameDeadlineWithin: TimeInterval = 5

/// Whether two keys' origins name the same offer, hold or session. The brain's origin is its scope
/// and target, compared whole. The phone's own also changes with every action and reading, so only
/// its account, place, queue and assignment count.
public func cpLiveSameTarget(_ a: String, _ b: String) -> Bool {
    guard !a.isEmpty, !b.isEmpty else { return false }
    if a == b { return true }
    guard let mine = CpRenderedOrigin.decode(a), let other = CpRenderedOrigin.decode(b) else { return false }
    return mine.context.accountGeneration == other.context.accountGeneration
        && mine.context.selectionRevision == other.context.selectionRevision
        && mine.queueRevision == other.queueRevision && mine.assignmentRevision == other.assignmentRevision
}

/// `content` with the step `record`'s run draws on it now; nil when it draws none: no run, a
/// confirmed one, another target or a newer offer, its time to act by passed, or its key gone.
/// `readingAfter`, `corrected`: as `cpConfirmSendPhase`.
public func cpLiveRunShown(_ record: CpPendingConfirm?, on content: CpLiveContent, feedback: CpBrainCommandFeedback? = nil,
                           readingAfter: String? = nil, corrected: CpBrainCorrection? = nil, now: Date) -> CpLiveContent? {
    guard let record, let sending = record.sending, cpLiveStands(record, on: content, now: now) else { return nil }
    let phase = cpConfirmSendPhase(sending, feedback: feedback, now: now, readingAfter: readingAfter, corrected: corrected)
    let working = cpLiveWorkingStep(answer: sending.answer, token: record.token)
    switch phase {
    case .loading:
        return content.showing(working, until: sending.deadline)
    case .finding:
        return content.showing(working, until: cpConfirmFindingEnds(sending))
    case .failed, .joinedWithoutAuto:
        // By its line: only a command that never left the phone is given it (`cpNotSentLine`, F-64).
        let notSent = record.sentStep.flatMap(cpLiveKeyCommand).map { sending.failure == cpNotSentLine($0) } ?? false
        return content.showing(cpLiveFailedStep(answer: sending.answer, token: record.token, notSent: notSent),
                               until: record.expiresAt)
    case .noAnswer:
        // The phone's own path has no row to ask: a ChargePoint reading made since is the answer.
        if let ended = sending.unansweredAt, let checked = content.checkedAt, checked > ended { return nil }
        return content.showing(cpLiveNoAnswerStep(working), until: record.expiresAt)
    case .done:
        return nil
    }
}

private func cpLiveStands(_ record: CpPendingConfirm, on content: CpLiveContent, now: Date) -> Bool {
    guard record.surface == .liveActivity, cpPendingConfirmLive(record, now: now),
          cpLiveSameTarget(record.origin, content.origin), let command = record.sentStep.flatMap(cpLiveKeyCommand),
          cpLiveOffers(content, command: command, now: now) else { return false }
    switch (record.deadline, content.deadline) {
    case (nil, nil): return true
    case (let tapped?, let shown?): return abs(tapped.timeIntervalSince(shown)) <= cpLiveSameDeadlineWithin
    default: return false
    }
}

/// What the activity draws: its content's own step (`cpLiveDrawn(_:stale:sending:earlyTap:)`), else
/// the one its record's run draws on this content. A run's step in the content gives way to its
/// record (confirmed, or failed where that write was refused), and goes once its key has run out.
public func cpLiveDrawn(_ content: CpLiveContent, stale: Bool, record: CpPendingConfirm?, feedback: CpBrainCommandFeedback?,
                        readingAfter: String? = nil, corrected: CpBrainCorrection? = nil, now: Date) -> CpLiveContent {
    let earlyTap = record?.earlyTapAt.map { (token: record?.token ?? "", at: $0) }
    let shown = cpLiveDrawn(content, stale: stale, sending: record?.sending.map { (record?.token ?? "", $0.answer) },
                            earlyTap: earlyTap)
    if let step = shown.pendingStep {
        guard let ran = cpLiveRanStep(shown) else { return shown }   // still asking
        guard let command = cpLiveKeyCommand(ran), cpLiveOffers(shown, command: command, now: now) else {
            return shown.withoutStep
        }
        guard let record, record.token == step.token, record.sending != nil,
              cpPendingConfirmLive(record, now: now) else { return shown }
    }
    let plain = shown.withoutStep
    guard var run = cpLiveRunShown(record, on: plain, feedback: feedback, readingAfter: readingAfter, corrected: corrected,
                                   now: now) else { return plain }
    // Nothing draws a stale activity again by itself, so it never stays on "Accepting…".
    if stale, let step = run.pendingStep, step.kind.hasPrefix(cpLiveWorkingKindPrefix) {
        run.pendingStep = cpLiveNoAnswerStep(step)
    }
    return run
}

/// The choice a running, failed or unanswered step names; nil for a step still asking.
private func cpLiveRanStep(_ content: CpLiveContent) -> CpConfirmStep? {
    [cpLiveWorkingKindPrefix, cpLiveFailedKindPrefix, cpLiveNoAnswerKindPrefix]
        .lazy.compactMap { cpLiveStepChoice(content, prefix: $0) }.first
}

/// What Try again on Keep charging may do, from ChargePoint's (or Hearth Brain's) state read after its tap.
public enum CpLiveRetryCheck: Equatable, Sendable {
    /// Its prompt still stands: send it, for this origin (the phone's own changes with each reading).
    case send(origin: String)
    /// The prompt has gone or is another one: send nothing, the card shows the state now.
    case gone
    /// The state could not be read, so nothing is sent; `end`: what the step then says.
    case unread(end: CpConfirmSendEnd)
}

/// Keep charging is sent without asking, so its Try again checks first that the prompt it answers
/// still applies. `read`: whether the state was read since the tap; `content`: what that read shows
/// (nil: no run to show). `resend`: the same request again, after no answer. The first one may have
/// gone through, so unread it is still not known, never "wasn't sent".
public func cpLiveRetryCheck(_ record: CpPendingConfirm?, read: Bool, on content: CpLiveContent?, resend: Bool,
                             now: Date) -> CpLiveRetryCheck {
    guard read else { return .unread(end: resend ? .unsettled : .failed(cpNotSentLine("still"))) }
    guard let record, let content, cpLiveStands(record, on: content, now: now) else { return .gone }
    return .send(origin: content.origin)
}

/// What a tap on a key sent at once did with its record.
public enum CpLiveSentAtOnce: Equatable, Sendable {
    /// Kept as running: send it.
    case sent
    /// The same key's run is still going: send nothing.
    case busy
    /// It could not be kept: send it all the same, with nothing to show it on.
    case unkept
}

public extension CpPendingConfirmBook {
    /// A Live Activity key sent without asking (Keep charging, F-105 Q6): its record, running from
    /// this tap, so it shows how it ended as every other key does.
    func sendAtOnce(_ command: String, on content: CpLiveContent, token: String, runId: String, requestIds: [String],
                    now: Date) -> CpLiveSentAtOnce {
        if let open = load(.liveActivity), let sending = open.sending, open.sentStep == .perform(command),
           cpLiveStands(open, on: content, now: now), cpConfirmSendPhase(sending, feedback: nil, now: now) == .loading {
            return .busy
        }
        guard let kind = CpConfirmKind(rawValue: command),
              let request = CpConfirmRequest(kind: kind, origin: content.origin, autoMode: nil) else { return .unkept }
        let words = CpConfirmContext(site: content.site, address: "", chargers: 0, snoozesLeft: content.snoozesLeft,
                                     autoArmed: content.autoOn, charger: content.charger)
        var record = cpOpenPendingConfirm(request, surface: .liveActivity, context: words, token: token, now: now)
        record.deadline = content.deadline
        do { try save(record.sending(.perform(command), runId: runId, requestIds: requestIds, now: now)) } catch {
            clear(.liveActivity)
            return .unkept
        }
        return .sent
    }
}

/// How the phone's own command ended, from its store after the command and its one settling read:
/// `uncertain`, `pending`: its operation may have reached ChargePoint, or never finished; `feedback`,
/// `action`: what the store says of it. Unknown is no answer, never done and never failed.
public func cpLivePhoneEnd(uncertain: Bool, pending: Bool, feedback: CpFeedback?, action: String?) -> CpConfirmSendEnd {
    if uncertain || pending || feedback == .noResponse { return .noAnswer }
    guard let feedback else { return .done }
    return .failed(feedback == .notSent ? cpNotSentLine(action) : feedback.message)
}

public func cpLivePhoneEnd(_ stored: CpStoreSnapshot) -> CpConfirmSendEnd {
    cpLivePhoneEnd(uncertain: stored.operation?.stage == .uncertain, pending: stored.operation != nil,
                   feedback: stored.ownershipFeedback, action: stored.feedbackAction?.rawValue)
}
