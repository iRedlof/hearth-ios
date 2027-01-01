import Foundation
import Testing
@testable import HearthKit

/// Arm and Disarm on the Alarm card: the key's action ends once the command is on its way, the command goes out once at
/// most, and the card never says more than is known.
@Suite("The Alarm card's Arm and Disarm end their action at the send")
struct AlarmStepTests {
    typealias Home = AlarmStepHome

    // MARK: When the action returns

    @Test("It returns when the home answers, while the task still looks for the new state")
    func returnsAtAnswer() async throws {
        let looks = AlarmStepGate(), ended = AlarmStepGate()
        await alarmStepPerform(sleep: { _ in try await Task.sleep(for: .seconds(60)) }) { signals in
            signals.handedOver()
            signals.answered()
            await looks.wait()
            ended.open()
        }
        #expect(!ended.isOpen)
        looks.open()
        await ended.wait()
    }

    @Test("A home that doesn't answer: it returns when the wait after the hand-over is over, not before")
    func returnsAfterWait() async throws {
        let handOver = AlarmStepGate(), answerWait = AlarmStepGate(), returned = AlarmStepGate(), looks = AlarmStepGate()
        let waited = AlarmStepWaits()
        let action = Task {
            await alarmStepPerform(sleep: { waited.add($0); await answerWait.wait() }) { signals in
                await handOver.wait()
                signals.handedOver()
                await looks.wait()
            }
            returned.open()
        }
        try await Task.sleep(for: .milliseconds(50))
        #expect(!returned.isOpen)           // a slow panel or connection: nothing sent yet
        handOver.open()
        try await Task.sleep(for: .milliseconds(50))
        #expect(!returned.isOpen)
        answerWait.open()
        await returned.wait()
        #expect(waited.all == [.seconds(1)])
        looks.open()
        await action.value
    }

    @Test("It returns when the step ends without a send")
    func returnsWithoutSend() async {
        await alarmStepPerform { _ in }
    }

    @Test("One command goes out, first handed over, then answered, and one redraw follows", arguments: ["disarm", "armHome", "armAway"])
    func order(action: String) async throws {
        let home = Home(action == "disarm" ? "armed_home" : "disarmed")
        let step = try home.begin(action)
        #expect(try await home.run(step))
        #expect(home.sends.count == 1)
        #expect(home.events == ["handed over", "answered"])
        #expect(try home.record() == nil)
        #expect(home.redraws == 1)
    }

    // MARK: How it ends

    @Test("After the send nothing says Didn't unless the home refused or ten looks show another state", arguments: [
        AlarmStepHome.Fault.lookFails, .limitDuringLook, .limitDuringSend, .deliveryUnknown,
    ], ["disarm", "armAway"])
    func noAnswer(fault: AlarmStepHome.Fault, action: String) async throws {
        let home = Home(action == "disarm" ? "armed_home" : "disarmed", fault: fault)
        let step = try home.begin(action)
        #expect(try await home.run(step) == false)
        #expect(home.sends.count == 1)
        let card = try home.card()
        #expect(card.commandFeedback == alarmNoAnswer)
        #expect(card.alarmKeyTitle(for: action) == AlarmKeyText.checkAgain)
    }

    @Test("Accepted, and ten looks show neither the state asked for nor arming: Didn't, Try again",
          arguments: [("disarm", "armed_home", "armed_home"), ("armAway", "disarmed", "disarmed"), ("armAway", "disarmed", "armed_home")])
    func unconfirmed(action: String, before: String, after: String) async throws {
        let home = Home(before, fault: .stays(after))
        let step = try home.begin(action)
        #expect(try await home.run(step) == false)
        #expect(home.sends.count == 1 && home.looksAfterSend == 10)
        let card = try home.card()
        #expect(card.commandFeedback == alarmFailureWord(action))
        #expect(card.alarmKeyTitle(for: action) == AlarmKeyText.tryAgain)
    }

    @Test("The home's own refusal: Didn't, Try again", arguments: ["disarm", "armHome"])
    func refused(action: String) async throws {
        let home = Home(action == "disarm" ? "armed_home" : "disarmed", fault: .refused)
        #expect(try await home.run(try home.begin(action)) == false)
        #expect(home.sends.count == 1)
        #expect(try home.card().commandFeedback == alarmFailureWord(action))
    }

    @Test("Too late to send: wasn't sent, and nothing was", arguments: [
        AlarmStepHome.Fault.lateBeforeClaim, .lateAtRequest,
    ], ["disarm", "armHome"])
    func notSent(fault: AlarmStepHome.Fault, action: String) async throws {
        let home = Home(action == "disarm" ? "armed_home" : "disarmed", fault: fault)
        #expect(try await home.run(try home.begin(action)) == false)
        #expect(home.sends.isEmpty)
        #expect(!home.events.contains("handed over"))
        let card = try home.card()
        #expect(card.commandFeedback?.hasPrefix(alarmNotSentTitle(action)) == true)
        #expect(card.alarmKeyTitle(for: action) == AlarmKeyText.checkAgain)
    }

