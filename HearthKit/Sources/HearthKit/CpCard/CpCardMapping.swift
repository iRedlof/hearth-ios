import Foundation

// MARK: - QA-73 / F-97: the two mappings into the one card

public extension CpCardModel {
    /// The Live Activity's card: its content as drawn (`cpLiveDrawn`, so a step, a working or a
    /// failed step is in it), the account from its attributes, at `now`.
    static func live(_ c: CpLiveContent, account: String?, now: Date, stale: Bool = false) -> CpCardModel {
        let elapsed = stale || (c.deadline.map { $0 <= now } ?? false) ? cpCardElapsed(c, now: now) : nil
        var card = cpCardBase(c, surface: .liveActivity, account: account, elapsed: elapsed, now: now)
        card.keys = cpCardCommands(c, elapsed: elapsed).map { command in
            CpCardKey(title: cpCardKeyTitle(command, autoOn: c.autoOn), command: command,
                      style: .orange,
                      action: liveAction(command, content: c))
        }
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
            }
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

    /// The widget's card: the content its state makes (the same structure the Live Activity has),
    /// overlaid with the snapshot's own facts: its keys and their routes, the running command, the
    /// account, the "Checked" time, the speed line, what ran out, and an open step. The floors and
    /// the session's numbers come with the content (`cpLiveContent`, brain 0.3.40's fields).
    /// Nil when the state is not one the card shows (signed out, idle, no site): `CpBeaconView` then.
    static func widget(_ snap: CpSnapshot, state: CpState?, confirm: CpPendingConfirm? = nil,
                       confirmPhase: CpConfirmSendPhase? = nil, elapsed: CpElapsedKind? = nil,
                       keyOrigin: String, brainMode: Bool, now: Date) -> CpCardModel? {
        guard let state, snap.setupSentence == nil,
              var c = cpLiveContent(state, offerExcluded: snap.offerExcluded == true, portNote: snap.portNote) else { return nil }
        c.site = snap.site.isEmpty ? c.site : snap.site
        c.autoOn = snap.autoOn
        var card = cpCardBase(c, surface: .widget, account: snap.accountName, elapsed: elapsed, now: now)
        card.checked = snap.checkedAt.isEmpty ? nil : snap.checkedAt
        let commands = snap.keys.isEmpty ? cpCardCommands(c, elapsed: elapsed) : snap.keys.map(\.command)
        card.keys = commands.map { command in
            CpCardKey(title: cpCardKeyTitle(command, autoOn: c.autoOn), command: command, style: .orange,
                      action: .widgetRoute(cpKeyRoute(command, in: snap, origin: keyOrigin), origin: keyOrigin))
        }
        if snap.working, let line = snap.statusLine {
            // A command on the card ("Accepting…"): its key alone, never twice, never in the header.
            card.working = CpCardWorking(title: line, ring: nil)
            card.keys = []
        } else if let line = snap.statusLine, snap.offerExcluded != true {
            // (An excluded offer's line is the body's warning, `cpCardBase`; the brain sends it only
            // with `offerExcluded`, brain 0.3.7.)
            card.caption = CpCardCaption(text: line, warn: true)
        }
        if let confirm { card.applyWidgetStep(confirm, phase: confirmPhase, autoOn: c.autoOn, brainMode: brainMode) }
        return card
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
        if phase != .loading { body.note = nil }
        switch phase {
        case .loading?:
            let title = step.sentStep.map(cpConfirmWorkingLabel) ?? "Working…"
            working = CpCardWorking(title: title, ring: step.sending.map(cpConfirmLoadingRing))
            keys = []
            caption = nil
        case .failed(let why)?:
            caption = CpCardCaption(text: step.sentStep.map(cpCardFailedCaption) ?? why, warn: true)
            keys = cpCardStepKeys(buttons, autoOn: autoOn, action: action)
        case .noAnswer?:
            caption = CpCardCaption(text: cpCardNoAnswerCaption, warn: true)
            keys = cpCardStepKeys(buttons, autoOn: autoOn, action: action)
        case nil:
            caption = cpPendingConfirmCaption(step).map { CpCardCaption(text: $0, warn: true) }
                ?? CpCardCaption(text: cpCardStepCaption(step.kind, autoOn: autoOn), warn: false)
            keys = cpCardStepKeys(buttons, autoOn: autoOn, action: action)
        default:
            // Join + Auto's later phases never cover a run card; keep the step's own words.
            caption = CpCardCaption(text: step.content.title, warn: false)
            keys = cpCardStepKeys(buttons, autoOn: autoOn, action: action)
        }
    }
}

/// A Live Activity key: Accept, Snooze, Leave, Rejoin and Stop ask in the row; Open app opens
/// ChargePoint; Keep charging and I'm done open Hearth's page (their Live Activity step is F-85's).
private func liveAction(_ command: String, content: CpLiveContent) -> CpCardKeyAction {
    if command == "open" { return .openApp }
    guard !content.origin.isEmpty else { return .inert }
    switch command {
    case "accept": return .liveAsk(.accept, origin: content.origin)
    case "snooze": return .liveAsk(.snooze, origin: content.origin)
    case "leave": return .liveAsk(.leave, origin: content.origin)
    default: return .openHearth
    }
}
