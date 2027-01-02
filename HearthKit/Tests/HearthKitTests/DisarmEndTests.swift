import Foundation
import Testing
@testable import HearthKit

/// iOS draws a card for sure only when a key's action returns. So the action of Arm and Disarm stays until its end is written, the
/// card made then is never held up by another device.
@Suite("The end of an Arm or Disarm is on the card when its action returns")
struct DisarmEndTests {
    typealias Home = AlarmStepHome

    // MARK: When the action returns

    @Test("The home's answer isn't enough: it returns when the end is written")
    func staysUntilEnd() async throws {
        let bound = AlarmStepGate(), answered = AlarmStepGate(), ends = AlarmStepGate(), returned = AlarmStepGate(), later = AlarmStepGate(), over = AlarmStepGate()
        let action = Task {
            await alarmStepPerform(endWait: .seconds(4), sleep: { _ in await bound.wait() }) { signals in
                signals.handedOver(); signals.answered(); answered.open()
                await ends.wait()
                signals.ended()
                await later.wait()
                over.open()
            }
            returned.open()
        }
        await answered.wait()
        try await Task.sleep(for: .milliseconds(50))
        #expect(!returned.isOpen)
        ends.open()
        await returned.wait()
        #expect(!over.isOpen)           // what follows the end doesn't hold it
        later.open()
        bound.open()
        await over.wait()
        await action.value
    }

    @Test("No end in time: it returns 4 s after the request went out, and the step goes on")
    func returnsAfterBound() async throws {
        let bound = AlarmStepGate(), returned = AlarmStepGate(), looks = AlarmStepGate(), ended = AlarmStepGate(), sent = AlarmStepGate()
        let waited = AlarmStepWaits()
        let action = Task {
            await alarmStepPerform(endWait: alarmEndWait, sleep: { waited.add($0); await bound.wait() }) { signals in
                signals.handedOver(); signals.answered(); sent.open()
                await looks.wait()
                ended.open()
            }
            returned.open()
        }
        await sent.wait()
        try await Task.sleep(for: .milliseconds(50))
        #expect(!returned.isOpen)
        bound.open()
        await returned.wait()
        #expect(waited.all == [.seconds(4)] && !ended.isOpen)
        looks.open()
        await ended.wait()
        await action.value
    }

    @Test("The end is written before the action is let go, and then the record is gone")
    func endWrittenFirst() async throws {
        let home = Home("armed_home")
        #expect(try await home.run(try home.begin("disarm")))
        #expect(home.recordAtEnd == [nil] && home.sends.count == 1)
        #expect(try home.card().stateWord == "Disarmed")
    }

    @Test("The first look comes at once, and the looks end after about 20 s as before")
    func looks() {
        #expect(alarmStepPauses.first == 0)
        #expect((20...21).contains(alarmStepPauses.reduce(0, +)))
        #expect(alarmStepPauses.dropFirst().allSatisfy { $0 > 0 && $0 <= 2 })
    }

    @Test("A look without an answer in the first moments ends no Disarm; one later does, as before")
    func failedLook() async throws {
        let home = Home("armed_home", fault: .stays("armed_home"))
        home.onLook = { _ in
            if home.looksAfterSend < 4 { throw HaError("Can't reach home") }
            home.turns("disarmed")
        }
        #expect(try await home.run(try home.begin("disarm"), pauses: alarmStepPauses))
        #expect(home.looksAfterSend == 4 && home.sends.count == 1)
        let later = Home("armed_home", fault: .stays("armed_home"))
        later.onLook = { _ in if later.looksAfterSend == 7 { throw HaError("Can't reach home") } }
        #expect(try await later.run(try later.begin("disarm"), pauses: alarmStepPauses) == false)
        #expect(later.looksAfterSend == 7)
        #expect(try later.card().commandFeedback == alarmNoAnswer)
    }

    @Test("A home that can't be reached is told before the 4 s are over, and a look that hangs isn't followed by another", arguments: [0.0, 10])
    func unreachable(hangs: TimeInterval) async throws {
        let home = Home("armed_home")
        home.onLook = { _ in home.seconds += hangs; throw HaError("Can't reach home") }
        #expect(try await home.run(try home.begin("disarm"), pauses: alarmStepPauses) == false)
        #expect(home.sends.count == 1 && home.looksAfterSend == (hangs == 0 ? 5 : 1))
        #expect(home.seconds < (hangs == 0 ? 4 : 11))
        #expect(try home.card().commandFeedback == alarmNoAnswer)
    }