    @Test("Stopped before the request goes out: nothing was sent, Try again, and the next tap sends once", arguments: [
        AlarmStepHome.Fault.cancelledBeforeRequest, .limitBeforeClaim, .signInFails,
    ], ["disarm", "armHome"])
    func stoppedBefore(fault: AlarmStepHome.Fault, action: String) async throws {
        try await expectTryAgain(fault, action)
    }

    @Test("Home Assistant can't be reached for the sign-in, before the request: the same", arguments: ["disarm", "armHome"])
    func signInUnreachable(action: String) async throws {
        try await expectTryAgain(.signInUnreachable, action)
    }

    private func expectTryAgain(_ fault: AlarmStepHome.Fault, _ action: String) async throws {
        let home = Home(action == "disarm" ? "armed_home" : "disarmed", fault: fault)
        #expect(try await home.run(try home.begin(action)) == false)
        #expect(home.sends.isEmpty && !home.events.contains("handed over"))
        let card = try home.card()
        #expect(card.commandFeedback == alarmFailureWord(action))
        #expect(card.alarmKeyTitle(for: action) == AlarmKeyText.tryAgain)
        home.fault = .none
        #expect(try await home.run(try home.begin(action)))
        #expect(home.sends.count == 1)
    }

    @Test("The panel can't be read before the send: Didn't, and nothing was sent")
    func unreadable() async throws {
        let home = Home("armed_home", fault: .firstReadFails)
        #expect(try await home.run(try home.begin("disarm")) == false)
        #expect(home.sends.isEmpty)
        #expect(try home.card().commandFeedback == alarmFailureWord("disarm"))
    }

    @Test("iOS stops the task after the send: nothing is written, the record stays")
    func cancelledAfterSend() async throws {
        let home = Home("armed_home", fault: .cancelledDuringLooks)
        #expect(try await home.run(try home.begin("disarm")) == false)
        #expect(home.sends.count == 1)
        #expect(try home.record()?.pending == true)
    }

    @Test("Another home or alarm chosen meanwhile: the record goes, and nothing is sent to or said about the new one",
          arguments: [true, false])
    func otherAlarm(beforeSend: Bool) async throws {
        let home = Home("armed_home", fault: beforeSend ? .otherAlarmBeforeSend : .otherAlarmAfterSend)
        #expect(try await home.run(try home.begin("disarm")) == false)
        #expect(home.sends.count == (beforeSend ? 0 : 1))
        #expect(home.sends.allSatisfy { $0 == Home.panel })
        #expect(try home.record() == nil)
        #expect(try home.card().commandFeedback == nil)
    }

    @Test("An Arm that is never confirmed, refused or of unknown delivery is sent once, not again by itself", arguments: [
        AlarmStepHome.Fault.stays("disarmed"), .refused, .deliveryUnknown, .lookFails,
    ])
    func armOnce(fault: AlarmStepHome.Fault) async throws {
        let home = Home("disarmed", fault: fault)
        _ = try await home.run(try home.begin("armAway"))
        try await Task.sleep(for: .milliseconds(20))
        #expect(home.sends.count == 1)
    }

    @Test("The end can't be written: the record stays pending, and Arm still went out once")
    func endNotWritten() async throws {
        let home = Home("disarmed", fault: .storeFailsAtEnd)
        await #expect(throws: (any Error).self) { try await home.run(try home.begin("armAway")) }
        #expect(home.sends.count == 1)
        #expect(try home.record()?.pending == true)
    }

    // MARK: The notice an Arm owes

    @Test("The timed notice is with iOS before the Arm goes out; its end tells it once, takes it back, or leaves it", arguments: [
        (AlarmStepHome.Fault.none, [], 0), (.armingFor(600), [], 0),
        (.refused, ["Home alarm won't arm (Away)"], 0),
        (.lateBeforeClaim, ["Arm wasn't sent"], 0), (.lateAtRequest, ["Arm wasn't sent"], 0), (.signInFails, ["Arm wasn't sent"], 0),
        (.signInUnreachable, ["Arm wasn't sent"], 0),
        (.firstReadFails, ["Arm wasn't sent"], 0), (.cancelledBeforeRequest, ["Arm wasn't sent"], 0),
        (.stays("disarmed"), [], 1), (.deliveryUnknown, [], 1), (.lookFails, [], 1), (.unclearNo, [], 1),
        (.cancelledDuringLooks, [], 1), (.storeFailsAtEnd, [], 1),
    ] as [(AlarmStepHome.Fault, [String], Int)])
    func notice(fault: AlarmStepHome.Fault, told: [String], waits: Int) async throws {
        let home = Home("disarmed", fault: fault, tap: .now)
        let step = try home.begin("armAway", owesNotice: true)
        if fault == .storeFailsAtEnd {
            await #expect(throws: (any Error).self) { try await home.run(step) }
        } else { _ = try await home.run(step) }
        #expect(home.noticeWaitedAtSend == Array(repeating: true, count: home.sends.count))
        #expect(home.phone.titles == told)
        #expect(home.phone.waiting.count == waits)
    }

