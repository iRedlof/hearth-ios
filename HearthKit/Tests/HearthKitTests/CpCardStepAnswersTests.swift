import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// QA-464: after a failed or unanswered Snooze the widget's card drew all three lengths again, but only the one that was
/// sent is taken again (`cpPendingConfirmAnswer`): the other two looked like keys and did nothing. Every key a step draws
/// has to be one its rule takes.
@Suite("ChargePoint card: every key a step draws is taken")
struct CpCardStepAnswersTests {
    private static let now = CpCardModelTests.now, origin = "o", token = "t"
    private static let firstId = "1a2b3c4d-0000-4000-8000-0000000000a1", nextId = "1a2b3c4d-0000-4000-8000-0000000000a2"
    private static let snoozes = CP_SNOOZE_CHOICE_MINUTES.map { CpConfirmStep.perform("snooze", snoozeMinutes: $0) }

    /// How a step's choice went, each made the way the app makes it: the run's own end, or the deadline passing.
    enum End: CaseIterable, Sendable {
        case failed, noAnswer, unconfirmed

        var send: CpConfirmSendEnd {
            switch self {
            case .failed: .failed("ChargePoint refused it")
            case .noAnswer: .unsettled
            case .unconfirmed: .failed(CP_ACTION_UNCERTAIN)
            }
        }
        /// Seconds after the first tap: past the deadline only for the choice nothing ever settled.
        var seenAfter: TimeInterval { self == .noAnswer ? 80 : 20 }
    }

    /// The steps the widget's card asks, each over the state whose card has its key.
    private static let kinds: [(kind: CpConfirmKind, status: String)] = [
        (.accept, "ACCEPT_PENDING"), (.snooze, "ACCEPT_PENDING"), (.snooze, "PENDING_PLUG_IN"), (.leave, "WAITING"),
        (.unsnooze, "PASS"), (.stop, "CHARGING"), (.done, "CHARGING_FAULT")]

    private static func opened(_ kind: CpConfirmKind, mode: CpDesiredAutoAction? = nil) throws -> CpPendingConfirm {
        let request = try #require(CpConfirmRequest(kind: kind, origin: origin, autoMode: mode))
        return cpOpenPendingConfirm(request, surface: .widget, context: CpPendingConfirmTests.context, token: token, now: now)
    }

    /// The step after `choice` was tapped at 2 s and ended as `end`; `at`: when it is looked at.
    private static func ended(_ kind: CpConfirmKind, mode: CpDesiredAutoAction? = nil, _ choice: CpConfirmStep,
                              _ end: End) throws -> (book: MemoryBook, step: CpPendingConfirm, phase: CpConfirmSendPhase, at: Date) {
        let book = MemoryBook(), at = now.addingTimeInterval(end.seenAfter)
        book.records[.widget] = try opened(kind, mode: mode)
        let sent = book.book.answer(.widget, token: token, answer: .choose(choice), now: now.addingTimeInterval(2),
                                    shownOrigin: origin, runId: "run-1", requestIds: [firstId])
        #expect(sent == .send(choice, origin: origin))
        book.book.finish(.widget, token: token, runId: "run-1", end: end.send, now: now.addingTimeInterval(10))
        let step = try #require(book.book.shown(.widget, now: at, shownOrigin: origin))
        return (book, step, try #require(cpPendingConfirmPhase(step, feedback: nil, now: at)), at)
    }

    private static func card(_ status: String, _ step: CpPendingConfirm, _ phase: CpConfirmSendPhase?, at: Date) throws -> CpCardModel {
        let s = CpCardSurfaceParityTests.state(status, charging: status == "CHARGING" ? CpCardSurfaceParityTests.session : nil)
        let stage = CpWidgetCardStage(state: s, sessionKw: nil, autoSnoozeFailed: false, signInLapsed: false, keyOrigin: origin,
                                      brainMode: true)
        return try #require(CpCardModel.widget(CpCardWidgetEntryTests.snap(s), stage: stage, confirm: step, confirmPhase: phase, now: at),
                            "\(status) is not a card")
    }