    @Test("An Arm's looks are the same: one without an answer in the first moments ends nothing")
    func armLooks() async throws {
        let home = Home("disarmed", fault: .stays("disarmed"))
        home.onLook = { [unowned home] _ in
            if home.looksAfterSend < 4 { throw HaError("Can't reach home") }
            home.turns("armed_away")
        }
        #expect(try await home.run(try home.begin("armAway"), pauses: alarmStepPauses))
        #expect(home.looksAfterSend == 4 && home.sends.count == 1 && home.recordAtEnd == [nil])
    }

    @Test("Armed or arming a moment after the tap: Disarm stands where Arm was, and takes no tap for 8 s, whoever saw it",
          arguments: [true, false], ["armed_home", "arming"])
    func disarmRestsAfterArm(byStep: Bool, state: String) async throws {
        let home = Home("disarmed", fault: .stays(state)), step = try home.begin("armHome")
        if byStep { #expect(try await home.run(step)) } else {
            try home.claim(step, at: 0.3)
            _ = try #require(try home.store.settleAlarmStep(expectedScope: Home.scope, operationID: step.operation.id,
                reading: ArmHoldHome.reading(Home.panel, state, at: 1), requestedAt: ArmHoldHome.at(1), now: ArmHoldHome.at(1)))
            home.seconds = 1
        }
        let end = home.date, holds = try home.store.noteAlarmKeys([(at: end, card: home.card())], now: end)
        let cards = alarmWidgetCards(try home.card(), try home.store.snapshot(), holds: holds, now: end)
        #expect(cards.allSatisfy { $0.card.actions == [.disarm] && ($0.card.disarmDimmed == true) == ($0.at < end.addingTimeInterval(8)) })
        #expect(cards.contains { $0.at == end.addingTimeInterval(8) })
        func tap(_ seconds: TimeInterval) throws -> Bool {
            try home.store.beginAlarmOperation(expectedScope: Home.scope, expectedRevision: home.store.snapshot().alarmRevision, entityID: Home.panel,
                                               action: "disarm", now: end.addingTimeInterval(seconds)) != nil
        }
        for seconds in [0, 1, 5, 7.9] { #expect(try !tap(seconds)) }
        #expect(try tap(8))
    }

    @Test("However late the card with Disarm comes, it rests 8 s from that card on", arguments: [6.5, 10, 60] as [TimeInterval])
    func lateCardRests(card: TimeInterval) throws {
        let home = ArmHoldHome(), until = card + 8
        try home.draw(at: -600)
        let id = try #require(try home.tap("armHome", at: 0))
        #expect(try home.store.claimLockStepDispatch(expectedScope: "fixture", operationID: id, now: ArmHoldHome.at(0.5)) == .claimed)
        try home.draw(at: 4.5)                              // the action's return: "Working…"
        #expect(home.card.commandPending)
        _ = try #require(try home.store.finishAlarmStep(expectedScope: "fixture", operationID: id, end: .confirmed, now: ArmHoldHome.at(6)))
        home.set(ArmHoldHome.panel, "armed_home")
        try home.draw(at: card)
        #expect(home.card.actions == [.disarm] && home.card.disarmDimmed == true)
        #expect(home.cards.contains { $0.at == ArmHoldHome.at(until) && $0.card.disarmDimmed != true })
        #expect(try home.tap("disarm", at: until - 0.1) == nil)
        #expect(try home.tap("disarm", at: until) != nil)
    }

    @Test("A home that can't be reached before the tap: no Arm leaves, and the card says so", arguments: ["armHome", "armAway"])
    func armUnreachable(action: String) async throws {
        let home = Home("disarmed", fault: .firstReadFails)
        #expect(try await home.run(try home.begin(action), pauses: alarmStepPauses) == false)
        #expect(home.sends.isEmpty && home.events.isEmpty && home.redraws == 1)
        #expect(try home.card().commandFeedback == alarmFailureWord(action) && home.card().alarmKeyTitle(for: action) == AlarmKeyText.tryAgain)
    }

    @Test("The home refuses the Arm: no second one follows by itself, and nothing is looked for", arguments: ["armHome", "armAway"])
    func armRefusedOnce(action: String) async throws {
        let home = Home("disarmed", fault: .refused)
        #expect(try await home.run(try home.begin(action), pauses: alarmStepPauses) == false)
        #expect(home.sends.count == 1 && home.looksAfterSend == 0 && home.redraws == 1)
        #expect(try home.card().commandFeedback == alarmFailureWord(action) && home.card().alarmKeyTitle(for: action) == AlarmKeyText.tryAgain)
        #expect(try !home.store.snapshot().disarmRests(at: home.date))
    }

    @Test("The Arm keys are back after a refused Arm: armed elsewhere later, Disarm in their place waits 8 s from its own card")
    func restsAfterRefusedArm() throws {
        let home = ArmHoldHome()
        try home.draw(at: -600)
        let id = try #require(try home.tap("armHome", at: 0))
        _ = try #require(try home.store.finishAlarmStep(expectedScope: "fixture", operationID: id, end: .failed("x"), now: ArmHoldHome.at(1)))
        try home.draw(at: 1.5)
        #expect(home.card.actions == [.armHome, .armAway])
        home.set(ArmHoldHome.panel, "armed_away")
        try home.draw(at: 30)
        #expect(home.card.disarmDimmed == true)
        #expect(try home.tap("disarm", at: 37.9) == nil)
        #expect(try home.tap("disarm", at: 38) != nil)
    }

    @Test("The card is old and says Disarmed, but somebody armed elsewhere: Arm sends nothing, and the Disarm that comes rests",
          arguments: ["armed_home", "armed_away", "arming"])
    func oldCard(alarm: String) async throws {
        let home = Home(alarm)
        _ = try await home.run(try home.begin("armHome"), pauses: alarmStepPauses)
        #expect(home.sends.isEmpty)
        // Before any card is handed over: from the Arm's end.
        let before = try home.store.snapshot()
        #expect(before.disarmRests(at: home.date.addingTimeInterval(7.9)) && !before.disarmRests(at: home.date.addingTimeInterval(8)))
        let card = home.date.addingTimeInterval(0.5), holds = try home.store.noteAlarmKeys([(at: card, card: home.card())], now: card)
        let cards = alarmWidgetCards(try home.card(), try home.store.snapshot(), holds: holds, now: card)
        #expect(cards.allSatisfy { $0.card.actions == [.disarm] && ($0.card.disarmDimmed == true) == ($0.at < card.addingTimeInterval(8)) })
        func tap(_ seconds: TimeInterval) throws -> Bool {
            try home.store.beginAlarmOperation(expectedScope: Home.scope, expectedRevision: home.store.snapshot().alarmRevision, entityID: Home.panel,
                                               action: "disarm", now: card.addingTimeInterval(seconds)) != nil
        }
        for seconds in [0, 1, 7.9] { #expect(try !tap(seconds)) }
        #expect(try tap(8))
    }

    @Test("The same old card, but the entry delay runs or the alarm goes off: Disarm works at once", arguments: ["pending", "triggered"])
    func oldCardUrgent(alarm: String) async throws {
        let home = Home(alarm)
        #expect(try await home.run(try home.begin("armHome"), pauses: alarmStepPauses) == false)
        #expect(home.sends.isEmpty)
        try home.store.noteAlarmKeys([(at: home.date, card: home.card())], now: home.date)
        #expect(try home.store.beginAlarmOperation(expectedScope: Home.scope, expectedRevision: home.store.snapshot().alarmRevision, entityID: Home.panel,
                                                   action: "disarm", now: home.date.addingTimeInterval(0.1)) != nil)
    }

    @Test("It doesn't rest in the entry delay or when the alarm goes off", arguments: ["pending", "triggered"])
    func noRest(state: String) async throws {
        let home = Home("disarmed")
        _ = try await home.run(try home.begin("armAway"))
        #expect(try home.store.snapshot().disarmRests(at: home.date))
        try home.read(state, at: home.seconds + 1)
        #expect(try !home.store.snapshot().disarmRests(at: home.date))
        #expect(try home.store.beginAlarmOperation(expectedScope: Home.scope, expectedRevision: home.store.snapshot().alarmRevision, entityID: Home.panel,
                                                   action: "disarm", now: home.date) != nil)
    }

    // MARK: Drawn again

    @Test("After its end the same card each second from 1 to 8 s, with no reading of its own, an Arm's too",
          arguments: [AlarmStepHome.Fault.none, .refused])
    func drawnEachSecond(fault: AlarmStepHome.Fault) async throws {
        let home = Home("armed_home", fault: fault)
        _ = try await home.run(try home.begin("disarm"))
        let cards = alarmWidgetCards(try home.card(), try home.store.snapshot(), now: home.date)
        #expect(Set(cards.map(\.at)).isSuperset(of: (1...8).map { home.date.addingTimeInterval(TimeInterval($0)) }))
        #expect(cards.allSatisfy { $0.card == cards[0].card && $0.card.unconfirmed != true })
        let arm = Home("disarmed", fault: fault)                // confirmed or refused, as above
        _ = try await arm.run(try arm.begin("armHome"))
        #expect(alarmProgressTimeline(try arm.store.snapshot(), now: arm.date).redraws == arm.redrawDates(after: arm.seconds))
    }

    @Test("While it runs each second from 5 to 12 s after it was sent, however late that was; an Arm too", arguments: [0.3, 9])
    func drawnEachSecondWaiting(sent: TimeInterval) throws {
        let home = Home("armed_home"), arm = Home("disarmed")
        try home.claim(try home.begin("disarm"), at: sent)
        try arm.claim(try arm.begin("armHome"), at: sent)
        home.seconds = sent + 4
        let cards = alarmWidgetCards(try home.card(), try home.store.snapshot(), now: home.date)
        #expect(Set(cards.map(\.at)).isSuperset(of: (5...12).map { home.tap.addingTimeInterval(sent + TimeInterval($0)) }))
        for (at, card) in cards where at < home.tap.addingTimeInterval(91) {
            #expect(card.commandPending && card.actions.isEmpty)
            #expect((card.unconfirmed == true) == (at >= home.tap.addingTimeInterval(12)))
        }
        #expect(alarmProgressTimeline(try arm.store.snapshot(), now: arm.tap.addingTimeInterval(sent)).redraws
                == arm.redrawDates(after: sent, whileRunning: 91, sent: sent))
    }

    // MARK: Two that may write the end

    @Test("The card's own reading ends it first: the step says nothing of its own, so it is noted once")
    func cardFirst() async throws {
        let home = Home("armed_home"), step = try home.begin("disarm")
        home.onLook = { _ in
            let ended = try home.settle(step, "disarmed", requestedAt: home.seconds)
            #expect(ended)
        }
        #expect(try await home.run(step) == false)
        #expect(try home.record() == nil && home.sends.count == 1 && home.redraws == 0)
    }

    /// After the look the step asks for the time twice, to see that its record still stands, and then once for its end.
    @Test("The card's own reading ends it between the step's last check and its end: it is noted there",
          arguments: [("disarm", "armed_home", "disarmed", false), ("armHome", "disarmed", "armed_home", false)])
    func cardBetween(action: String, before: String, after: String, noted: Bool) async throws {
        let home = Home(before), step = try home.begin(action)
        home.onLook = { _ in
            var left = 3
            home.onNow = {
                left -= 1
                guard left == 0 else { return }
                do {
                    let ended = try home.settle(step, after, requestedAt: home.seconds)
                    #expect(ended)
                } catch { Issue.record(error) }
            }
        }
        #expect(try await home.run(step) == noted)
        #expect(try home.record() == nil && home.looksAfterSend == 1 && home.sends.count == 1)
        home.onNow = nil
        home.onLook = nil
    }

    @Test("The step ends it first: the card's reading ends nothing more")
    func stepFirst() async throws {
        let home = Home("armed_home"), step = try home.begin("disarm")
        #expect(try await home.run(step))
        #expect(try home.settle(step, "disarmed", requestedAt: home.seconds) == false)
    }

    // MARK: The card made at the return

    @Test("A door that never answers doesn't hold it up and is last known; what the others answered is there, and all are asked again")
    func silentDoor() async throws {
        let house = DisarmHouse()
        try house.disarm()
        let (card, again) = try await house.card(at: 0.2, silent: [DisarmHouse.side])
        #expect(!house.silentAnswered.isOpen)       // the card is made before that door would have answered
        #expect(card.stateWord == "Disarmed" && card.error == nil)
        #expect(card.house?.rows.map(\.value) == ["Was shut"] && card.house?.rows.map(\.old) == [true])
        #expect(card.doorLocked == false && !card.doorStale)
        #expect(card.garage?.open == true && card.garage?.stale == false)
        #expect(again == DisarmHouse.at(12))            // the one more reading after every Disarm has them all
    }

    @Test("Nothing answers in time: still Disarmed, as just read, and every door is last known")
    func silentHome() async throws {
        let house = DisarmHouse()
        try house.disarm()
        let (card, again) = try await house.card(at: 0.2, silent: [DisarmHouse.panel, DisarmHouse.lock, DisarmHouse.garage, DisarmHouse.side])
        #expect(card.stateWord == "Disarmed" && card.error == nil && !card.stale)
        #expect(card.doorStale && card.garage?.stale == true && card.house?.rows.map(\.old) == [true])
        #expect(again == DisarmHouse.at(12))            // the one more reading after every Disarm has them all
    }

    @Test("Doors read just before the end don't count: they are asked again all the same")
    func readJustBefore() async throws {
        let house = DisarmHouse()
        try house.disarm()
        try house.read(at: -2)
        let others: Set = [DisarmHouse.lock, DisarmHouse.garage, DisarmHouse.side]
        #expect(try await house.card(at: 0.2, silent: others).again == DisarmHouse.at(12))
        #expect(try await house.card(at: 0.4, silent: []).again == DisarmHouse.at(12))         // and not for the doors any more
    }

    @Test("Another error of the alarm right after its Disarm stands on the card")
    func alarmFault() async throws {
        let house = DisarmHouse()
        try house.disarm()
        let (card, again) = try await house.card(at: 0.2, silent: [], signedOut: true)
        #expect(card.error == DisarmHouse.signedOutMessage && again == DisarmHouse.at(12))
    }

    @Test("An alarm without doors that gave no answer is asked again too")
    func alarmOnly() async throws {
        let house = DisarmHouse(hasDoors: false)
        try house.disarm(.noAnswer)
        let (card, again) = try await house.card(at: 0.2, silent: [DisarmHouse.panel])
        #expect(card.commandFeedback == alarmNoAnswer && again == DisarmHouse.at(60.2))
        #expect(card.error == friendlyError(URLError(.timedOut)))       // not confirmed, so nothing vouches for the alarm's state
        #expect(try await house.card(at: 0.4, silent: []).again == nil)
    }

    @Test("Only right after an end: any other card waits for its readings as before", arguments: [(0.0, true), (2.9, true), (3.1, false), (600, false)])
    func onlyAtReturn(after: TimeInterval, short: Bool) async throws {
        let home = Home("armed_home")
        _ = try await home.run(try home.begin("disarm"))
        let context = try home.store.snapshot()
        #expect(alarmEndIsNew(context, now: home.date.addingTimeInterval(after)) == short)
        _ = try home.begin("armHome")
        #expect(!alarmEndIsNew(try home.store.snapshot(), now: home.date))     // a command runs
        let failed = Home("armed_home", fault: .refused)
        _ = try await failed.run(try failed.begin("disarm"))
        #expect(alarmEndIsNew(try failed.store.snapshot(), now: failed.date.addingTimeInterval(after)) == short)
    }

    /// Nothing had ended the Disarm: Check again does it, or the store before a reading.
    @Test("An end written past the 90 s is no action's return: that card waits for its readings as before", arguments: ["check", "store", "answer", "early check"])
    func pastLimit(by: String) throws {
        let home = Home("armed_home"), step = try home.begin("disarm")
        try home.claim(step, at: 2)
        home.seconds = ["answer", "early check"].contains(by) ? 3 : 92
        switch by {
        case "check": try home.store.recheckDisarm(now: home.date)
        case "store": _ = try home.store.expireAlarmOperation(now: home.date)
        default: _ = try home.store.finishAlarmStep(expectedScope: Home.scope, operationID: step.operation.id, end: .noAnswer, now: home.date)
        }
        if by == "early check" { try home.store.recheckDisarm(now: home.date.addingTimeInterval(0.3)) }        // right after "No answer"
        let context = try home.store.snapshot()
        #expect(context.alarmEndedAt == home.date && context.alarmOperation?.pending == false)
        #expect(alarmEndIsNew(context, now: home.date.addingTimeInterval(0.5)) == (by == "answer"))
        #expect(try home.card().commandFeedback == alarmNoAnswer)
    }

    @Test("Every device is slow in that card: it waits for the doors, and they keep their keys", arguments: ["check", "store"])
    func pastLimitDoors(by: String) async throws {
        let house = DisarmHouse()
        let (card, again) = try await house.slowCardPastLimit(by: by)
        #expect(!card.doorStale && card.doorLocked == false && card.doorAction == .lock)
        #expect(card.garage?.stale == false && card.garage?.open == true && card.garage?.action == .close)
        #expect(card.house?.rows.map(\.old) == [false])
        #expect(again == nil)
    }

    @Test("And for the alarm: after Check again Disarm is its key again, and a reading by itself leaves Check again without another error",
          arguments: [("check", true), ("store", true), ("check", false), ("store", false)])
    func pastLimitAlarm(by: String, hasDoors: Bool) async throws {
        let house = DisarmHouse(hasDoors: hasDoors)
        let card = try await house.slowCardPastLimit(by: by).card
        #expect(card.error == nil && !card.stale && card.actions == [.disarm])
        #expect(card.alarmKeyTitle(for: "disarm") == (by == "check" ? nil : AlarmKeyText.checkAgain))
    }

    @Test("After an Arm's end the card is made as quickly", arguments: [AlarmStepHome.Fault.none, .refused])
    func afterArm(fault: AlarmStepHome.Fault) async throws {
        let home = Home("disarmed", fault: fault)
        _ = try await home.run(try home.begin("armHome"))
        #expect(alarmEndIsNew(try home.store.snapshot(), now: home.date))
    }

    @Test("A Disarm that didn't work: without the doors' readings they are asked for a minute later; with them nothing more is")
    func readsAgain() async throws {
        let home = Home("armed_home", fault: .refused)
        _ = try await home.run(try home.begin("disarm"))
        #expect(alarmProgressTimeline(try home.store.snapshot(), now: home.date).reloadAt == home.date.addingTimeInterval(60))
        let door = HaStateReading(entityID: "lock.front", json: #"{"entity_id":"lock.front","state":"locked","attributes":{}}"#, checkedAt: home.date)
        _ = try #require(try home.store.merge(["lock.front": door], expectedScope: Home.scope, checkedAt: home.date))
        #expect(alarmProgressTimeline(try home.store.snapshot(), now: home.date).reloadAt == nil)
    }

    @Test("The step's own look confirms it only after the action returned: its end is written once, and its card asked for and drawn each second")
    func lateOwnLook() async throws {
        let home = Home("armed_home", fault: .stays("armed_home"))
        var early: [Bool] = []
        defer { home.onLook = nil }
        home.onLook = { seconds in
            if seconds >= 4 { home.turns("disarmed") } else { early.append(try home.record()?.pending == true) }
        }
        #expect(try await home.run(try home.begin("disarm"), pauses: alarmStepPauses))
        let returned = TimeInterval(alarmEndWait.components.seconds)
        #expect(home.seconds > returned && home.seconds < returned + 1)
        #expect(early.count == 5 && early.allSatisfy { $0 })
        #expect(try home.sends.count == 1 && home.redraws == 1 && home.record() == nil && home.recordAtEnd == [nil])
        #expect(try home.card().actions == [.armHome, .armAway] && home.card().commandFeedback == nil)
        let context = try home.store.snapshot()
        #expect(alarmEndIsNew(context, now: home.date.addingTimeInterval(1)))
        #expect(alarmProgressTimeline(context, now: home.date).redraws == home.redrawDates(after: home.seconds))
    }

    @Test("Every Disarm that is done: one more reading 12 s after its end, and the card follows it", arguments: [true, false])
    func onceMore(sent: Bool) async throws {
        // Not sent: the alarm already read disarmed.
        let home = Home("armed_home")
        let step = try home.begin("disarm")
        if !sent { home.turns("disarmed") }
        #expect(try await home.run(step))
        #expect(home.sends.count == (sent ? 1 : 0))
        let end = home.seconds, due = home.date.addingTimeInterval(12)
        func next(_ seconds: TimeInterval) throws -> Date? {
            alarmProgressTimeline(try home.store.snapshot(), now: home.tap.addingTimeInterval(end + seconds)).reloadAt
        }
        #expect(try next(0.5) == due && next(9) == due)
        try home.read("disarmed", at: end + 0.5)
        #expect(try next(1) == due)                         // the card at the action's return doesn't take its place
        #expect(try next(12) == nil && next(-60) == nil)    // one, and none far ahead
        let cards = alarmWidgetCards(try home.card(), try home.store.snapshot(), now: home.date)
        #expect(cards.allSatisfy { $0.card.error == nil && $0.card.actions == [.armHome, .armAway] })      // a help only: nothing looks old
        try home.read("armed_night", at: end + 12)
        #expect(try home.card().actions == [.disarm] && home.card().commandFeedback == nil)
        #expect(try next(12) == nil)
        #expect(home.sends.count == (sent ? 1 : 0))
    }

    /// Tap at 0, the request leaves at `sent`, the card is made at `now`, and the home never answers.
    @Test("The running Disarm's own reading is short too, however long the request took to leave", arguments: [(0.3, 1.0), (2, 6), (9, 13.5)])
    func slowWay(sent: TimeInterval, now: TimeInterval) async throws {
        let home = Home("armed_home"), step = try home.begin("disarm")
        try home.claim(step, at: sent)
        let operation = try #require(try home.record()), answered = AlarmStepGate()
        let json = try await alarmStateForRunningStep(operation, now: home.tap.addingTimeInterval(now), settleAfter: 5, limit: 0.2) {
            try await Task.sleep(for: .seconds(60))
            answered.open()
            return "late"
        }
        #expect(json == nil && !answered.isOpen)        // given up before its answer came
    }

    @Test("Before it was sent it is asked only from 5 s on; an Arm is asked at once too when it was sent")
    func runningUnsent() async throws {
        let home = Home("disarmed"), step = try home.begin("armHome")
        try home.claim(step, at: 0.3)
        let arm = try #require(try home.record())
        #expect(try await alarmStateForRunningStep(arm, now: home.tap.addingTimeInterval(1), settleAfter: 5) { "read" } == "read")
        let unsent = Home("armed_home")
        _ = try unsent.begin("disarm")
        #expect(try await alarmStateForRunningStep(try #require(try unsent.record()), now: unsent.tap.addingTimeInterval(1), settleAfter: 5) { "read" } == nil)
    }
}