    @Test("A Disarm owes no notice, however it ends", arguments: [AlarmStepHome.Fault.none, .refused, .lateBeforeClaim, .lookFails])
    func disarmOwesNone(fault: AlarmStepHome.Fault) async throws {
        let home = Home("armed_home", fault: fault, tap: .now)
        _ = try await home.run(try home.begin("disarm", owesNotice: true))
        #expect(home.phone.silent)
    }

    @Test("Stopped after the send: the notice stays until the card's reading ends the command, and then goes")
    func noticeAfterStop() async throws {
        let home = Home("disarmed", fault: .cancelledDuringLooks, tap: .now)
        let step = try home.begin("armAway", owesNotice: true)
        _ = try await home.run(step)
        #expect(try home.settle(step, "disarmed", requestedAt: 6) == false)
        await home.notices.settle(home.store)
        #expect(home.phone.onlyWaits)
        #expect(try home.settle(step, "arming", requestedAt: 7))
        await home.notices.settle(home.store)
        #expect(home.phone.silent)
    }

    // MARK: Arming

    @Test("The first look that says arming ends the Arm: the card says Arming…, with Disarm and without a word about an answer")
    func arming() async throws {
        let home = Home("disarmed", fault: .armingFor(600))
        #expect(try await home.run(try home.begin("armAway")))
        #expect(home.looksAfterSend == 1 && home.sends.count == 1 && home.redraws == 1 && home.recordAtEnd == [nil])
        #expect(try home.record() == nil)
        let card = try home.card()
        #expect(card.stateWord == "Arming…" && card.actions == [.disarm] && !card.commandPending && card.commandFeedback == nil)
        #expect(alarmProgressTimeline(try home.store.snapshot(), now: home.date).reloadAt == home.date.addingTimeInterval(60))
    }

    @Test("Arming before the Arm was sent ends nothing")
    func armingBefore() async throws {
        let home = Home("arming")
        #expect(try await home.run(try home.begin("armAway")) == false)
        #expect(home.sends.isEmpty)
        #expect(try home.record()?.pending == false)
    }

    // MARK: The card's own readings

    @Test("With the task stopped a reading ends it only if it was asked for after the send and shows what was asked for")
    func settles() throws {
        for (state, at, ends) in [("disarmed", 1.0, false), ("disarmed", 6, true), ("armed_home", 6, false), ("arming", 41, false)] {
            let home = Home("armed_home"), step = try home.begin("disarm")
            try home.claim(step, at: 2)
            #expect(try home.settle(step, state, requestedAt: at) == ends, "\(state) at \(at)")
            #expect(try home.record()?.pending == (ends ? nil : true))
        }
        for (state, at, ends) in [("armed_away", 6.0, true), ("arming", 1, false), ("arming", 6, true), ("triggered", 26.9, false), ("triggered", 27, true), ("armed_home", 41, false)] {
            let home = Home("disarmed"), step = try home.begin("armAway")
            try home.claim(step, at: 2)
            #expect(try home.settle(step, state, requestedAt: at) == ends, "\(state) at \(at)")
        }
        let unsent = Home("armed_home"), step = try unsent.begin("disarm")
        #expect(try unsent.settle(step, "disarmed", requestedAt: 6) == false)
    }

    @Test("Nothing settled it by the limit: sent is no answer, never sent is Try again")
    func limit() throws {
        for sent in [true, false] {
            let home = Home("armed_home"), step = try home.begin("disarm")
            if sent { try home.claim(step, at: 2) }
            home.seconds = 90
            #expect(try home.store.expireAlarmOperation(now: home.date).alarmOperation?.pending == true)
            home.seconds = 90.1
            #expect(try home.store.expireAlarmOperation(now: home.date).alarmOperation?.pending == false)
            let card = try home.card()
            #expect(card.commandFeedback == (sent ? alarmNoAnswer : alarmFailureWord("disarm")))
            #expect(card.alarmKeyTitle(for: "disarm") == (sent ? AlarmKeyText.checkAgain : AlarmKeyText.tryAgain))
            #expect(try home.store.claimLockStepDispatch(expectedScope: Home.scope, operationID: step.operation.id, now: home.date) == .notCurrent)
        }
    }