    /// What a tap on `key` answers; nil: not a step's key.
    private static func answer(_ key: CpCardKey) -> CpConfirmAnswer? {
        switch key.action {
        case .widgetAnswer(token, let answer, _): answer
        case .widgetCancel(token): .cancel
        default: nil
        }
    }

    /// The rule's word for a tap: something is sent, or "Not yet" closes the step. Anything else is a key that does nothing.
    private static func taken(_ step: CpPendingConfirm, _ answer: CpConfirmAnswer?, at: Date) -> Bool {
        guard let answer else { return false }
        let outcome = cpPendingConfirmAnswer(step, surface: .widget, token: token, answer: answer, now: at, shownOrigin: origin)
        return answer == .cancel ? outcome == .cancelled : outcome.sends != nil || outcome.retries != nil
    }

    // MARK: Snooze

    @Test("After a failed or unanswered Snooze: Not yet and Try again, nothing else", arguments: End.allCases)
    func aSnoozeThatDidNotGoThrough(end: End) throws {
        for status in ["ACCEPT_PENDING", "PENDING_PLUG_IN"] {
            for choice in Self.snoozes {
                let (_, step, phase, at) = try Self.ended(.snooze, choice, end)
                let card = try Self.card(status, step, phase, at: at)
                #expect(card.keys.map(\.title) == ["Not yet", "Try again"], "\(status) \(choice)")
                #expect(card.keys.map(Self.answer) == [.cancel, .choose(choice)], "the length that was asked for, no other")
                #expect(card.keys.map(\.style) == [.plain, .orange])
                #expect(card.caption == CpCardCaption(text: end == .failed ? "Couldn't snooze · try again" : cpCardNoAnswerCaption, warn: true))
            }
        }
    }

