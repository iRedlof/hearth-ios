#if DEBUG
import Foundation
import HearthKit

/// One stage, ready to draw on main: its input, the Live Activity content and the Home Screen card.
/// The Live Activity content is built the way the app and Hearth Brain build it: the state through
/// HearthCore's `cpLiveContent` (with the brain's excluded flag and speed line), then the step
/// functions its keys use (`cpLiveStepContent`, `cpLiveEarlyTapContent`, `cpLiveWorkingContent`,
/// `cpLiveFailedContent`) and the widget's `cpLiveDrawn`.
struct CpCardStage {
    let input: CpCardStageInput
    let content: CpLiveContent
    let card: CpSnapshot
    /// The widget's own confirm step for the same tap made on the widget (`CpPendingConfirm`,
    /// drawn by `CpConfirmStepView` in place of the card), and its send phase; nil: the card.
    var confirm: (step: CpPendingConfirm, phase: CpConfirmSendPhase?)? = nil

    var id: String { input.id }
    var title: String { input.title }
    var caption: String { input.caption }

    /// The Lock Screen Live Activity's card for this stage.
    func liveCard(now: Date) -> CpCardModel {
        CpCardModel.live(content, account: CpCardStageCatalog.account, now: now)
    }

    /// The stage the widget's timeline entry carries for it (QA-73 PR 5): its state, no brain facts.
    var widgetStage: CpWidgetCardStage {
        CpWidgetCardStage(state: input.state, sessionKw: nil, autoSnoozeFailed: false, signInLapsed: false,
                          keyOrigin: "", brainMode: true)
    }

    /// The medium widget's body for this stage, as its timeline entry draws it (`CpWidgetEntryBody`).
    func widgetBody(now: Date) -> CpWidgetEntryBody {
        CpWidgetEntryBody(snap: card, stage: widgetStage, confirm: confirm?.step, confirmPhase: confirm?.phase, date: now)
    }

    /// The medium widget's card for this stage (its snapshot, stage and open step); nil when the
    /// widget still draws it with `CpBeaconView` (idle, sign-in, setup) until PR 6.
    func widgetCard(now: Date) -> CpCardModel? { widgetBody(now: now).card }
}

enum CpCardStageCatalog {
    static let account = CpCardStageInputs.account
    static let origin = "render-fixture"
    private static let token = "render-token"
    private static let acceptWire = "perform:accept"
    private static let keepWire = "perform:still"

    static func stages(now: Date) -> [CpCardStage] {
        CpCardStageInputs.all(now: now).map {
            let card = CpCardStageInputs.homeCard($0, now: now)
            return CpCardStage(input: $0, content: live($0, now: now), card: card, confirm: widgetConfirm($0, card: card, now: now))
        }
    }

    /// The owner's question (2026-12-19): the in-line stages with 1, 3, 4, 5 and 6 parking levels,
    /// realistic counts (the real garage has P2–P6). Ids: `<stage>-<n>levels`.
    static let levelCounts = [1, 3, 4, 5, 6]
    static let levelSet = [CpFloor(level: "P1", free: 3, total: 12), CpFloor(level: "P2", free: 12, total: 14),
                           CpFloor(level: "P3", free: 17, total: 18), CpFloor(level: "P4", free: 15, total: 22),
                           CpFloor(level: "P5", free: 22, total: 22), CpFloor(level: "P6", free: 10, total: 10)]

    static func levels(_ n: Int) -> [CpFloor] {
        switch n {
        case 1: [levelSet[1]]
        case 6: levelSet
        default: Array(levelSet[1...n])
        }
    }

    static func levelStages(now: Date) -> [CpCardStage] {
        CpCardStageInputs.all(now: now).prefix(3).flatMap { input in
            levelCounts.map { n in
                var s = input.state
                s.floors = levels(n)
                let variant = CpCardStageInput(id: "\(input.id)-\(n)levels", title: input.title, caption: input.caption, state: s)
                let card = CpCardStageInputs.homeCard(variant, now: now)
                return CpCardStage(input: variant, content: live(variant, now: now), card: card)
            }
        }
    }