    @Test("No answer goes with a later reading that shows what was asked for, and Disarm is a normal key the next time")
    func noAnswerClears() throws {
        let home = Home("armed_home"), step = try home.begin("disarm")
        try home.claim(step, at: 2)
        #expect(try home.store.finishAlarmStep(expectedScope: Home.scope, operationID: step.operation.id, end: .noAnswer) != nil)
        #expect(try home.settle(step, "disarmed", requestedAt: 1) == false)
        #expect(try home.settle(step, "armed_home", requestedAt: 100) == false)
        #expect(try home.card().alarmKeyTitle(for: "disarm") == AlarmKeyText.checkAgain)
        let old = try home.card()
        #expect(try home.settle(step, "disarmed", requestedAt: 200))
        #expect(try home.card().commandFeedback == nil)
        #expect(try home.store.beginAlarmOperation(expectedScope: Home.scope, expectedRevision: old.alarmRevision,
                                                   entityID: Home.panel, action: "disarm", now: home.date) == nil)
        try home.read("armed_home", at: 300)
        let card = try home.card()
        #expect(card.actions == [.disarm] && card.alarmKeyTitle(for: "disarm") == nil)
        let arm = Home("disarmed"), armStep = try arm.begin("armAway")
        try arm.claim(armStep, at: 2)
        _ = try arm.store.finishAlarmStep(expectedScope: Home.scope, operationID: armStep.operation.id, end: .noAnswer)
        #expect(try arm.settle(armStep, "arming", requestedAt: 3))
    }

    @Test("Didn't and wasn't sent stay when a later reading comes and nobody checked", arguments: [AlarmStepEnd.failed("x"), .notSent])
    func onlyNoAnswerClears(end: AlarmStepEnd) throws {
        let home = Home("armed_home"), step = try home.begin("disarm")
        try home.claim(step, at: 2)
        _ = try home.store.finishAlarmStep(expectedScope: Home.scope, operationID: step.operation.id, end: end)
        #expect(try home.settle(step, "disarmed", requestedAt: 100) == false)
        #expect(try home.record() != nil)
    }

    @Test("Arm keys that come when No answer goes take no tap for a while")
    func holdAfterNoAnswer() throws {
        let home = ArmHoldHome()
        home.set(ArmHoldHome.panel, "armed_home")
        try home.draw(at: -600)
        let id = try #require(try home.tap("disarm", at: -120)), scope = home.card.requestScope
        #expect(try home.store.claimLockStepDispatch(expectedScope: scope, operationID: id, now: ArmHoldHome.at(-119)) == .claimed)
        _ = try home.store.finishAlarmStep(expectedScope: scope, operationID: id, end: .noAnswer)
        try home.draw(at: -60)
        #expect(home.card.alarmKeyTitle(for: "disarm") == AlarmKeyText.checkAgain)
        home.set(ArmHoldHome.panel, "disarmed")
        #expect(try home.store.settleAlarmStep(expectedScope: scope, operationID: id,
            reading: ArmHoldHome.reading(ArmHoldHome.panel, "disarmed", at: 0), requestedAt: ArmHoldHome.at(0)) != nil)
        try home.draw(at: 0)
        #expect(home.card.actions == [.armHome, .armAway] && home.card.armDimmed == true)
        #expect(try home.tap("armAway", at: 5) == nil)
    }

    // MARK: The card's timeline and keys

    @Test("Readings 6 s, 41 s and just after 90 s after the tap; no answer drawn after the limit, only once it was sent")
    func timeline() throws {
        let home = Home("armed_home"), step = try home.begin("disarm")
        func next(_ seconds: TimeInterval) throws -> AlarmProgressTimeline {
            alarmProgressTimeline(try home.store.snapshot(), now: home.tap.addingTimeInterval(seconds))
        }
        #expect(try next(0.3).redraws == Array(home.redrawDates(after: 0.3, whileRunning: 91).dropLast()))
        try home.claim(step, at: 0.1)
        for (now, reload) in [(0.3, 6.0), (7, 41), (42, 92)] {
            let timeline = try next(now)
            #expect(timeline.reloadAt == home.tap.addingTimeInterval(reload))
            #expect(timeline.redraws == home.redrawDates(after: now, whileRunning: 91, sent: 0.1, disarm: true))
        }
        let context = try home.store.snapshot()
        #expect(alarmStoredSnapshot(context, now: home.tap.addingTimeInterval(89)).alarmKeyTitle(for: "disarm") == AlarmKeyText.working)
        let late = alarmStoredSnapshot(context, now: home.tap.addingTimeInterval(91))
        #expect(late.commandFeedback == alarmNoAnswer && late.alarmKeyTitle(for: "disarm") == AlarmKeyText.checkAgain)
        // Confirmed before it (read at 6.2 s): the new timeline has nothing left of it, only the one more reading 12 s after the end.
        #expect(try home.settle(step, "disarmed", requestedAt: 6))
        #expect(try next(6.5) == AlarmProgressTimeline(redraws: home.redrawDates(after: 6.2), reloadAt: home.tap.addingTimeInterval(6.2).addingTimeInterval(12)))
    }

    @Test("A key of a Working card sends nothing while the command runs and after each end", arguments: [
        AlarmStepEnd.confirmed, .arming, .failed("x"), .notSent, .noAnswer,
    ])
    func workingCardKeys(end: AlarmStepEnd) throws {
        let home = Home("disarmed"), step = try home.begin("armAway"), working = try home.card()
        #expect(working.commandPending && working.alarmKeyTitle(for: "armAway") == AlarmKeyText.working)
        func tap(_ action: String) throws -> HaStoreSnapshot? {
            try home.store.beginAlarmOperation(expectedScope: working.requestScope, expectedRevision: working.alarmRevision,
                                               entityID: Home.panel, action: action, now: home.date)
        }
        for action in ["armAway", "armHome", "disarm"] { #expect(try tap(action) == nil) }
        try home.claim(step, at: 1)
        #expect(try home.store.finishAlarmStep(expectedScope: Home.scope, operationID: step.operation.id, end: end) != nil)
        #expect(try home.store.finishAlarmStep(expectedScope: Home.scope, operationID: step.operation.id, end: .failed("later")) == nil)
        for action in ["armAway", "armHome", "disarm"] { #expect(try tap(action) == nil) }
    }

    // MARK: The card drawn again

    @Test("While an Arm or Disarm runs its card is drawn again, always Working, without a key that sends",
          arguments: [("armAway", "disarmed"), ("disarm", "armed_home")])
    func drawnWhileRunning(action: String, state: String) throws {
        let home = Home(state)
        _ = try home.begin(action)
        home.seconds = 1
        let context = try home.store.snapshot(), cards = alarmWidgetCards(try home.card(), context, now: home.date)
        #expect(cards.map(\.at) == [1, 2, 4, 7, 10, 30, 60].map { home.tap.addingTimeInterval($0) })
        #expect(cards.allSatisfy { $0.card.commandPending && $0.card.actions.isEmpty && $0.card.alarmKeyTitle(for: action) == AlarmKeyText.working })
        let noted = try home.store.noteAlarmKeys(cards, now: home.date)
        #expect(noted.arm == context.armHold ?? KeyHold())
    }

    @Test("A Disarm planned behind a running Arm holds Try again only once its time has come", arguments: [(50.0, false), (95.0, true)])
    func plannedBehindArm(end: TimeInterval, held: Bool) throws {
        let home = ArmHoldHome()
        try home.draw(at: -600)
        let id = try #require(try home.tap("armAway", at: 0)), scope = home.card.requestScope
        #expect(try home.store.claimLockStepDispatch(expectedScope: scope, operationID: id, now: ArmHoldHome.at(1)) == .claimed)
        func see(_ state: String, at seconds: TimeInterval) throws {
            _ = try #require(try home.store.observeAlarmOperation(expectedScope: scope, operationID: id,
                reading: ArmHoldHome.reading(ArmHoldHome.panel, state, at: seconds)))
        }
        try see("arming", at: 6)
        try home.draw(at: 6)
        #expect(home.card.commandPending)
        // Where Arm was tapped the planned Disarm rests too, 8 s from its own time on; the last card has it live.
        let planned = home.cards.filter { $0.at >= ArmHoldHome.at(91) }
        #expect(planned.map(\.at) == [91, 99].map(ArmHoldHome.at) && planned.allSatisfy { $0.card.actions == [.disarm] })
        #expect(planned.map { $0.card.disarmDimmed == true } == [true, false])
        try see("disarmed", at: end - 1)
        _ = try #require(try home.store.finishAlarmStep(expectedScope: scope, operationID: id, end: .failed("x"), now: ArmHoldHome.at(end)))
        try home.draw(at: end)
        #expect(home.card.actions == [.armHome, .armAway] && home.card.alarmKeyTitle(for: "armAway") == AlarmKeyText.tryAgain)
        #expect((home.card.armDimmed == true) == held)
        let sent = try home.tap("armAway", at: end + 1)
        #expect((sent == nil) == held)
    }

    @Test("However an Arm or Disarm ends, also with nothing sent, its card is drawn again until 2 minutes later, then no more", arguments: [
        ("armAway", "disarmed", AlarmStepHome.Fault.none, 1), ("armAway", "disarmed", .refused, 1), ("armAway", "disarmed", .unclearNo, 1),
        ("armAway", "disarmed", .stays("disarmed"), 1), ("armAway", "disarmed", .deliveryUnknown, 1),
        ("armAway", "disarmed", .lateBeforeClaim, 0), ("armAway", "disarmed", .firstReadFails, 0),
        ("armAway", "armed_away", .none, 0), ("armAway", "armed_home", .none, 0),
        ("disarm", "disarmed", .none, 0), ("disarm", "armed_home", .none, 1), ("disarm", "armed_home", .refused, 1),
    ] as [(String, String, AlarmStepHome.Fault, Int)])
    func drawnAgain(action: String, state: String, fault: AlarmStepHome.Fault, sends: Int) async throws {
        let home = Home(state, fault: fault)
        _ = try await home.run(try home.begin(action))
        #expect(home.sends.count == sends)
        let end = home.seconds, context = try home.store.snapshot()
        #expect(context.alarmEndedAt == home.date)
        func redraws(_ seconds: TimeInterval) -> [Date] {
            alarmProgressTimeline(context, now: home.tap.addingTimeInterval(end + seconds)).redraws
        }
        #expect(redraws(0) == home.redrawDates(after: end))
        #expect(redraws(15) == Array(home.redrawDates(after: end).suffix(3)))
        #expect(redraws(120).isEmpty)                       // a card read again later doesn't start them anew
        // Each is the card it repeats, with the same number.
        let cards = alarmWidgetCards(try home.card(), context, now: home.date).map(\.card)
        #expect(cards.count == 13 && cards.allSatisfy { $0 == cards[0] && $0.alarmRevision == context.alarmRevision })
    }

    @Test("A newer card replaces the last one together with what it had planned, and starts no new two minutes")
    func newerCardReplaces() async throws {
        let home = Home("disarmed", fault: .refused)
        _ = try await home.run(try home.begin("armAway"))
        let end = home.seconds
        let old = alarmWidgetCards(try home.card(), try home.store.snapshot(), now: home.date)
        #expect(old.count == 13 && old.allSatisfy { $0.card.actions == [.armHome, .armAway] })
        try home.read("armed_away", at: end + 5)
        let new = alarmWidgetCards(try home.card(), try home.store.snapshot(), now: home.date)
        #expect(new.map(\.at) == [home.date] + home.redrawDates(after: end).filter { $0 > home.date })
        #expect(new.allSatisfy { $0.card.actions == [.disarm] })
    }

    @Test("While the next command runs nothing of the last one is drawn again; an end by the limit counts as one")
    func drawnAgainOnlyAfterEnd() async throws {
        let home = Home("disarmed", fault: .refused)
        _ = try await home.run(try home.begin("armAway"))
        let next = try #require(try home.store.beginAlarmOperation(expectedScope: Home.scope,
            expectedRevision: try home.store.snapshot().alarmRevision, entityID: Home.panel, action: "armHome", now: home.date))
        #expect(alarmProgressTimeline(next, now: home.date).redraws == [2, 4, 7, 10, 30, 60].map(home.date.addingTimeInterval))
        home.seconds += 91
        let ended = try home.store.expireAlarmOperation(now: home.date)
        #expect(alarmProgressTimeline(ended, now: home.date).redraws == home.redrawDates(after: home.seconds))
    }

    @Test("Drawing again leaves every hold as it is, and dimmed until its own end", arguments: ["arm", "unlock", "open"])
    func holdsUnchanged(key: String) throws {
        func home(drawnAgain: Bool) throws -> ArmHoldHome {
            let home = ArmHoldHome()
            home.set(ArmHoldHome.panel, "armed_home"); home.set(ArmHoldHome.lock, "unlocked"); home.set(ArmHoldHome.garage, "open")
            try home.draw(at: -60)
            switch key {
            case "arm": home.set(ArmHoldHome.panel, "disarmed")
            case "unlock": home.set(ArmHoldHome.lock, "locked")
            default: home.set(ArmHoldHome.garage, "closed")
            }
            if drawnAgain { try home.editFile { $0["alarmEndedAt"] = ArmHoldHome.at(-1).timeIntervalSinceReferenceDate } }
            try home.draw(at: 0)
            return home
        }
        let plain = try home(drawnAgain: false), again = try home(drawnAgain: true)
        #expect(again.cards.count > plain.cards.count)
        let before = try plain.store.snapshot(), after = try again.store.snapshot()
        let held: KeyPath<HaStoreSnapshot, KeyHold?> = key == "arm" ? \.armHold : key == "unlock" ? \.lockHold : \.garageHold
        #expect(before[keyPath: held] != nil && before[keyPath: held] == after[keyPath: held])
        for (at, card) in again.cards {
            let dimmed = key == "arm" ? card.armDimmed : key == "unlock" ? card.unlockDimmed : card.garage?.openDimmed
            #expect((dimmed == true) == (at < ArmHoldHome.at(KeyHold.armHolds)))
        }
        if key != "open" {
            let (action, id) = key == "arm" ? ("armAway", ArmHoldHome.panel) : ("unlock", ArmHoldHome.lock)
            #expect(try again.tap(action, at: 100, on: id) == nil)
        }
    }

    @Test("A stored file without the end's time, or with one that can't be read, keeps the home", arguments: [nil, "unreadable"] as [String?])
    func endedAtFiles(value: String?) throws {
        let home = ArmHoldHome()
        try home.draw(at: 0)
        try home.editFile { $0["alarmEndedAt"] = value }
        let stored = try home.store.snapshot()
        #expect(stored.alarmEndedAt == nil && stored.config != nil && !stored.readings.isEmpty)
    }

    @Test("The lock's own window is unchanged")
    func lockUnchanged() throws {
        #expect(WidgetProgressAction.lock.timing.deadline == 30)
        let home = Home("disarmed"), before = try home.store.snapshot()
        let started = try #require(try home.store.beginAlarmOperation(expectedScope: Home.scope, expectedRevision: before.alarmRevision,
            entityID: "lock.front", action: "lock", now: home.tap))
        #expect(alarmProgressTimeline(started, now: home.tap.addingTimeInterval(1)).redraws.last == home.tap.addingTimeInterval(30))
    }
}

