import Foundation

// MARK: - QA-73 / F-97: the two mappings into the one card

public extension CpCardModel {
    /// The Live Activity's card: its content as drawn (`cpLiveDrawn`, so a step, a working or a
    /// failed step is in it), the account from its attributes, at `now`.
    static func live(_ c: CpLiveContent, account: String?, now: Date) -> CpCardModel {
        let elapsed = cpCardElapsed(c, now: now)
        var card = cpCardBase(c, surface: .liveActivity, account: account, elapsed: elapsed, now: now)
        card.keys = cpCardKeys(cpCardCommands(c, elapsed: elapsed), autoOn: c.autoOn,
                               snoozeNow: c.autoSnoozeFailed == true) { liveAction($0, content: c) }
        if let working = cpLiveWorkingLabel(c) {
            card.working = CpCardWorking(title: working, ring: c.stepUntil.map { cpConfirmLoadingRing(until: $0) })
            card.keys = []
        } else if let failed = cpLiveFailedButtons(c) {
            // No answer, or failed: told by the step's kind, never by its title.
            let unanswered = cpLiveStepChoice(c, prefix: cpLiveNoAnswerKindPrefix) != nil
            let retry = failed.buttons.first { $0.isChoice }
            let step: CpConfirmStep? = { if case .choose(let s)? = retry?.answer { return s }; return nil }()
            card.caption = CpCardCaption(text: unanswered ? cpCardNoAnswerCaption : step.map(cpCardFailedCaption) ?? failed.title,
                                         warn: true)
            card.keys = cpCardStepKeys(failed.buttons, autoOn: c.autoOn) { button in
                button.isChoice ? .liveAnswer(token: failed.token, answer: button.answer) : .liveCancel(token: failed.token)
            }.map { spokenWithLength($0, repeats: step) }
            card.body.note = nil
        } else if let step = c.pendingStep, let buttons = cpLiveStepButtons(c),
                  let kind = CpConfirmKind(rawValue: cpLiveStepKind(step)) {
            let early = cpLiveStepCaption(c) != nil
            card.caption = CpCardCaption(text: early ? cpConfirmTapAgainTitle : cpCardStepCaption(kind, autoOn: c.autoOn),
                                         warn: early)
            card.keys = cpCardStepKeys(buttons.buttons, autoOn: c.autoOn) { button in
                button.isChoice ? .liveAnswer(token: buttons.token, answer: button.answer) : .liveCancel(token: buttons.token)
            }
            card.body.note = nil   // the question takes the speed line's row
        }
        return card
    }

    /// The widget's card: the content its state makes (`cpLiveContent`, the same structure and the
    /// same rules as the Live Activity's: its keys, what ran out, brain 0.3.40's fields), with the
    /// snapshot's own facts over it: the keys' routes, the running command, the account, the
    /// "Checked" time, its status line and an open step. `sessionKw`: the session's power the brain
    /// read itself, when ChargePoint's reading has none (as the brain's own push, F-98b);
    /// `autoSnoozeFailed`: the phone's store says Auto's snooze of this hold failed
    /// (`cpAutoSnoozeFailed`, F-99a), so Snooze now leads as on the Live Activity.
    /// Nil when the state is not one the card shows (signed out, idle, no site): `CpBeaconView` then.
    /// `signInLapsed`: the brain says the sign-in lapsed with no good reading since (F-98b), as its
    /// Live Activity push says it.
    static func widget(_ snap: CpSnapshot, state: CpState?, sessionKw: Double?, autoSnoozeFailed: Bool,
                       signInLapsed: Bool = false, confirm: CpPendingConfirm? = nil,
                       confirmPhase: CpConfirmSendPhase? = nil, keyOrigin: String,
                       brainMode: Bool, now: Date) -> CpCardModel? {
        // A notice or a setup card (by its sentence's presence) is drawn as itself, never as the
        // run card of a state it kept (#278 review: Home Assistant signed out while in line).
        guard snap.setupSentence == nil, let state,
              let c = cpLiveContent(state, offerExcluded: snap.offerExcluded == true, portNote: snap.portNote,
                                    sessionKw: sessionKw, signInLapsed: signInLapsed,
                                    autoSnoozeFailed: autoSnoozeFailed, now: now) else { return nil }
        let elapsed = cpCardElapsed(c, now: now)
        var card = cpCardBase(c, surface: .widget, account: snap.accountName, elapsed: elapsed, now: now)
        card.checked = snap.checkedAt.isEmpty ? nil : snap.checkedAt
        card.keys = cpCardKeys(cpCardCommands(c, elapsed: elapsed), autoOn: c.autoOn,
                               snoozeNow: c.autoSnoozeFailed == true) {
            .widgetRoute(widgetRoute($0, snap: snap, origin: keyOrigin, brainMode: brainMode), origin: keyOrigin)
        }
        if snap.working, let line = snap.statusLine {
            // A command on the card ("Accepting…"): its key alone, never twice, never in the header.
            card.working = CpCardWorking(title: line, ring: nil)
            card.keys = []
        } else if snap.statusLine == cpCardNoAnswerCaption || snap.sub == cpCardNoAnswerCaption {
            // Nobody knows how the last command ended (QA-416): said on a card without a clock too, whose
            // line is `sub`, and over an excluded offer's keys.
            card.caption = CpCardCaption(text: cpCardNoAnswerCaption, warn: true)
        } else if let line = snap.statusLine, snap.offerExcluded != true {
            // (An excluded offer's line is the body's warning, `cpCardBase`; the brain sends it only
            // with `offerExcluded`, brain 0.3.7.)
            card.caption = CpCardCaption(text: line, warn: true)
        }
        if let confirm { card.applyWidgetStep(confirm, phase: confirmPhase, autoOn: c.autoOn, brainMode: brainMode) }
        // The header's states, as `CpBeaconView`'s header has them: "Checking" while the card's own
        // command (or its step's choice) runs; the dot when the last check failed on a set-up card.
        // A confirmed choice's result being read is not the card's own command: its ↻ stays a key to use (QA-466).
        card.freshness = CpCardFreshness(checking: card.working != nil && !(confirm != nil && confirmPhase == .finding),
                                         checkFailed: snap.stale && snap.setupSentence == nil)
        return card
    }

