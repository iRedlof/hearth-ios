import Foundation

// The Live Activity's key row while a confirmed command runs (owner, 2026-12-15: "at least show
// that it is working"), and after it. The answer's tap turns the confirm step into a working step:
// the key's running word ("Accepting…"), with nothing to tap. It rides in the content as a step
// does (`CpLiveContent.pendingStep`), so it takes the step band's ordering (`cpLiveLocalWrite`), and
// the brain's next push (a new state, no step) replaces it: the acknowledgement. A failure turns it
// into a failed step ("Couldn't accept", Try again, Cancel). With no answer by its `stepUntil` (the
// card's wait) the activity goes stale, and a stale working step is drawn as no answer, with Try
// again and Cancel (`cpLiveDrawn`), even with the app suspended: the keys never come back silently.
// Kinds: `working:<answer wire>`, `failed:<answer wire>`, `noanswer:<answer wire>` (drawn only).
// HearthCore and the brain only carry the step.

/// The kind a working step carries: this prefix, then the choice's wire (`CpConfirmAnswer.wire`).
public let cpLiveWorkingKindPrefix = "working:"
/// The kind a failed step carries: this prefix, then the choice's wire.
public let cpLiveFailedKindPrefix = "failed:"
/// The kind a stale working step is drawn with (never sent): this prefix, then the choice's wire.
public let cpLiveNoAnswerKindPrefix = "noanswer:"

/// The step that says the choice `answer` (its wire) is running.
public func cpLiveWorkingStep(answer: String, token: String) -> CpLiveStep {
    CpLiveStep(kind: cpLiveWorkingKindPrefix + answer, token: token)
}

/// After `cpLiveFailedKindPrefix`: the command never left the phone.
private let cpLiveNotSentKindMark = "notsent:"

/// The step that says the choice `answer` (its wire) didn't work; `notSent`: it never left the phone.
public func cpLiveFailedStep(answer: String, token: String, notSent: Bool = false) -> CpLiveStep {
    CpLiveStep(kind: cpLiveFailedKindPrefix + (notSent ? cpLiveNotSentKindMark : "") + answer, token: token)
}

/// Whether `content`'s failed step says its command never left the phone.
func cpLiveStepNotSent(_ content: CpLiveContent) -> Bool {
    content.pendingStep?.kind.hasPrefix(cpLiveFailedKindPrefix + cpLiveNotSentKindMark) == true
}

/// The card's running word for a Live Activity key (`cpApplyingOperation`'s): "Accepting…",
/// "Snoozing…", "Leaving…".
public func cpLiveWorkingWord(_ command: String) -> String {
    switch command {
    case "accept": "Accepting…"
    case "snooze": "Snoozing…"
    case "leave": "Leaving…"
    // Keep charging, sent at once from the Live Activity (QA-109, F-105 Q6).
    case "still": "Keeping on…"
    default: "Working…"
    }
}

/// The choice a step of `prefix` names; nil for any other step.
func cpLiveStepChoice(_ content: CpLiveContent, prefix: String) -> CpConfirmStep? {
    guard let kind = content.pendingStep?.kind, kind.hasPrefix(prefix) else { return nil }
    let marked = kind.dropFirst(prefix.count)
    let wire = marked.hasPrefix(cpLiveNotSentKindMark) ? marked.dropFirst(cpLiveNotSentKindMark.count) : marked
    guard case .choose(let step)? = CpConfirmAnswer(wire: String(wire)) else { return nil }
    return step
}

/// The key command a choice answers ("accept"); nil for a choice no Live Activity key makes.
func cpLiveKeyCommand(_ step: CpConfirmStep) -> String? {
    if case .perform(let name, _) = step { return name }
    return nil
}

/// The running word `content`'s working step draws in place of the keys; nil when it shows none.
public func cpLiveWorkingLabel(_ content: CpLiveContent) -> String? {
    cpLiveStepChoice(content, prefix: cpLiveWorkingKindPrefix).map(cpConfirmWorkingLabel)
}

/// The content that draws the choice `answer` running until `until`, on the newest of what the
/// activity shows and what the store holds, as a confirm step is drawn (`cpLiveStepContent`): nil
/// when the key is no longer there for `origin`, the target the tap was for.
public func cpLiveWorkingContent(shown: CpLiveContent, stored: CpLiveContent?, answer: String, origin: String,
                                 token: String, until: Date) -> CpLiveContent? {
    guard case .choose(let step)? = CpConfirmAnswer(wire: answer), let command = cpLiveKeyCommand(step) else { return nil }
    let keyed = cpLiveCardStepContent(shown: shown, stored: stored, step: CpLiveStep(kind: command, token: token),
                                      origin: origin, until: until, now: nil)
    guard keyed.pendingStep != nil else { return nil }
    return keyed.showing(cpLiveWorkingStep(answer: answer, token: token), until: until)
}