/// Opened once; waiting on it returns then.
final class AlarmStepGate: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false
    var isOpen: Bool { lock.withLock { opened } }
    func open() { lock.withLock { opened = true } }
    func wait() async {
        while !isOpen, !Task.isCancelled { await Task.yield() }
    }
}

final class AlarmStepWaits: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Duration] = []
    var all: [Duration] { lock.withLock { values } }
    func add(_ value: Duration) { lock.withLock { values.append(value) } }
}

/// A made-up home whose panel answers as `fault` says. Its clock moves only by the waits.
final class AlarmStepHome: @unchecked Sendable {
    enum Fault: Sendable, Equatable {
        case none, lookFails, limitDuringLook, limitDuringSend, deliveryUnknown, refused, unclearNo, firstReadFails
        case stays(String), armingFor(TimeInterval), armingThen(String), deliveryUnknownThen(String)
        case lateBeforeClaim, lateAtRequest, limitBeforeClaim, cancelledBeforeRequest, signInFails, signInUnreachable, cancelledDuringLooks
        case otherAlarmBeforeSend, otherAlarmAfterSend, storeFailsAtEnd
    }
    struct Step { let started: HaStoreSnapshot, operation: AlarmOperation }

    static let panel = "alarm_control_panel.home", scope = "fixture"
    private(set) var tap: Date
    let store: HaStateStore
    /// What iOS holds of an Arm's notice.
    let phone: ArmNoticePhone
    let notices: ArmNoticeKeeper
    private(set) var noticeWaitedAtSend: [Bool] = []
    private let url: URL
    var fault: Fault
    private var state: String
    /// Since the tap.
    var seconds: TimeInterval = 0
    private(set) var sends: [String] = []
    private(set) var events: [String] = []
    private(set) var redraws = 0
    private(set) var looksAfterSend = 0
    /// What the record said when the key's action was let go by the step's end.
    private(set) var recordAtEnd: [AlarmOperation?] = []
    private var pausesLeft: [TimeInterval] = []
    private var sentAt: TimeInterval?
    /// Called each time the step asks for the time.
    var onNow: (() -> Void)?
    /// Called at each look after the send.
    var onLook: ((TimeInterval) throws -> Void)?
    var date: Date { tap.addingTimeInterval(seconds) }