/// A home with the front door, the garage and the Side door, all shut when last read 10 minutes before its Disarm ends at 0, and
/// all open since.
private final class DisarmHouse {
    static let panel = "alarm_control_panel.home", lock = "lock.front", garage = "cover.garage", side = "binary_sensor.side_door"
    static let scope = "fixture", signedOutMessage = "Signed out: sign in again"
    static func at(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + seconds) }
    private static let before = [panel: "armed_home", lock: "locked", garage: "closed", side: "off"]
    private static let after = [panel: "disarmed", lock: "unlocked", garage: "open", side: "on"]

    private let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let store: HaStateStore
    private let ids: [String]
    /// Opened when a silent device answers after all.
    let silentAnswered = AlarmStepGate()

    init(hasDoors: Bool = true) {
        ids = hasDoors ? [Self.panel, Self.lock, Self.garage, Self.side] : [Self.panel]
        let config = HaConfig(baseUrl: "https://home.example", token: "fixture", entityId: Self.panel,
                              lockId: hasDoors ? Self.lock : "", lockName: "Front Door",
                              doorIdsJson: hasDoors ? #"["cover.garage","binary_sensor.side_door"]"# : "[]", doorsChosen: true,
                              garageId: hasDoors ? Self.garage : nil)
        store = HaStateStore(directory: url, initialConfig: config, initialScope: Self.scope)
    }
    deinit { do { try FileManager.default.removeItem(at: url) } catch { print("fixture not removed: \(error)") } }

    private static func json(_ id: String, _ states: [String: String]) -> String {
        let kind = id == garage ? "garage" : "door", name = id == side ? "Side Door" : ""
        return #"{"entity_id":"\#(id)","state":"\#(states[id] ?? "unknown")","#
            + #""attributes":{"friendly_name":"\#(name)","device_class":"\#(kind)","supported_features":11}}"#
    }
    /// All of them read as they were before the Disarm.
    func read(at seconds: TimeInterval) throws {
        let readings = Dictionary(uniqueKeysWithValues: ids.map {
            ($0, HaStateReading(entityID: $0, json: Self.json($0, Self.before), checkedAt: Self.at(seconds)))
        })
        _ = try #require(try store.merge(readings, expectedScope: Self.scope, checkedAt: Self.at(seconds)))
    }
    func disarm(_ end: AlarmStepEnd = .confirmed) throws {
        try read(at: -600)
        let id = try #require(try store.beginAlarmOperation(expectedScope: Self.scope, expectedRevision: store.snapshot().alarmRevision,
            entityID: Self.panel, action: "disarm", now: Self.at(-1))?.alarmOperation?.id)
        #expect(try store.claimLockStepDispatch(expectedScope: Self.scope, operationID: id, now: Self.at(-0.9)) == .claimed)
        if end == .confirmed {
            _ = try #require(try store.observeAlarmOperation(expectedScope: Self.scope, operationID: id,
                reading: HaStateReading(entityID: Self.panel, json: Self.json(Self.panel, Self.after), checkedAt: Self.at(0))))
        }
        _ = try #require(try store.finishAlarmStep(expectedScope: Self.scope, operationID: id, end: end, now: Self.at(0)))
    }
    /// A Disarm tapped 92 s before 0 that nothing has answered or ended; the alarm is still on. Ended at 0 by Check again ("check") or by the
    /// store before a reading ("store"). Then the card of that reading, in a home where each device needs longer than a return's limit.
    func slowCardPastLimit(by: String) async throws -> (card: AlarmSnapshot, again: Date?) {
        try read(at: -600)
        let id = try #require(try store.beginAlarmOperation(expectedScope: Self.scope, expectedRevision: store.snapshot().alarmRevision,
            entityID: Self.panel, action: "disarm", now: Self.at(-92))?.alarmOperation?.id)
        #expect(try store.claimLockStepDispatch(expectedScope: Self.scope, operationID: id, now: Self.at(-91)) == .claimed)
        if by == "check" { try store.recheckDisarm(now: Self.at(0)) } else { _ = try store.expireAlarmOperation(now: Self.at(0)) }
        let context = try store.snapshot(), now = Self.at(0.2)
        #expect(context.alarmOperation?.pending == false && context.alarmEndedAt == Self.at(0))
        let result = await alarmReadingsForCard(context, now: now, limit: 0.2) { id in
            try await Task.sleep(for: .seconds(1))
            return DisarmHouse.json(id, id == DisarmHouse.panel ? DisarmHouse.before : DisarmHouse.after)
        }
        _ = try #require(try store.merge(result.readings, expectedScope: Self.scope, expectedAlarmRevision: context.alarmRevision,
                                         failures: result.errors, checkedAt: now))
        if result.errors[Self.panel] == nil, let reading = result.readings[Self.panel] {
            _ = try store.settleAlarmStep(expectedScope: Self.scope, operationID: id, reading: reading, requestedAt: now, now: now)
        }
        let last = try store.snapshot()
        return (alarmStoredSnapshot(last, now: now), alarmProgressTimeline(last, now: now).reloadAt)
    }
    /// The card made at `seconds`, as the provider makes it, and when it asks to be read again. `silent` never answer;
    /// `signedOut`: the alarm answers with that error.
    func card(at seconds: TimeInterval, silent: Set<String>, signedOut: Bool = false) async throws -> (card: AlarmSnapshot, again: Date?) {
        let context = try store.snapshot(), now = Self.at(seconds), silentAnswered = self.silentAnswered
        let result = await alarmReadingsForCard(context, now: now, limit: 2) { id in
            if silent.contains(id) {
                try await Task.sleep(for: .seconds(60))
                silentAnswered.open()
            }
            if signedOut, id == DisarmHouse.panel { throw HaError(DisarmHouse.signedOutMessage, code: 401) }
            return DisarmHouse.json(id, DisarmHouse.after)
        }
        let merged = try #require(try store.merge(result.readings, expectedScope: Self.scope, expectedAlarmRevision: context.alarmRevision,
                                                  failures: result.errors, checkedAt: now))
        return (alarmStoredSnapshot(merged, now: now), alarmProgressTimeline(merged, now: now).reloadAt)
    }
}