/// A failed or no-answer step's words and keys: its title ("Couldn't accept", "No response"), then Try
/// again (the same choice) and Cancel. Nil for any other step.
public func cpLiveFailedButtons(_ content: CpLiveContent)
    -> (token: String, title: String, buttons: [CpPendingConfirmButton])? {
    guard let token = content.pendingStep?.token else { return nil }
    let title: String
    let step: CpConfirmStep
    if let failed = cpLiveStepChoice(content, prefix: cpLiveFailedKindPrefix) {
        step = failed
        // Keep charging's own words are the card's caption; its short ones fit beside the keys.
        title = failed != .perform("still") ? cpConfirmFailedTitle(failed)
            : cpLiveStepNotSent(content) ? CpFeedback.notSent.short : cpLiveKeepRefusedTitle
    } else if let unanswered = cpLiveStepChoice(content, prefix: cpLiveNoAnswerKindPrefix) {
        step = unanswered
        title = cpLiveNoAnswerTitle
    } else {
        return nil
    }
    return (token, title,
            [CpPendingConfirmButton(title: cpConfirmTryAgainTitle, answer: .choose(step), destructive: false, quiet: false),
             CpPendingConfirmButton(title: "Cancel", answer: .cancel, destructive: false, quiet: false)])
}

/// A refused Keep charging's short words.
let cpLiveKeepRefusedTitle = "Didn't go through"

/// No answer's short words in the activity's key row.
public let cpLiveNoAnswerTitle = CpFeedback.noResponse.short

/// The content that shows the choice `answer` failed until `until`, over the working step it ran
/// under (the same token and target): nil when the activity no longer shows that step.
public func cpLiveFailedContent(shown: CpLiveContent, answer: String, token: String, until: Date) -> CpLiveContent? {
    guard shown.pendingStep?.token == token, case .choose(let step)? = CpConfirmAnswer(wire: answer),
          let command = cpLiveKeyCommand(step), cpLiveOffers(shown, command: command, now: nil) else { return nil }
    return shown.showing(cpLiveFailedStep(answer: answer, token: token), until: until)
}

/// What the activity draws (`CpLiveActivityWidget`): its content, or, once stale (a step's time ran
/// out, or the brain's state is old), the content without its step, except that a working step
/// draws as no answer with Try again and Cancel. A command that was never acknowledged never ends
/// on the keys it was tapped from. `sending`: the step record's running choice (its token and
/// answer wire), read from the App Group; a confirm step whose choice is running (its working step
/// could not be written) draws as that working step, or, stale, no answer: never the live keys.
public func cpLiveDrawn(_ content: CpLiveContent, stale: Bool,
                        sending: (token: String, answer: String)? = nil,
                        earlyTap: (token: String, at: Date)? = nil) -> CpLiveContent {
    var shown = content
    // The step's own early tap (the App Group record's `earlyTapAt`): drawn with its caption even
    // when its redraw could not be written.
    if let earlyTap, let step = content.pendingStep, step.token == earlyTap.token, sending == nil,
       CpConfirmKind(rawValue: step.kind) != nil {
        shown.pendingStep = cpLiveEarlyStep(step)
    }
    if let sending, let step = content.pendingStep, step.token == sending.token,
       !step.kind.hasPrefix(cpLiveWorkingKindPrefix), !step.kind.hasPrefix(cpLiveFailedKindPrefix),
       !step.kind.hasPrefix(cpLiveNoAnswerKindPrefix) {
        shown.pendingStep = cpLiveWorkingStep(answer: sending.answer, token: sending.token)
    }
    guard stale else { return shown }
    guard let step = shown.pendingStep else { return shown }
    if step.kind.hasPrefix(cpLiveNoAnswerKindPrefix) { return shown }
    guard step.kind.hasPrefix(cpLiveWorkingKindPrefix) else { return shown.withoutStep }
    shown.pendingStep = cpLiveNoAnswerStep(step)
    return shown
}

/// A confirm step the owner tapped too soon: the same key and token, drawn with "Tap again".
public let cpLiveEarlyKindPrefix = "again:"

/// The writes a step still needs after an early tap's redraw: its working step, its failure and its
/// close. The redraw goes out only while they all fit in the band (`CP_LIVE_STEP_MAX_REVISION`).
public let CP_LIVE_EARLY_TAP_RESERVE = 3

func cpLiveEarlyStep(_ step: CpLiveStep) -> CpLiveStep {
    CpLiveStep(kind: cpLiveEarlyKindPrefix + step.kind, token: step.token)
}

/// The key a step asks for, with an early tap's mark taken off.
public func cpLiveStepKind(_ step: CpLiveStep) -> String {
    step.kind.hasPrefix(cpLiveEarlyKindPrefix) ? String(step.kind.dropFirst(cpLiveEarlyKindPrefix.count)) : step.kind
}