    /// Audit-only stages (F-100), not in the approved set: long level names and three-digit counts
    /// (the columns are measured), the in-line card with its Leave ask open (the tightest in-line
    /// layout: on the smallest widget at the largest text no level row fits, so none is drawn), and
    /// the offer with its last check failed (the widget header's dot, QA-73 PR 5).
    static func extraStages(now: Date) -> [CpCardStage] {
        let inputs = CpCardStageInputs.all(now: now)
        guard let inLine = inputs.first(where: { $0.id == "02-in-line" }) else { return [] }
        var long = inLine.state
        long.floors = [CpFloor(level: "Roof", free: 45, total: 120), CpFloor(level: "L-B2", free: 3, total: 12),
                       CpFloor(level: "Level 10", free: 0, total: 8), CpFloor(level: "P1", free: 120, total: 120)]
        let longLevels = CpCardStageInput(id: "02-in-line-long-levels", title: inLine.title, caption: inLine.caption, state: long)
        var leave = CpCardStageInput(id: "02-in-line-leave-asks", title: inLine.title, caption: inLine.caption,
                                     state: inLine.state)
        leave.liveStep = .ask("leave")
        var leaveSix = CpCardStageInput(id: "02-in-line-6levels-leave-asks", title: inLine.title, caption: inLine.caption,
                                        state: { var s = inLine.state; s.floors = levels(6); return s }())
        leaveSix.liveStep = .ask("leave")
        // QA-73 PR 5: the widget header's failed-check dot (kept data), on the offer's header.
        var failedCheck: [CpCardStageInput] = []
        if let offer = inputs.first(where: { $0.id == "04-offer" }) {
            var input = CpCardStageInput(id: "04-offer-check-failed", title: offer.title, caption: offer.caption,
                                         state: offer.state)
            input.checkFailed = true
            failedCheck.append(input)
        }
        return ([longLevels, leave, leaveSix] + failedCheck).map {
            let card = CpCardStageInputs.homeCard($0, now: now)
            return CpCardStage(input: $0, content: live($0, now: now), card: card, confirm: widgetConfirm($0, card: card, now: now))
        } + outcomeStages(inputs, now: now) + keepStages(inputs, now: now)
    }

    /// The phone's own command outcomes (QA-41, QA-68) on the run card, as `displaySnapshot` words
    /// them: each with its short form, over the stage it can land on, the longest of each included.
    static let outcomes: [(id: String, on: String, line: String, short: String)] = [
        ("joined-without-auto", "03-in-line-auto-off", CpFeedback.joinedWithoutAuto.message, CpFeedback.joinedWithoutAuto.short),
        ("leave-not-sent", "03-in-line-auto-off", cpNotSentLine("leave"), CpFeedback.notSent.short),
        ("no-response", "03-in-line-auto-off", CpFeedback.noResponse.message, CpFeedback.noResponse.short),
        ("done-not-sent", "21-not-charging", cpNotSentLine("done"), CpFeedback.notSent.short),
        ("details-changed", "05-offer-auto-off", CpFeedback.detailsChanged.message, CpFeedback.detailsChanged.short),
        ("offer-changed", "05-offer-auto-off", CpFeedback.offerChanged.message, CpFeedback.offerChanged.short),
        ("session-changed", "21-not-charging", CpFeedback.sessionChanged.message, CpFeedback.sessionChanged.short),
        ("unavailable", "03-in-line-auto-off", CpFeedback.unavailable.message, CpFeedback.unavailable.short),
    ]

    private static func outcomeStages(_ inputs: [CpCardStageInput], now: Date) -> [CpCardStage] {
        outcomes.compactMap { outcome in
            guard let base = inputs.first(where: { $0.id == outcome.on }) else { return nil }
            let input = CpCardStageInput(id: "outcome-\(outcome.id)", title: base.title, caption: base.caption, state: base.state)
            var card = CpCardStageInputs.homeCard(input, now: now)
            card.statusLine = outcome.line
            card.statusLineShort = outcome.short
            return CpCardStage(input: input, content: live(input, now: now), card: card)
        }
    }

    /// How Keep charging ended on the Live Activity (QA-182).
    private static func keepStages(_ inputs: [CpCardStageInput], now: Date) -> [CpCardStage] {
        guard let base = inputs.first(where: { $0.id == "21-not-charging" }) else { return [] }
        let ends: [(String, CpCardStageInput.LiveStep)] = [("not-sent", .keepNotSent), ("refused", .keepRefused), ("no-answer", .keepNoAnswer)]
        return ends.map { id, step in
            var input = CpCardStageInput(id: "outcome-keep-\(id)", title: base.title, caption: base.caption, state: base.state)
            input.liveStep = step
            return CpCardStage(input: input, content: live(input, now: now), card: CpCardStageInputs.homeCard(input, now: now))
        }
    }

    private static func live(_ input: CpCardStageInput, now: Date) -> CpLiveContent {
        guard let base = cpLiveContent(input.state, origin: origin, checkedAt: now.addingTimeInterval(-CpCardStageInputs.readAge),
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
        case .keepNotSent: return base.showing(cpLiveFailedStep(answer: keepWire, token: token, notSent: true), until: until)
        case .keepRefused: return base.showing(cpLiveFailedStep(answer: keepWire, token: token), until: until)
        case .keepNoAnswer: return cpLiveDrawn(base.showing(cpLiveWorkingStep(answer: keepWire, token: token), until: until), stale: true)
        }
    }

    /// The step a widget key opens (`CpPendingConfirmStore.open`: `cpOpenPendingConfirm` with the
    /// card's `confirmContext`), opened 3 s before the drawing, then as each stage has it: an early
    /// tap (`earlyTapAt`), the choice sent (`sending`) and its phase.
    private static func widgetConfirm(_ input: CpCardStageInput, card: CpSnapshot,
                                      now: Date) -> (step: CpPendingConfirm, phase: CpConfirmSendPhase?)? {
        let kind: CpConfirmKind
        switch input.liveStep {
        case .none, .keepNotSent, .keepRefused, .keepNoAnswer: return nil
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
        case .none, .ask, .keepNotSent, .keepRefused, .keepNoAnswer: return (record, nil)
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