    /// The widget's card for one timeline entry: its snapshot, the stage the entry carries (read
    /// when the entry was made, never while it draws), its open step and that step's phase, at the
    /// entry's date. Nil without a stage, or for a state the card doesn't show: `CpBeaconView` then.
    static func widget(_ snap: CpSnapshot, stage: CpWidgetCardStage?, confirm: CpPendingConfirm? = nil,
                       confirmPhase: CpConfirmSendPhase? = nil, now: Date) -> CpCardModel? {
        guard let stage else { return nil }
        return widget(snap, state: stage.state, sessionKw: stage.sessionKw, autoSnoozeFailed: stage.autoSnoozeFailed,
                      signInLapsed: stage.signInLapsed, confirm: confirm, confirmPhase: confirmPhase,
                      keyOrigin: stage.keyOrigin, brainMode: stage.brainMode, now: now)
    }

    /// One confirm pattern: the widget's open step asks in the key row of the card it covers.
    private mutating func applyWidgetStep(_ step: CpPendingConfirm, phase: CpConfirmSendPhase?, autoOn: Bool,
                                          brainMode: Bool) {
        let buttons = cpPendingConfirmButtons(step.content)
        let action = { (button: CpPendingConfirmButton) -> CpCardKeyAction in
            button.isChoice ? .widgetAnswer(token: step.token, answer: button.answer, brain: brainMode)
                            : .widgetCancel(token: step.token)
        }
        // The question takes the speed line's row; working changes nothing but the key row.
        if phase != .loading, phase != .finding { body.note = nil }
        switch phase {
        case .loading?:
            let title = step.sentStep.map(cpConfirmWorkingLabel) ?? "Working…"
            working = CpCardWorking(title: title, ring: step.sending.map(cpConfirmLoadingRing))
            keys = []
            caption = nil
        case .finding?:
            // ChargePoint said yes and the brain reads what it left (QA-466): the working key says what went through, and
            // nothing is asked or offered until the next state replaces it.
            let ends = step.sending.flatMap(cpConfirmFindingEnds)
            working = CpCardWorking(title: step.sentStep.map(cpConfirmDoneTitle) ?? "Working…",
                                    ring: ends.map { $0.addingTimeInterval(-cpConfirmFindingFor)...$0 })
            keys = []
            caption = nil
        case .done?:
            // That read brought nothing in its time, and the widget hasn't been drawn afresh since: what went through stays, and
            // the key is a fresh check. The card is still the one from before the command, so none of its keys; VoiceOver says so.
            caption = step.sentStep.map(cpConfirmDoneTitle).map {
                CpCardCaption(text: $0, tone: .result, spoken: "\($0). The card isn't updated yet.")
            }
            keys = cpCardKeys([cpCheckAgainCommand], autoOn: autoOn) { _ in .widgetRoute(.checkAgain, origin: step.origin) }
        case .failed(let why)?:
            caption = CpCardCaption(text: step.sentStep.map(cpCardFailedCaption) ?? why, warn: true)
            keys = settledKeys(step, .failed(why), autoOn: autoOn, action: action)
        case .noAnswer?:
            caption = CpCardCaption(text: cpCardNoAnswerCaption, warn: true)
            keys = settledKeys(step, .noAnswer, autoOn: autoOn, action: action)
        case nil:
            caption = cpPendingConfirmCaption(step).map { CpCardCaption(text: $0, warn: true) }
                ?? CpCardCaption(text: cpCardStepCaption(step.kind, autoOn: autoOn), warn: false)
            keys = cpCardStepKeys(buttons, autoOn: autoOn, action: action)
        case .joinedWithoutAuto?:
            // Join + Auto never covers a run card; keep the step's own words.
            caption = CpCardCaption(text: step.content.title, warn: false)
            keys = cpCardStepKeys(buttons, autoOn: autoOn, action: action)
        }
    }
}