/// The step's one-line caption: "Tap again" after an early tap; nil otherwise.
public func cpLiveStepCaption(_ content: CpLiveContent) -> String? {
    content.pendingStep?.kind.hasPrefix(cpLiveEarlyKindPrefix) == true ? cpConfirmTapAgainTitle : nil
}

/// The redraw of an early tap on the step `token`: the same content with the step marked, once per
/// step, and only while the step's own remaining writes (`CP_LIVE_EARLY_TAP_RESERVE`) keep their
/// room in the band; nil when it is not to be written.
public func cpLiveEarlyTapContent(shown: CpLiveContent, token: String) -> CpLiveContent? {
    guard let step = shown.pendingStep, step.token == token, CpConfirmKind(rawValue: step.kind) != nil,
          (shown.stepRevision ?? 0) + 1 + CP_LIVE_EARLY_TAP_RESERVE <= CP_LIVE_STEP_MAX_REVISION else { return nil }
    var next = shown
    next.pendingStep = cpLiveEarlyStep(step)
    return next
}

/// A working step's no-answer step: the same choice and token.
func cpLiveNoAnswerStep(_ working: CpLiveStep) -> CpLiveStep {
    CpLiveStep(kind: cpLiveNoAnswerKindPrefix + working.kind.dropFirst(cpLiveWorkingKindPrefix.count), token: working.token)
}

/// What a refresh of the same brain state sends over a shown working or failed step: the step
/// kept while its time has not run out and its key is still there (a working one only while its
/// run stands, `running`: its record not yet settled); else `content` as read. A widget reload
/// during the command (which updates the activity from the extension) so never takes
/// "Accepting…" back to the keys too soon, nor a failure away before it has been seen.
public func cpLiveKeepingWorking(_ content: CpLiveContent, over shown: CpLiveContent, running: Bool,
                                 now: Date) -> CpLiveContent {
    guard content.pendingStep == nil, let step = shown.pendingStep,
          content.updatedAt == shown.updatedAt, content.origin == shown.origin else { return content }
    let kept: CpLiveContent
    if let unanswered = cpLiveStepChoice(shown, prefix: cpLiveNoAnswerKindPrefix) {
        // No answer stays until the brain's state changes or the owner cancels (no time of its own).
        guard cpLiveHasKey(content, for: unanswered) else { return content }
        kept = cpLivePersisting(content, step)
    } else if let working = cpLiveStepChoice(shown, prefix: cpLiveWorkingKindPrefix), running {
        guard cpLiveHasKey(content, for: working) else { return content }
        if let until = shown.stepUntil, until > now { return content.showing(step, until: until) }
        // Past its deadline with no answer: kept as no answer, never the keys it was tapped from.
        kept = cpLivePersisting(content, cpLiveNoAnswerStep(step))
    } else if let failed = cpLiveStepChoice(shown, prefix: cpLiveFailedKindPrefix), let until = shown.stepUntil,
              until > now, cpLiveHasKey(content, for: failed) {
        kept = content.showing(step, until: until)
    } else {
        return content
    }
    return kept
}

/// A running or failed choice keeps its step while its key is the stage's (what ran out since the
/// tap does not take it away).
private func cpLiveHasKey(_ content: CpLiveContent, for step: CpConfirmStep) -> Bool {
    guard let command = cpLiveKeyCommand(step) else { return false }
    return cpLiveOffers(content, command: command, now: nil)
}

/// Whether the Live Activity's card draws the key `command` on `content`: the card's one key rule
/// (`cpCardCommands`), never the content's older `keys` list, which has no Rejoin, Stop or I'm done
/// (QA-109). `now`: with what ran out by then (a step opening); nil: the stage's own keys.
public func cpLiveOffers(_ content: CpLiveContent, command: String, now: Date?) -> Bool {
    cpCardCommands(content, elapsed: now.flatMap { cpCardElapsed(content, now: $0) }).contains(command)
}

/// `cpLiveStepContent` with the card's key rule: a step opens only on a key the card draws
/// (`cpLiveOffers`), where HearthCore's own check reads the content's older `keys` (QA-109). The
/// base it opens on is HearthCore's choice (the newest of shown and stored), its other checks the
/// same: the step's target must be the one shown.
public func cpLiveCardStepContent(shown: CpLiveContent, stored: CpLiveContent?, step: CpLiveStep?, origin: String?,
                                  until: Date?, now: Date?) -> CpLiveContent {
    let base = cpLiveStepContent(shown: shown, stored: stored, step: nil, origin: origin, until: nil)
    guard let step, let origin, let until, origin == base.origin, !base.origin.isEmpty,
          cpLiveOffers(base, command: step.kind, now: now) else { return base }
    var next = base
    next.pendingStep = step
    next.stepUntil = until
    return next
}

/// `content` with `step` and no time of its own (it never makes the activity stale).
private func cpLivePersisting(_ content: CpLiveContent, _ step: CpLiveStep) -> CpLiveContent {
    var next = content.withoutStep
    next.pendingStep = step
    return next
}