    /// The notices' keeper asks the real clock whether one is due, so their tests tap now.
    init(_ state: String, fault: Fault = .none, tap: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
        let phone = ArmNoticePhone()
        self.state = state; self.fault = fault; self.tap = tap; self.phone = phone
        notices = ArmNoticeKeeper(enabled: { true }, add: { try await phone.add($0, $1, $2, $3) },
                                  remove: { phone.remove($0, shown: $1) }, failed: { _ in })
        url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        store = HaStateStore(directory: url, initialConfig: Self.config(Self.panel), initialScope: Self.scope)
    }
    deinit {
        do {
            if fault == .storeFailsAtEnd { try lockFile(false) }
            try FileManager.default.removeItem(at: url)
        } catch { print("fixture not removed: \(error)") }
    }

    private static func config(_ panel: String) -> HaConfig {
        HaConfig(baseUrl: "https://home.example", token: "fixture", entityId: panel, lockId: "lock.front", lockName: "Front Door")
    }
    private func reading(_ state: String, at seconds: TimeInterval, changed: TimeInterval? = nil) -> HaStateReading {
        let since = changed.map { #""last_changed":"\#(tap.addingTimeInterval($0).ISO8601Format())","# } ?? ""
        return HaStateReading(entityID: Self.panel,
                              json: #"{"entity_id":"\#(Self.panel)","state":"\#(state)",\#(since)"attributes":{"supported_features":3}}"#,
                              checkedAt: tap.addingTimeInterval(seconds))
    }

    /// From now on the panel answers so.
    func turns(_ state: String) { self.state = state }
    func read(_ state: String, at seconds: TimeInterval) throws {
        self.seconds = seconds
        _ = try #require(try store.merge([Self.panel: reading(state, at: seconds)], expectedScope: Self.scope, checkedAt: date))
    }
    func begin(_ action: String, owesNotice: Bool = false) throws -> Step {
        try read(state, at: 0)
        let started = try #require(try store.beginAlarmOperation(expectedScope: Self.scope,
            expectedRevision: try store.snapshot().alarmRevision, entityID: Self.panel, action: action, owesNotice: owesNotice, now: tap))
        return Step(started: started, operation: try #require(started.alarmOperation))
    }
    /// When the card is drawn again after an end so long after the tap.
    func redrawDates(after end: TimeInterval) -> [Date] {
        [1, 2, 3, 4, 5, 6, 7, 8, 10, 30, 60, 120].map { tap.addingTimeInterval(end + $0) }
    }
    /// While a command runs, with no answer planned at `whileRunning`: each second from 5 s after it was sent. A Disarm says after
    /// 12 s that it isn't confirmed yet.
    func redrawDates(after now: TimeInterval, whileRunning limit: TimeInterval, sent: TimeInterval? = nil, disarm: Bool = false) -> [Date] {
        let ofSent: [TimeInterval] = sent.map { sent in [5, 6, 7, 8, 9, 10, 11, 12].map { sent + $0 } } ?? []
        return ([2, 4, 7, 10, 30, 60, limit] + ofSent + (disarm ? [12] : [])).filter { $0 > now }.sorted().map { tap.addingTimeInterval($0) }
    }
    func record() throws -> AlarmOperation? { try store.snapshot().alarmOperation }
    /// The next command is tapped so long after everything before it: time goes on between two commands.
    func nextTap(after pause: TimeInterval) {
        tap = date.addingTimeInterval(pause)
        seconds = 0
        sentAt = nil
    }
    func card() throws -> AlarmSnapshot { alarmStoredSnapshot(try store.snapshot(), now: date) }
    func claim(_ step: Step, at seconds: TimeInterval) throws {
        let claim = try store.claimLockStepDispatch(expectedScope: Self.scope, operationID: step.operation.id, now: tap.addingTimeInterval(seconds))
        #expect(claim == .claimed)
    }
    /// The card's own reading; whether it ended the record.
    func settle(_ step: Step, _ state: String, requestedAt: TimeInterval) throws -> Bool {
        try store.settleAlarmStep(expectedScope: Self.scope, operationID: step.operation.id, reading: reading(state, at: requestedAt + 0.2),
                                  requestedAt: tap.addingTimeInterval(requestedAt)) != nil
    }

