import Foundation
import Testing
@testable import HearthKit

/// QA-1113. While the alarm goes off, a Disarm that had no answer or wasn't sent leaves Disarm as the key, not "Check again". Times are seconds since the tap
/// on that first Disarm.
@Suite("While the alarm goes off, Disarm is a key again at once after one without an answer, and only a tap sends")
struct DisarmAgainTests {
    typealias Home = AlarmStepHome
    private static let words: [Bool: String] = [true: "No answer from the alarm", false: "Disarm wasn't sent"]

    /// A Disarm tapped at 0 that ended at 30: it left at 2 and had no answer, or it was never sent.
    private func ended(_ state: String = "triggered", sent: Bool) throws -> (home: Home, step: Home.Step) {
        let home = Home(state), step = try home.begin("disarm")
        if sent { try home.claim(step, at: 2) }
        home.seconds = 30
        #expect(try home.store.finishAlarmStep(expectedScope: Home.scope, operationID: step.operation.id, end: sent ? .noAnswer : .notSent, now: home.date) != nil)
        return (home, step)
    }
    /// A tap on this card's Disarm. The new command.
    private func tap(_ home: Home, on card: AlarmSnapshot, at seconds: TimeInterval) throws -> AlarmOperation? {
        try home.store.beginAlarmOperation(expectedScope: card.requestScope, expectedRevision: card.alarmRevision, entityID: Home.panel,
                                           action: "disarm", now: home.tap.addingTimeInterval(seconds))?.alarmOperation
    }
    private func hasDisarm(_ card: AlarmSnapshot) -> Bool {
        card.disarmAgain == true && card.actions == [.disarm] && card.alarmKeyTitle(for: "disarm") == nil && card.disarmDimmed != true && !card.commandPending
    }
    private func checksAgain(_ card: AlarmSnapshot) -> Bool { card.disarmAgain == nil && card.alarmKeyTitle(for: "disarm") == AlarmKeyText.checkAgain }

    @Test("The card has Disarm at once and still says what happened; one tap is one Disarm, a second on the same picture none", arguments: [true, false])
    func atOnce(sent: Bool) throws {
        let (home, step) = try ended(sent: sent), card = try home.card()
        #expect(hasDisarm(card) && card.tone == .triggered)
        #expect(card.railDetail == Self.words[sent] && card.railDetailSpoken == Self.words[sent])
        #expect(home.sends.isEmpty)
        let next = try #require(try tap(home, on: card, at: 30.1))
        #expect(next.action == "disarm" && next.pending && next.id != step.operation.id && next.dispatchedAt == nil)
        #expect((next.afterUnanswered == true) == sent)
        #expect(try tap(home, on: card, at: 30.2) == nil)
        #expect(try home.record()?.id == next.id && home.sends.isEmpty)
    }

    @Test("In any other state it is \"Check again\" as before", arguments: ["armed_home", "armed_away", "arming", "pending"], [true, false])
    func onlyWhileItGoesOff(state: String, sent: Bool) throws {
        let card = try ended(state, sent: sent).home.card()
        #expect(checksAgain(card))
    }

    @Test("A reading that comes by itself brings it when the alarm goes off and takes it back after that; the first Disarm's record stays")
    func byItself() throws {
        let (home, step) = try ended("armed_away", sent: true)
        #expect(checksAgain(try home.card()))
        home.seconds = 41
        #expect(try home.settle(step, "triggered", requestedAt: 40) == false)
        #expect(hasDisarm(try home.card()))
        home.seconds = 51
        #expect(try home.settle(step, "armed_away", requestedAt: 50) == false)
        #expect(checksAgain(try home.card()))
        #expect(try home.record()?.id == step.operation.id && home.sends.isEmpty)
    }

    @Test("The alarm can't be reached: no Disarm, as before", arguments: [true, false])
    func unreachable(sent: Bool) throws {
        let (home, _) = try ended(sent: sent)
        home.seconds = 40
        _ = try #require(try home.store.merge([:], expectedScope: Home.scope, failures: [Home.panel: "Can't reach home"], checkedAt: home.date))
        let card = try home.card()
        #expect(card.disarmAgain == nil && card.actions.isEmpty)
    }

    @Test("iOS stopped its task: the picture planned for the limit has Disarm, and the first tap on it counts. In another state its number has changed",
          arguments: ["triggered", "armed_away"])
    func atTheLimit(state: String) throws {
        let home = Home(state), step = try home.begin("disarm"), goesOff = state == "triggered"
        try home.claim(step, at: 2)
        home.seconds = 91
        let card = try home.card()
        #expect(try home.record()?.pending == true)
        #expect(goesOff ? hasDisarm(card) : checksAgain(card))
        home.seconds = 92
        _ = try home.store.expireAlarmOperation(now: home.date)     // the key's action does this first
        let next = try tap(home, on: card, at: 92)
        #expect((next != nil) == goesOff && next?.afterUnanswered == (goesOff ? true : nil))
        #expect(home.sends.isEmpty)
    }

