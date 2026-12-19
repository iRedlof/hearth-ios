#if DEBUG
import Foundation
import HearthKit

/// One stage, ready to draw on main: its input, the Live Activity content and the Home Screen card.
/// The Live Activity content is built the way the app and Hearth Brain build it: the state through
/// HearthCore's `cpLiveContent` (with the brain's excluded flag and speed line), then the step
/// functions its keys use (`cpLiveStepContent`, `cpLiveEarlyTapContent`, `cpLiveWorkingContent`,
/// `cpLiveFailedContent`) and the widget's `cpLiveDrawn`.
struct LAStage {
    let input: LAStageInput
    let content: CpLiveContent
    let card: CpSnapshot
    /// The widget's own confirm step for the same tap made on the widget (`CpPendingConfirm`,
    /// drawn by `CpConfirmStepView` in place of the card), and its send phase; nil: the card.
    var confirm: (step: CpPendingConfirm, phase: CpConfirmSendPhase?)? = nil

    var id: String { input.id }
    var title: String { input.title }
    var caption: String { input.caption }
}

enum LAStageCatalog {
    static let account = LAStageInputs.account
    static let origin = "render-fixture"
    private static let token = "render-token"
    private static let acceptWire = "perform:accept"

    static func stages(now: Date) -> [LAStage] {
        LAStageInputs.all(now: now).map {
            let card = LAStageInputs.homeCard($0, now: now)
            return LAStage(input: $0, content: live($0, now: now), card: card, confirm: widgetConfirm($0, card: card, now: now))
        }
    }

    private static func live(_ input: LAStageInput, now: Date) -> CpLiveContent {
        guard let base = cpLiveContent(input.state, origin: origin, checkedAt: now.addingTimeInterval(-LAStageInputs.readAge),
                                       offerExcluded: input.excluded, portNote: input.portNote) else {
            fatalError("\(input.id): this state shows no Live Activity")
        }
        let until = now.addingTimeInterval(20)
        switch input.liveStep {
        case .none: return base
        case .ask(let kind): return step(kind, on: base, until: until)
        case .tapAgain: return cpLiveEarlyTapContent(shown: step("accept", on: base, until: until), token: token) ?? base
        case .working: return working(base, until: until)
        case .failed:
            return cpLiveFailedContent(shown: working(base, until: until), answer: acceptWire, token: token, until: until) ?? base
        case .noAnswer: return cpLiveDrawn(working(base, until: until), stale: true)
        }
    }

    /// The step a widget key opens (`CpPendingConfirmStore.open`: `cpOpenPendingConfirm` with the
    /// card's `confirmContext`), opened 3 s before the drawing, then as each stage has it: an early
    /// tap (`earlyTapAt`), the choice sent (`sending`) and its phase.
    private static func widgetConfirm(_ input: LAStageInput, card: CpSnapshot,
                                      now: Date) -> (step: CpPendingConfirm, phase: CpConfirmSendPhase?)? {
        let kind: CpConfirmKind
        switch input.liveStep {
        case .none: return nil
        case .ask(let name): kind = CpConfirmKind(rawValue: name) ?? .accept
        case .tapAgain, .working, .failed, .noAnswer: kind = .accept
        }
        guard let request = CpConfirmRequest(kind: kind, origin: origin, autoMode: nil) else { return nil }
        let s = input.state
        let context = CpConfirmContext(site: s.location?.title ?? card.site, address: "", chargers: 43,
                                       snoozesLeft: s.snoozesLeft, autoArmed: s.autoOn, charger: card.goTo,
                                       siteChargers: 43)
        var record = cpOpenPendingConfirm(request, surface: .widget, context: context, token: token,
                                          now: now.addingTimeInterval(-3))
        guard let choice = record.content.choices.first?.step else { return (record, nil) }
        switch input.liveStep {
        case .none, .ask: return (record, nil)
        case .tapAgain:
            record.earlyTapAt = now.addingTimeInterval(-0.3)
            return (record, nil)
        case .working:
            return (record.sending(choice, runId: "render-run", requestIds: ["render-request"], now: now.addingTimeInterval(-1)), .loading)
        case .failed:
            return (record.sending(choice, runId: "render-run", requestIds: ["render-request"], now: now.addingTimeInterval(-2)),
                    .failed(CpBrainCommandText.notDone))
        case .noAnswer:
            return (record.sending(choice, runId: "render-run", requestIds: ["render-request"], now: now.addingTimeInterval(-2)),
                    .noAnswer)
        }
    }

    private static func step(_ kind: String, on content: CpLiveContent, until: Date) -> CpLiveContent {
        cpLiveStepContent(shown: content, stored: nil, step: CpLiveStep(kind: kind, token: token), origin: origin, until: until)
    }

    private static func working(_ content: CpLiveContent, until: Date) -> CpLiveContent {
        guard let working = cpLiveWorkingContent(shown: content, stored: nil, answer: acceptWire, origin: origin,
                                                 token: token, until: until) else { fatalError("no working step") }
        return working
    }
}
#endif