    /// Runs the step to its end in a task of its own, as the key's action does.
    /// `pauses`: before its looks, one after another; nil: 2 s before each of ten.
    func run(_ step: Step, pauses: [TimeInterval]? = nil) async throws -> Bool {
        pausesLeft = pauses ?? []
        let instant = ContinuousClock().now
        let clock = WidgetDispatchClock(tap: tap, now: { (self.date, instant + .seconds(self.seconds)) }, start: instant)
        return try await Task {
            try await runAlarmStep(store: store, started: step.started, operation: step.operation, clock: clock, notices: notices,
                signals: AlarmStepSignals(handedOver: { self.events.append("handed over") }, answered: { self.events.append("answered") },
                                          ended: { self.recordAtEnd.append(try? self.record()) }),
                looks: pauses?.count ?? 10, now: { self.onNow?(); return self.date }, read: { try self.look() }, send: { try self.send($0, $1) },
                wait: { self.seconds += self.pausesLeft.isEmpty ? 2 : self.pausesLeft.removeFirst(); try Task.checkCancellation() }, redraw: { self.redraws += 1 })
        }.value
    }

    private func look() throws -> HaStateReading {
        guard let sentAt else {
            if fault == .firstReadFails { throw HaError("Can't reach home") }
            if fault == .limitBeforeClaim { seconds = 91 }
            if fault == .lateBeforeClaim { seconds = 16 }
            if fault == .otherAlarmBeforeSend { try chooseOtherAlarm() }
            return reading(state, at: seconds)
        }
        looksAfterSend += 1
        try onLook?(seconds - sentAt)
        switch fault {
        case .lookFails where looksAfterSend == 3: throw HaError("Can't reach home")
        case .limitDuringLook where looksAfterSend == 3: seconds = 91
        case .cancelledDuringLooks: withUnsafeCurrentTask { $0?.cancel() }
        case .otherAlarmAfterSend: try chooseOtherAlarm()
        case .armingThen(let next): state = looksAfterSend < 3 ? "arming" : next
        case .armingFor(let delay): state = seconds - sentAt < delay ? "arming" : "armed_away"
        default: break
        }
        return reading(state, at: seconds, changed: state == "arming" ? sentAt : nil)
    }