/// A step's keys once its choice failed or got no answer. Only the choice that was sent is taken again
/// (`cpPendingConfirmAnswer`), so Snooze draws one "Try again" in place of its three lengths, as the Live Activity does
/// (QA-464); the length it repeats is no longer on the key, so VoiceOver says it. The other steps have one choice, which
/// keeps its own word.
private func settledKeys(_ step: CpPendingConfirm, _ phase: CpConfirmSendPhase, autoOn: Bool,
                         action: (CpPendingConfirmButton) -> CpCardKeyAction) -> [CpCardKey] {
    guard step.kind == .snooze else { return cpCardStepKeys(cpPendingConfirmButtons(step.content), autoOn: autoOn, action: action) }
    return cpCardStepKeys(cpPendingConfirmSendingButtons(step, phase: phase), autoOn: autoOn, action: action)
        .map { spokenWithLength($0, repeats: step.sentStep) }
}

/// "Try again" after a Snooze, on either surface: VoiceOver also says the length it repeats. Every other key as it is.
private func spokenWithLength(_ key: CpCardKey, repeats step: CpConfirmStep?) -> CpCardKey {
    guard case .perform("snooze", let minutes?)? = step else { return key }
    switch key.action {
    case .widgetAnswer, .liveAnswer:
        return CpCardKey(title: key.title, command: key.command, style: key.style, action: key.action,
                         spoken: "\(key.title), snooze \(minutes) minutes")
    default: return key
    }
}

/// A widget key's route: Sign in to the phone's sign-in (Hearth Brain's page in brain mode), every
/// other one as `CpBeaconView` routes it (`cpKeyRoute`).
private func widgetRoute(_ command: String, snap: CpSnapshot, origin: String, brainMode: Bool) -> CpKeyRoute {
    command == cpCardSignInCommand ? (brainMode ? .brainPage : .signIn) : cpKeyRoute(command, in: snap, origin: origin)
}

/// A Live Activity key, never one that opens Hearth (QA-109, F-103): Accept, Snooze, Leave, Rejoin,
/// Stop and I'm done ask in the row (`liveAsk`, F-85); Keep charging is sent at once (F-105 Q6);
/// Open app opens ChargePoint; Check again checks now; Sign in opens the Hearth Brain page (Q9).
/// With no origin (dropped past the payload's budget) every other key is inert (Q11).
private func liveAction(_ command: String, content: CpLiveContent) -> CpCardKeyAction {
    if command == "open" { return .openApp }
    if command == cpCheckAgainCommand { return .check }
    if command == cpCardSignInCommand { return .brainPage }
    guard !content.origin.isEmpty else { return .inert }
    if command == "still" { return .liveCommand(command, origin: content.origin) }
    guard let kind = cpLiveAskedKinds[command] else { return .inert }
    return .liveAsk(kind, origin: content.origin)
}

/// The Live Activity keys that ask in its row, by command.
private let cpLiveAskedKinds: [String: CpConfirmKind] = [
    "accept": .accept, "snooze": .snooze, "leave": .leave, "unsnooze": .unsnooze, "stop": .stop, "done": .done,
]

/// The island's keys (F-101): the card's own, words and routes alike, from the one key rule
/// (`cpCardCommands`, `liveAction`), never the content's `keys`; a running command's word instead.
public func cpLiveIslandKeys(_ c: CpLiveContent, now: Date) -> (working: String?, keys: [CpCardKey]) {
    let card = CpCardModel.live(c, account: nil, now: now)
    return (card.working?.title, card.keys)
}