    @Test("Try again on Snooze keeps the length; the same request after no answer, a new one after an end", arguments: End.allCases)
    func tryAgainOnSnooze(end: End) throws {
        for choice in Self.snoozes {
            let (book, step, phase, at) = try Self.ended(.snooze, choice, end)
            let key = try #require(try Self.card("ACCEPT_PENDING", step, phase, at: at).keys.last)
            let again = try #require(Self.answer(key))
            let outcome = book.book.answer(.widget, token: Self.token, answer: again, now: at, shownOrigin: Self.origin,
                                           runId: "run-2", requestIds: [Self.nextId])
            #expect(outcome == (end == .noAnswer ? .retry(choice, origin: Self.origin) : .send(choice, origin: Self.origin)))
            let sending = try #require(book.records[.widget]?.sending)
            #expect(sending.requestIds == [end == .noAnswer ? Self.firstId : Self.nextId] && sending.answer == again.wire)
            #expect(book.book.answer(.widget, token: Self.token, answer: again, now: at.addingTimeInterval(1), shownOrigin: Self.origin)
                    == .busy, "a second tap sends nothing more")
        }
    }

    @Test("VoiceOver says which snooze Try again repeats; every other key keeps its own words", arguments: End.allCases)
    func tryAgainIsSpokenWithItsLength(end: End) throws {
        for (minutes, choice) in zip(CP_SNOOZE_CHOICE_MINUTES, Self.snoozes) {
            let (_, step, phase, at) = try Self.ended(.snooze, choice, end)
            let keys = try Self.card("ACCEPT_PENDING", step, phase, at: at).keys
            #expect(keys.map(\.spoken) == [nil, "Try again, snooze \(minutes) minutes"])
        }
        let (_, step, phase, at) = try Self.ended(.accept, .perform("accept"), end)
        #expect(try Self.card("ACCEPT_PENDING", step, phase, at: at).keys.allSatisfy { $0.spoken == nil })
    }

    @Test("The Live Activity's Try again says the length too, Lock Screen and island", arguments: End.allCases)
    func theLiveActivitySaysTheLength(end: End) throws {
        func keys(_ choice: CpConfirmStep) throws -> [CpCardKey] {
            let shown = try #require(CpLiveIslandKeysTests.content(CpCardSurfaceParityTests.state("ACCEPT_PENDING")))
            let answer = CpConfirmAnswer.choose(choice).wire, until = Self.now.addingTimeInterval(20)
            let working = try #require(cpLiveWorkingContent(shown: shown, stored: nil, answer: answer, origin: "origin-x",
                                                            token: Self.token, until: until))
            let ended: CpLiveContent
            if case .failed(let line) = end.send {
                ended = try #require(cpLiveFailedContent(shown: working, answer: answer, token: Self.token, until: until, line: line))
            } else {
                ended = cpLiveDrawn(working, stale: true, now: Self.now.addingTimeInterval(25))
            }
            let card = CpCardModel.live(ended, account: nil, now: Self.now).keys
            #expect(cpLiveIslandKeys(ended, now: Self.now).keys == card)
            return card
        }
        for (minutes, choice) in zip(CP_SNOOZE_CHOICE_MINUTES, Self.snoozes) {
            let drawn = try keys(choice)
            #expect(Set(drawn.map(\.title)) == ["Try again", "Not yet"])
            #expect(drawn.first { $0.title == "Try again" }?.spoken == "Try again, snooze \(minutes) minutes")
            #expect(drawn.first { $0.title == "Not yet" }?.spoken == nil)
        }
        let accept = try keys(.perform("accept"))
        #expect(accept.count == 2 && accept.allSatisfy { $0.spoken == nil })
    }

    @Test("The first question still offers all three lengths")
    func theQuestionIsUnchanged() throws {
        let card = try Self.card("ACCEPT_PENDING", try Self.opened(.snooze), nil, at: Self.now.addingTimeInterval(2))
        #expect(card.keys.map(\.title) == ["Not yet", "10 min", "30 min", "60 min"])
    }

    // MARK: Every other step keeps its look

    @Test("The other steps' keys after a failure or no answer are as they were", arguments: End.allCases)
    func theOthersAreUnchanged(end: End) throws {
        let titles: [CpConfirmKind: String] = [.accept: "Accept now", .leave: "Leave", .unsnooze: "Rejoin", .stop: "Stop", .done: "I'm done"]
        for (kind, status) in Self.kinds where kind != .snooze {
            let choice = try #require(try Self.opened(kind).content.choices.first?.step)
            let (_, step, phase, at) = try Self.ended(kind, choice, end)
            let keys = try Self.card(status, step, phase, at: at).keys, title = try #require(titles[kind])
            let style: CpCardKeyStyle = [.leave, .stop, .done].contains(kind) ? .alert : .orange
            #expect(keys.map(\.title) == ["Not yet", title], "\(kind)")
            #expect(keys.last?.command == choice.wireCommand && keys.last?.style == style, "\(kind)")
        }
    }

    // MARK: Every step, every command

    @Test("No step of the card draws a key its rule refuses")
    func everyCardKeyIsTaken() throws {
        for (kind, status) in Self.kinds {
            let asking = try Self.opened(kind), at = Self.now.addingTimeInterval(2)
            let asked = try Self.card(status, asking, nil, at: at).keys
            #expect(asked.count == asking.content.choices.count + 1, "\(kind)")
            for key in asked { #expect(Self.taken(asking, Self.answer(key), at: at), "\(kind), asking: \(key.title)") }
            for choice in asking.content.choices.map(\.step) {
                let running = asking.sending(choice, runId: "r", requestIds: [Self.firstId], now: at)
                #expect(try Self.card(status, running, .loading, at: at.addingTimeInterval(1)).keys.isEmpty, "\(kind), running")
                for end in End.allCases {
                    let (_, step, phase, at) = try Self.ended(kind, choice, end)
                    let keys = try Self.card(status, step, phase, at: at).keys
                    #expect(keys.count > 1, "\(kind), \(end)")
                    for key in keys { #expect(Self.taken(step, Self.answer(key), at: at), "\(kind) \(choice), \(end): \(key.title)") }
                }
            }
        }
    }

    /// Join and Auto are asked on the Beacon card (`CpConfirmStepView`), which draws these buttons.
    @Test("Nor does a step of the Beacon card")
    func everyBeaconKeyIsTaken() throws {
        let steps: [(CpConfirmKind, CpDesiredAutoAction?)] = [(.join, nil), (.auto, .join), (.auto, .resume), (.auto, .pause)]
        for (kind, mode) in steps {
            let asking = try Self.opened(kind, mode: mode), at = Self.now.addingTimeInterval(2)
            for key in cpPendingConfirmButtons(asking.content) { #expect(Self.taken(asking, key.answer, at: at), "\(kind), asking: \(key.title)") }
            for choice in asking.content.choices.map(\.step) {
                for end in End.allCases {
                    let (_, step, phase, at) = try Self.ended(kind, mode: mode, choice, end)
                    for key in cpPendingConfirmSendingButtons(step, phase: phase) {
                        #expect(Self.taken(step, key.answer, at: at), "\(kind) \(choice), \(end): \(key.title)")
                    }
                }
            }
        }
    }

    // MARK: After ChargePoint said yes (QA-466)

    /// The step whose choice the brain confirmed at 5 s, over its card; `after`: seconds since then.
    private static func confirmed(_ kind: CpConfirmKind, _ status: String, _ choice: CpConfirmStep, after: TimeInterval)
        throws -> (step: CpPendingConfirm, phase: CpConfirmSendPhase, card: CpCardModel, at: Date) {
        let doneAt = now.addingTimeInterval(5), at = doneAt.addingTimeInterval(after)
        let step = try opened(kind).sending(choice, runId: "r", requestIds: [firstId], now: now.addingTimeInterval(2)).doneSending(at: doneAt)
        let phase = try #require(cpPendingConfirmPhase(step, feedback: nil, now: at, readingAfter: firstId))
        return (step, phase, try card(status, step, phase, at: at), at)
    }

    private static let confirmedWords: [CpConfirmKind: String] = [
        .accept: "Accepted", .snooze: "Snoozed", .leave: "Left the waitlist", .unsnooze: "Back in line", .stop: "Stopped", .done: "Done"]

    @Test("While the brain reads a confirmed choice's result: what went through, no question and no command key")
    func whileTheResultIsRead() throws {
        for (kind, status) in Self.kinds {
            for choice in try Self.opened(kind).content.choices.map(\.step) {
                for after in [0, 1, cpConfirmFindingFor - 1] {
                    let (step, phase, card, _) = try Self.confirmed(kind, status, choice, after: after)
                    #expect(phase == .finding)
                    #expect(card.keys.isEmpty && card.caption == nil, "\(kind): \(card.keys.map(\.title)), \(card.caption?.text ?? "")")
                    #expect(card.working?.title == (try #require(Self.confirmedWords[kind])))
                    #expect(card.working?.ring?.upperBound == step.sending.flatMap(cpConfirmFindingEnds))
                    #expect(card.freshness == .settled, "the refresh key is drawn as usable")
                }
            }
        }
    }

    @Test("Nothing came back in time: the confirmed word stays, calm, and the one key is Check again, never the question")
    func whenNothingCameBack() throws {
        for (kind, status) in Self.kinds {
            for choice in try Self.opened(kind).content.choices.map(\.step) {
                let (_, phase, card, _) = try Self.confirmed(kind, status, choice, after: cpConfirmFindingFor)
                #expect(phase == .done)
                let word = try #require(Self.confirmedWords[kind])
                #expect(card.caption?.text == word && card.caption?.tone == .result, "\(kind)")
                #expect(card.caption?.spoken == "\(word). The card isn't updated yet.", "what is beside it is from before the command")
                #expect(card.spoken.contains("\(word). The card isn't updated yet."))
                #expect(card.keys == [CpCardKey(title: "Check again", command: cpCheckAgainCommand, style: .orange,
                                                action: .widgetRoute(.checkAgain, origin: Self.origin))], "\(kind)")
                #expect(card.working == nil && card.freshness == .settled)
            }
        }
    }

    @Test("That Check again only reads: it can't send the command again, or any other")
    func checkAgainOnlyReads() throws {
        for (kind, status) in Self.kinds {
            for choice in try Self.opened(kind).content.choices.map(\.step) {
                let (step, phase, card, at) = try Self.confirmed(kind, status, choice, after: cpConfirmFindingFor)
                #expect(card.keys.count == 1 && card.keys.allSatisfy { $0.action == .widgetRoute(.checkAgain, origin: Self.origin) }, "\(kind)")
                #expect(phase == .done)
                // Even a tap on a key the card drew before sends nothing.
                for answer in [CpConfirmAnswer.choose(choice), .cancel] {
                    let outcome = cpPendingConfirmAnswer(step, surface: .widget, token: Self.token, answer: answer, now: at,
                                                         shownOrigin: Self.origin)
                    #expect(outcome.sends == nil && outcome.retries == nil, "\(kind): \(answer)")
                }
            }
        }
        // The key's own way: the refresh intent, whose only request to the brain is the plug counts (CpWidgetRefreshKeyTests).
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        func source(_ path: String) throws -> String { try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }
        #expect(try source("Shared/CpCard/CpCardView.swift").contains("case .checkAgain: Button(intent: CpWidgetRefreshIntent()) { label() }"))
        let intent = try source("Shared/CpWidgetRefreshIntent.swift")
        #expect(intent.contains("await CpBrainPlugRefresh.widgetRefreshKey()"))
        for sender in ["CpBrainCommands", "CpCardSource.send", "CpConfirmHandoff", "CpPendingConfirmStore"] {
            #expect(!intent.contains(sender), "\(sender)")
        }
    }

    @Test("The widget's plan: only a step that waited for the read stays to say it brought nothing")
    func whatTheTimelinePlans() throws {
        let (step, phase, _, at) = try Self.confirmed(.accept, "ACCEPT_PENDING", .perform("accept"), after: 1)
        let dates = cpConfirmSendRedrawDates(step, phase: phase, now: at)
        #expect(dates == [step.sending.flatMap(cpConfirmFindingEnds), step.expiresAt])
        #expect(!cpConfirmGivesWay(step, phase: .finding, at: dates[0], later: .done))
        #expect(cpConfirmGivesWay(step, phase: .finding, at: step.expiresAt, later: .done))
        // A reading showed what was asked while the step was still loading: the card, which has it, not a line of doubt.
        #expect(cpConfirmGivesWay(step, phase: .loading, at: dates[0], later: .done))
        #expect(!cpConfirmGivesWay(step, phase: .loading, at: dates[0], later: .noAnswer))
    }

    @Test("The confirmed word is never drawn before ChargePoint said yes")
    func noConfirmedWordTooEarly() throws {
        for (kind, status) in Self.kinds {
            let word = try #require(Self.confirmedWords[kind]), choice = try #require(try Self.opened(kind).content.choices.first?.step)
            let running = try Self.opened(kind).sending(choice, runId: "r", requestIds: [Self.firstId], now: Self.now.addingTimeInterval(2))
            // The brain names the request already, but no row says it is done.
            let at = Self.now.addingTimeInterval(4)
            let phase = try #require(cpPendingConfirmPhase(running, feedback: nil, now: at, readingAfter: Self.firstId))
            var cards = [try Self.card(status, running, phase, at: at)]
            for end in End.allCases {
                let (_, step, phase, at) = try Self.ended(kind, choice, end)
                cards.append(try Self.card(status, step, phase, at: at))
            }
            for card in cards { #expect(card.working?.title != word && card.caption?.text.contains(word) != true, "\(kind)") }
        }
    }
}

private extension CpConfirmStep {
    var wireCommand: String? { if case .perform(let name, _) = self { name } else { nil } }
}

private extension CpPendingConfirm {
    /// The run's own wait saw the brain's row done.
    func doneSending(at date: Date) -> CpPendingConfirm {
        var next = self
        next.sending = sending?.done(at: date)
        return next
    }
}
