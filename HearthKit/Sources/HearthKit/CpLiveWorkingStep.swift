import Foundation

// The Live Activity's key row while a confirmed command runs (owner, 2026-12-15: "at least show
// that it is working"). The answer's tap closes the confirm step and puts a working step in its
// place: the key's running word ("Accepting…"), with nothing to tap. It rides in the content as a
// step does (`CpLiveContent.pendingStep`, kind `working:<command>`), so it takes the step band's
// ordering (`cpLiveLocalWrite`), the brain's next push (a new state, no step) replaces it, and it
// goes stale at its `stepUntil`, the feedback's own wait, so the keys come back by themselves if
// nothing settles it. HearthCore and the brain are unchanged: they only carry the step.

/// The kind a working step carries: this prefix, then the command.
public let cpLiveWorkingKindPrefix = "working:"

/// The step that says `command` is running.
public func cpLiveWorkingStep(_ command: String, token: String) -> CpLiveStep {
    CpLiveStep(kind: cpLiveWorkingKindPrefix + command, token: token)
}

/// The card's running word for a Live Activity key (`cpApplyingOperation`'s): "Accepting…",
/// "Snoozing…", "Leaving…".
public func cpLiveWorkingWord(_ command: String) -> String {
    switch command {
    case "accept": "Accepting…"
    case "snooze": "Snoozing…"
    case "leave": "Leaving…"
    default: "Working…"
    }
}

/// The running word `content`'s working step draws in place of the keys; nil when it shows none.
public func cpLiveWorkingLabel(_ content: CpLiveContent) -> String? {
    guard let kind = content.pendingStep?.kind, kind.hasPrefix(cpLiveWorkingKindPrefix) else { return nil }
    return cpLiveWorkingWord(String(kind.dropFirst(cpLiveWorkingKindPrefix.count)))
}

/// The content that draws `command` running until `until`, on the newest of what the activity
/// shows and what the store holds, as a confirm step is drawn (`cpLiveStepContent`): nil when the
/// key is no longer there for `origin`, the target the tap was for.
public func cpLiveWorkingContent(shown: CpLiveContent, stored: CpLiveContent?, command: String, origin: String,
                                 token: String, until: Date) -> CpLiveContent? {
    let keyed = cpLiveStepContent(shown: shown, stored: stored, step: CpLiveStep(kind: command, token: token),
                                  origin: origin, until: until)
    guard keyed.pendingStep != nil else { return nil }
    return keyed.showing(cpLiveWorkingStep(command, token: token), until: until)
}

// A failed run on the activity (`CpConfirmSendPhase.failed`): the row says it didn't work
// ("Couldn't accept") with Try again (the same choice) and Cancel, until `stepUntil`, the card's
// failure time; then the keys come back by themselves. Kind `failed:<answer wire>`.

/// The kind a failed step carries: this prefix, then the choice's wire (`CpConfirmAnswer.wire`).
public let cpLiveFailedKindPrefix = "failed:"

/// The step that says the choice `answer` (its wire) didn't work.
public func cpLiveFailedStep(answer: String, token: String) -> CpLiveStep {
    CpLiveStep(kind: cpLiveFailedKindPrefix + answer, token: token)
}

/// The choice a failed step tries again; nil for any other step.
func cpLiveFailedChoice(_ content: CpLiveContent) -> CpConfirmStep? {
    guard let kind = content.pendingStep?.kind, kind.hasPrefix(cpLiveFailedKindPrefix),
          case .choose(let step)? = CpConfirmAnswer(wire: String(kind.dropFirst(cpLiveFailedKindPrefix.count)))
    else { return nil }
    return step
}

/// A failed step's words and keys: its title ("Couldn't accept"), then Try again and Cancel.
public func cpLiveFailedButtons(_ content: CpLiveContent)
    -> (token: String, title: String, buttons: [CpPendingConfirmButton])? {
    guard let step = cpLiveFailedChoice(content), let token = content.pendingStep?.token else { return nil }
    return (token, cpConfirmFailedTitle(step),
            [CpPendingConfirmButton(title: cpConfirmTryAgainTitle, answer: .choose(step), destructive: false, quiet: false),
             CpPendingConfirmButton(title: "Cancel", answer: .cancel, destructive: false, quiet: false)])
}

/// The content that shows the choice `answer` failed until `until`, over the working step it ran
/// under (the same token and target): nil when the activity no longer shows that step.
public func cpLiveFailedContent(shown: CpLiveContent, answer: String, token: String, until: Date) -> CpLiveContent? {
    guard shown.pendingStep?.token == token, case .choose(.perform(let name, _))? = CpConfirmAnswer(wire: answer),
          shown.keys.contains(where: { $0.command == name }) else { return nil }
    return shown.showing(cpLiveFailedStep(answer: answer, token: token), until: until)
}

/// What a refresh of the same brain state sends over a shown working or failed step: the step
/// kept while its time has not run out and its key is still there (a working one only while its
/// command still runs, `running`, the phone's feedback); else `content` as read. A widget reload
/// during the command (which updates the activity from the extension) so never takes
/// "Accepting…" back to the keys too soon, nor a failure away before it has been seen; the
/// refresh after a failed command (its feedback ended) does end the working step.
public func cpLiveKeepingWorking(_ content: CpLiveContent, over shown: CpLiveContent, running: Bool,
                                 now: Date) -> CpLiveContent {
    guard content.pendingStep == nil, let step = shown.pendingStep, let until = shown.stepUntil, until > now,
          content.updatedAt == shown.updatedAt, content.origin == shown.origin else { return content }
    let command: String
    if cpLiveWorkingLabel(shown) != nil, running {
        command = String(step.kind.dropFirst(cpLiveWorkingKindPrefix.count))
    } else if case .perform(let name, _)? = cpLiveFailedChoice(shown) {
        command = name
    } else {
        return content
    }
    guard content.keys.contains(where: { $0.command == command }) else { return content }
    return content.showing(step, until: until)
}
