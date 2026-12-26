import Foundation

// QA-182, QA-428: how a command tapped on the Live Activity ends is always shown there. Its step
// rides in the activity's content (`CpLiveContent.pendingStep`), and content of a newer brain state
// has none: Hearth Brain's push after every iPhone command, or the phone's own re-read. The step's
// App Group record outlives both, so the step is made again from it, only on the offer, hold or place
// in line it was tapped on, while that stands and its key is still the card's.
//
// Who draws what: the app's own writes keep a RUNNING step (the write carries the step's end, and
// the app ends it itself while it runs). Over a push only an ENDED one is drawn from the record
// (failed, or no answer once its wait is over): a push goes stale at the offer's end or after 30
// minutes, so with the app gone "Accepting…" would stand there with no keys.

/// How far two readings of one deadline may differ; a newer offer's is minutes later.
private let cpLiveSameDeadlineWithin: TimeInterval = 5

/// Whether `record`'s step was tapped on what `content` shows: the same target and the same time to
/// act by. Never on content without the brain's time (no brain), nor for a record kept before its
/// deadline was, on content that has one.
public func cpLiveSameOffer(_ record: CpPendingConfirm, on content: CpLiveContent) -> Bool {
    guard record.surface == .liveActivity, content.updatedAt != nil, !content.origin.isEmpty,
          record.origin == content.origin else { return false }
    switch (record.deadline, content.deadline) {
    case (nil, nil): return true
    case (let tapped?, let shown?): return abs(tapped.timeIntervalSince(shown)) <= cpLiveSameDeadlineWithin
    default: return false
    }
}

/// `content` with the step `record`'s run has on it now; nil when it has none: no run, a confirmed
/// one, another or a newer offer, its time over, or its key gone. `readingAfter`, `corrected`: as
/// `cpConfirmSendPhase`. `held`: a tap waits for this run (`cpLiveTapWaits`), so a confirmed one is
/// drawn as working too, until the card is read or its wait is over: no tap goes without a reaction.
public func cpLiveRunShown(_ record: CpPendingConfirm?, on content: CpLiveContent, feedback: CpBrainCommandFeedback?,
                           readingAfter: String? = nil, corrected: CpBrainCorrection? = nil, held: Bool = false, now: Date) -> CpLiveContent? {
    guard let record, let sending = record.sending, cpPendingConfirmLive(record, now: now),
          cpLiveSameOffer(record, on: content), let command = record.sentStep.flatMap(cpLiveKeyCommand),
          cpLiveOffers(content, command: command, now: now) else { return nil }
    let working = cpLiveWorkingStep(answer: sending.answer, token: record.token)
    switch cpConfirmSendPhase(sending, feedback: feedback, now: now, readingAfter: readingAfter, corrected: corrected) {
    case .loading, .finding:
        return content.showing(working, until: sending.deadline)
    case .failed, .joinedWithoutAuto:
        return content.showing(cpLiveFailedStep(answer: sending.answer, token: record.token), until: record.expiresAt)
    case .noAnswer:
        return content.showing(cpLiveNoAnswerStep(working), until: record.expiresAt)
    case .done:
        return held && now < sending.deadline ? content.showing(working, until: sending.deadline) : nil
    }
}

/// What the app or the extension writes over `shown` when it has read `content`: a step of the same
/// brain state kept as ever (`cpLiveKeepingWorking`), and on a newer state, which carries none, the
/// step the record's run has there.
public func cpLiveRefreshed(_ content: CpLiveContent, over shown: CpLiveContent, record: CpPendingConfirm?,
                            feedback: CpBrainCommandFeedback?, readingAfter: String? = nil,
                            corrected: CpBrainCorrection? = nil, now: Date) -> CpLiveContent {
    let running = record?.token == shown.pendingStep?.token && record?.sending.map { $0.failure == nil } == true
    let kept = cpLiveKeepingWorking(content, over: shown, running: running, now: now)
    guard kept.pendingStep == nil, content.updatedAt != shown.updatedAt else { return kept }
    return cpLiveRunShown(record, on: content, feedback: feedback, readingAfter: readingAfter, corrected: corrected,
                          now: now) ?? kept
}