    /// The price of that number (main's to accept): the picture from before, "Working…", carries it too.
    @Test("A tap on the older picture that still says Working: none goes out in the first 90 s; later, and only while it goes off, one more does, and never a third",
          arguments: ["triggered", "armed_away"], [60.0, 92])
    func olderPicture(state: String, seconds: TimeInterval) async throws {
        let home = Home(state, fault: .cancelledDuringLooks)        // iOS stops the first one's task once it has left
        #expect(try await home.run(try home.begin("disarm")) == false)
        #expect(try home.sends.count == 1 && home.record()?.pending == true)
        let working = try home.card()
        #expect(working.alarmKeyTitle(for: "disarm") == AlarmKeyText.working)
        home.fault = .stays(state)
        home.nextTap(after: seconds - home.seconds)
        let counts = state == "triggered" && seconds > 90
        _ = try home.store.expireAlarmOperation(now: home.date)     // the key's action does this first
        let started = try home.store.beginAlarmOperation(expectedScope: working.requestScope, expectedRevision: working.alarmRevision, entityID: Home.panel,
                                                         action: "disarm", now: home.date)
        #expect((started != nil) == counts)
        if let started, let operation = started.alarmOperation { _ = try await home.run(Home.Step(started: started, operation: operation)) }
        #expect(home.sends.count == (counts ? 2 : 1))
        // Once more on the same picture: it was written over by the second one's number.
        #expect(try home.store.beginAlarmOperation(expectedScope: working.requestScope, expectedRevision: working.alarmRevision, entityID: Home.panel,
                                                   action: "disarm", now: home.date) == nil)
        #expect(home.sends.count == (counts ? 2 : 1))
    }

    @Test("While the first one runs a tap sends nothing", arguments: [5.0, 12, 60])
    func whileItRuns(seconds: TimeInterval) throws {
        let home = Home("triggered"), step = try home.begin("disarm")
        try home.claim(step, at: 2)
        home.seconds = seconds
        let card = try home.card()
        #expect(card.disarmAgain == nil && card.alarmKeyTitle(for: "disarm") == AlarmKeyText.working)
        #expect(try tap(home, on: card, at: seconds) == nil)
    }

    @Test("The second one reads first: already off, nothing is sent; still going off, it is sent once", arguments: [true, false])
    func readsFirst(isOff: Bool) async throws {
        let home = Home("triggered", fault: .deliveryUnknown)
        #expect(try await home.run(try home.begin("disarm")) == false)
        #expect(try home.sends.count == 1 && hasDisarm(home.card()))
        home.fault = .none
        home.nextTap(after: 1)
        if isOff { home.turns("disarmed") }
        #expect(try await home.run(try home.begin("disarm")))
        #expect(home.sends.count == (isOff ? 1 : 2))
        #expect(try home.record() == nil && home.card().commandFeedback == nil)
    }

    @Test("Turned off and armed again elsewhere since that card: nothing is sent, the card says it is armed, and Disarm rests 8 s; in an entry or exit delay it is live",
          arguments: ["armed_home", "armed_away", "armed_night", "arming", "pending"])
    func armedAgain(state: String) async throws {
        let home = Home("triggered", fault: .deliveryUnknown)
        #expect(try await home.run(try home.begin("disarm")) == false)
        home.fault = .none
        home.nextTap(after: 1)
        let second = try home.begin("disarm")
        home.turns(state)
        #expect(try await home.run(second) == false)
        #expect(home.sends.count == 1, "only the first one")
        let card = try home.card()
        #expect(try home.record() == nil && card.stateWord == statusFor(state).title && card.actions == [.disarm] && card.commandFeedback == nil)
        let rests = state != "pending", ended = home.seconds
        #expect(try home.store.snapshot().disarmRests(at: home.date) == rests)
        if rests { for seconds in [0.5, 3, 7.9] { #expect(try tap(home, on: card, at: ended + seconds) == nil) } }
        #expect(try tap(home, on: card, at: ended + (rests ? 8 : 0.5)) != nil, "an ordinary Disarm again")
    }

    @Test("The store has read it armed already, the siren's card is still on screen: a tap there sends nothing either, and Disarm rests 8 s",
          arguments: [true, false])
    func armedInTheStore(sent: Bool) async throws {
        let (home, _) = try ended(sent: sent), card = try home.card()
        #expect(hasDisarm(card))
        home.nextTap(after: 1)
        try home.read("armed_away", at: 0)
        #expect(try checksAgain(home.card()) && home.card().alarmRevision == card.alarmRevision)
        home.turns("armed_away")
        let started = try #require(try home.store.beginAlarmOperation(expectedScope: card.requestScope, expectedRevision: card.alarmRevision, entityID: Home.panel,
                                                                      action: "disarm", now: home.date))
        let operation = try #require(started.alarmOperation)
        #expect(try await home.run(Home.Step(started: started, operation: operation)) == false)
        #expect(home.sends.isEmpty)
        let after = try home.card(), over = home.seconds
        #expect(try home.record() == nil && after.stateWord == "Armed away")
        #expect(try tap(home, on: after, at: over + 7.9) == nil)
        #expect(try tap(home, on: after, at: over + 8) != nil)
    }

    @Test("After a good \"Check again\" it is an ordinary Disarm: it goes out to the armed alarm")
    func ordinaryAfterTheCheck() async throws {
        let (home, step) = try ended(sent: true), checked = home.date.addingTimeInterval(1)
        try home.store.recheckDisarm(now: checked)
        #expect(try home.store.settleAlarmStep(expectedScope: Home.scope, operationID: step.operation.id, reading: ArmHoldHome.reading(Home.panel, "armed_away", at: 31),
                                               requestedAt: checked, now: checked) != nil)
        home.nextTap(after: 10)
        home.turns("armed_away")
        let next = try home.begin("disarm")
        #expect(next.operation.onlyGoingOff == nil && next.operation.afterUnanswered == true)
        #expect(try await home.run(next))
        #expect(home.sends.count == 1)
    }

    @Test("The siren ends that rest")
    func armedAgainAndSiren() async throws {
        let home = Home("triggered", fault: .deliveryUnknown)
        _ = try await home.run(try home.begin("disarm"))
        home.fault = .none
        home.nextTap(after: 1)
        let second = try home.begin("disarm")
        home.turns("armed_away")
        _ = try await home.run(second)
        try home.read("triggered", at: home.seconds + 1)
        #expect(try tap(home, on: try home.card(), at: home.seconds + 0.1) != nil)
    }

    @Test("An ordinary Disarm still goes out to an armed alarm, also if it went off when it was tapped", arguments: ["armed_away", "triggered"])
    func ordinary(drawn: String) async throws {
        let home = Home(drawn), step = try home.begin("disarm")
        #expect(step.operation.onlyGoingOff == nil)
        home.turns("armed_away")
        #expect(try await home.run(step))
        #expect(home.sends.count == 1)
    }

    @Test("The picture planned for the limit: the first tap on Lock or Unlock counts at once while the alarm goes off, otherwise only on the next card",
          arguments: ["lock", "unlock"], ["triggered", "armed_away"])
    func doorKeyAtTheLimit(action: String, state: String) throws {
        let home = ArmHoldHome(), door = ArmHoldHome.lock
        home.set(ArmHoldHome.panel, state)
        home.set(door, action == "lock" ? "unlocked" : "locked")
        try home.draw(at: -600)
        let id = try #require(try home.tap("disarm", at: 0))
        #expect(try home.store.claimLockStepDispatch(expectedScope: "fixture", operationID: id, now: ArmHoldHome.at(1)) == .claimed)
        try home.draw(at: 2)
        let planned = try #require(home.cards.last)
        #expect(planned.at == ArmHoldHome.at(alarmStepLimit + 1) && planned.card.doorAction?.rawValue == action)
        _ = try home.store.expireAlarmOperation(now: ArmHoldHome.at(92))        // the key's action does this first
        let begun = try home.store.beginAlarmOperation(expectedScope: planned.card.requestScope, expectedRevision: planned.card.alarmRevision, entityID: door,
                                                       action: action, now: ArmHoldHome.at(92))
        #expect((begun?.alarmOperation?.action == action) == (state == "triggered"))
    }

    @Test("A refused Disarm keeps \"Try again\", and an Arm without an answer has no Disarm of this kind")
    func others() throws {
        let home = Home("triggered"), step = try home.begin("disarm")
        try home.claim(step, at: 2)
        home.seconds = 3
        _ = try #require(try home.store.finishAlarmStep(expectedScope: Home.scope, operationID: step.operation.id, end: .failed("Home Assistant replied 400"), now: home.date))
        #expect(try home.card().disarmAgain == nil && home.card().alarmKeyTitle(for: "disarm") == AlarmKeyText.tryAgain)
        let other = Home("disarmed"), arm = try other.begin("armAway")
        try other.claim(arm, at: 2)
        _ = try #require(try other.store.finishAlarmStep(expectedScope: Home.scope, operationID: arm.operation.id, end: .noAnswer, now: other.tap.addingTimeInterval(30)))
        try other.read("triggered", at: 31)
        #expect(try other.card().disarmAgain == nil)
    }

    @Test("The card draws it as its own Disarm, and no \"Check again\" stands in that place")
    func drawn() throws {
        let view = try CpWidgetRefreshArrowTests.source("Shared/AlarmBeaconView.swift")
        #expect(view.contains("snap.operation?.action == action.rawValue, snap.disarmAgain != true {"))
        #expect(try CpWidgetRefreshArrowTests.source("HearthKit/Sources/HearthKit/KeyHold.swift").contains("guard card.disarmAgain != true, let operation = card.operation,"))
    }
}