    private func send(_ command: AlarmCommand, _ isAuthorized: () -> Bool) throws {
        switch fault {
        case .signInFails: throw HaError("Signed out: sign in again", code: 401)
        case .signInUnreachable: throw URLError(.notConnectedToInternet)
        case .lateAtRequest: seconds += 6
        case .cancelledBeforeRequest:
            withUnsafeCurrentTask { $0?.cancel() }
            throw CancellationError()
        default: break
        }
        guard isAuthorized() else { throw HaError("Configuration changed · Refresh to check") }
        sends.append(command.entityID)
        noticeWaitedAtSend.append(phone.onlyWaits)
        sentAt = seconds
        switch fault {
        case .refused: throw HaError("Home Assistant replied 400", code: 400)
        case .unclearNo: throw HaError("Home Assistant replied 408", code: 408)
        case .deliveryUnknown: throw URLError(.timedOut)
        case .deliveryUnknownThen(let other):
            state = other
            throw URLError(.timedOut)
        case .limitDuringSend: seconds = 91
        case .stays(let other): state = other
        case .lookFails, .limitDuringLook, .cancelledDuringLooks, .otherAlarmAfterSend, .armingFor, .armingThen: break
        default: state = command.target
        }
        // From the send on nothing can be written, the looks' readings neither; what is stored can still be read.
        if fault == .storeFailsAtEnd { try lockFile(true) }
    }

    /// The store sets its folder's rights itself at every access, so the file is locked.
    private func lockFile(_ locked: Bool) throws {
        try FileManager.default.setAttributes([.immutable: locked], ofItemAtPath: url.appendingPathComponent("ha-state.json").path)
    }

    private func chooseOtherAlarm() throws {
        _ = try store.saveConfig(Self.config("alarm_control_panel.other"))
    }
}