/// What the activity draws: its content's own step (`cpLiveDrawn(_:stale:sending:earlyTap:)`); on
/// content with none, how the record's run ended, never that it runs (see above).
public func cpLiveDrawn(_ content: CpLiveContent, stale: Bool, record: CpPendingConfirm?, feedback: CpBrainCommandFeedback?,
                        corrected: CpBrainCorrection? = nil, now: Date) -> CpLiveContent {
    let token = record?.token ?? ""
    let shown = cpLiveDrawn(content, stale: stale, sending: record?.sending.map { (token, $0.answer) },
                            earlyTap: record?.earlyTapAt.map { (token, $0) }, now: now)
    // A step the content carries, also one that has just run out, is the content's own to draw.
    guard content.pendingStep == nil,
          let run = cpLiveRunShown(record, on: content, feedback: feedback, corrected: corrected, now: now),
          cpLiveWorkingLabel(run) == nil else { return shown }
    return run
}

/// Whether a first tap on `kind`'s key waits, because `record`'s command still runs for this offer,
/// or went through and the card that shows it has not been read yet (the old offer's keys still stand):
/// only Leave and Snooze, after an Accept (they could give up the charger it takes) or after
/// themselves. Accept never waits: after a Leave or Snooze that worked the brain refuses it, and after
/// one that failed it is what the owner needs. It ends with the run's own wait.
public func cpLiveTapWaits(_ record: CpPendingConfirm?, kind: CpConfirmKind, on content: CpLiveContent?,
                           feedback: CpBrainCommandFeedback?, corrected: CpBrainCorrection? = nil, now: Date) -> Bool {
    guard [.leave, .snooze].contains(kind), let record, let sending = record.sending, let content, cpLiveSameOffer(record, on: content),
          now < sending.deadline else { return false }
    switch cpConfirmSendPhase(sending, feedback: feedback, now: now, corrected: corrected) {
    case .loading, .finding, .done: break
    case .failed, .joinedWithoutAuto, .noAnswer: return false
    }
    return record.kind == kind || record.kind == .accept
}

/// What the Live Activity does once its run has ended.
public enum CpLiveSettled: Equatable, Sendable {
    /// A Stop tried again whose session is over: nothing failed, the step closes (QA-416).
    case close
    case failed(String)
    /// Not known: it still loads, also where a newer state took its step away meanwhile (QA-182).
    case redraw
    case nothing
}

/// `end`: the end just recorded, nil when the run is no longer the step's; `phase`: the step's phase with it.
public func cpLiveSettled(_ end: CpConfirmSendEnd?, phase: @autoclosure () -> CpConfirmSendPhase?) -> CpLiveSettled {
    switch end {
    case .failed(let line)?: phase() == .done ? .close : .failed(line)
    case .unsettled?: .redraw
    case .done?, nil: .nothing
    }
}

/// How long a waiting tap asks the brain; no answer by then counts as still running.
public let cpLiveRowWait: TimeInterval = 4

/// What a waiting tap does, from the brain's row of the running request.
public enum CpLiveWaitingTap: Equatable, Sendable {
    /// Still running, or not known: nothing opens, the running step stays.
    case wait
    /// It went through: the card has changed under the tap, so the card is read again; nothing opens.
    case readCard
    /// It failed: the tapped key opens its question.
    case open
}

/// `row`: nil when the brain has none or could not be read, which never proves that nothing was sent.
public func cpLiveWaitingTap(_ row: CpBrainRequestRow.Outcome?) -> CpLiveWaitingTap {
    switch row {
    case .finished?: .readCard
    case .ended?: .open
    case .running?, nil: .wait
    }
}

/// The write that makes the activity draw `shown` again without a step: a step drawn only from its
/// record leaves nothing in the content to close. Stamped as a step's close is, in the same band.
public func cpLiveRedraw(_ shown: CpLiveContent, localStart: Date? = nil) -> CpLiveStepWrite {
    let drawn = shown.showing(CpLiveStep(kind: "", token: ""), until: .distantFuture)
    return cpLiveLocalWrite(shown.withoutStep, over: drawn, localStart: localStart)
}
