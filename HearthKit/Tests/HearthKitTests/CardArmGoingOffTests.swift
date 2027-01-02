import Foundation
import Testing
@testable import HearthKit

/// QA-463: the alarm goes off soon after the card's own Arm. The Arm's wait ends with the first look that says so.
@Suite("The alarm goes off right after the card's Arm: its Disarm works at once")
struct CardArmGoingOffTests {
    typealias Home = AlarmStepHome

    /// Taps the card's Disarm and lets it work.
    private func disarm(_ home: Home) async throws {
        home.fault = .none
        #expect(try await home.run(try home.begin("disarm")))
        #expect(try home.record() == nil)
    }

    @Test("The first look ends the Arm without a word about it, and one Disarm goes out", arguments: ["armHome", "armAway"])
    func ends(action: String) async throws {
        let home = Home("disarmed", fault: .stays("triggered"))
        // The Arm's request is over before any look: once the home has answered it, it can't arrive after the Disarm.
        home.onLook = { [unowned home] _ in #expect(home.events.contains("answered")) }
        #expect(try await home.run(try home.begin(action)) == false)
        #expect(home.sends.count == 1 && home.looksAfterSend == 1 && home.redraws == 1)
        #expect(try home.record() == nil)
        let card = try home.card()
        #expect(card.actions == [.disarm] && !card.commandPending && card.commandFeedback == nil && card.disarmDimmed != true)
        try await disarm(home)
        #expect(home.sends.count == 2)
    }

    @Test("\"pending\" after \"arming\", with no armed reading between: it may still be the exit delay, so Disarm works once its rest is over", arguments: ["armHome", "armAway"])
    func pendingAfterArming(action: String) async throws {
        let home = Home("disarmed", fault: .armingFor(600))
        #expect(try await home.run(try home.begin(action)))
        #expect(home.looksAfterSend == 1 && home.sends.count == 1)
        let end = home.date
        home.turns("pending")
        try home.read("pending", at: home.seconds + 1)
        let context = try home.store.snapshot()
        #expect(context.disarmRests(at: end.addingTimeInterval(7.9)) && !context.disarmRests(at: end.addingTimeInterval(8)))
        home.seconds += 8
        try await disarm(home)
        #expect(home.sends.count == 2)
    }

    @Test("The entry delay after an armed reading, or the siren, also right after \"arming\": Disarm works at once, within its rest",
          arguments: [("armed_away", "pending"), ("armed_away", "triggered"), ("arming", "triggered")])
    func entryDelay(first: String, then: String) async throws {
        let home = Home("disarmed", fault: first == "arming" ? .armingFor(600) : .none)
        #expect(try await home.run(try home.begin("armAway")))
        #expect(try home.store.snapshot().disarmRests(at: home.date))
        home.turns(then)
        try home.read(then, at: home.seconds + 1)
        #expect(try home.record() == nil && !home.store.snapshot().disarmRests(at: home.date))
        let card = try home.card()
        #expect(card.actions == [.disarm] && !card.commandPending && card.disarmDimmed != true)
        try await disarm(home)
        #expect(home.sends.count == 2)
    }

    @Test("Nothing else does: otherwise all ten looks come, as before", arguments: ["pending", "disarmed"])
    func others(state: String) async throws {
        let home = Home("disarmed", fault: .stays(state))
        #expect(try await home.run(try home.begin("armHome")) == false)
        #expect(home.looksAfterSend == 10 && home.sends.count == 1)
        #expect(try home.record()?.pending == false)
    }

    @Test("Already going off before the Arm: nothing is sent, and it ends as before")
    func before() async throws {
        let home = Home("triggered")
        #expect(try await home.run(try home.begin("armHome")) == false)
        #expect(home.sends.isEmpty)
        #expect(try home.record()?.pending == false)
    }

    @Test("The siren never ends the Disarm that is to stop it")
    func disarmGoesOn() async throws {
        let home = Home("triggered", fault: .stays("triggered"))
        #expect(try await home.run(try home.begin("disarm")) == false)
        #expect(home.looksAfterSend == 10 && home.sends.count == 1)
    }

    /// The one case in which an Arm can still arrive after the Disarm: the home never answered it. Nothing is sent by itself
    /// then; the card shows the armed alarm with its next reading, and a Disarm that works.
    @Test("An Arm without an answer that arrives after the Disarm: the card shows it, and only a new tap disarms again")
    func arrivesLate() async throws {
        let home = Home("disarmed", fault: .deliveryUnknownThen("triggered"))
        #expect(try await home.run(try home.begin("armAway")) == false)
        #expect(try home.record() == nil)
        try await disarm(home)
        #expect(home.sends.count == 2)
        try home.read("armed_away", at: 8)
        let card = try home.card()
        #expect(card.actions == [.disarm] && !card.commandPending && card.disarmDimmed != true)
        #expect(home.sends.count == 2)
        #expect(try home.begin("disarm").operation.pending)
    }

    @Test("iOS stopped the Arm's task: the card's own reading ends it, but not while its request may still be on its way")
    func ownReading() throws {
        let home = Home("disarmed"), step = try home.begin("armHome")
        try home.claim(step, at: 1)
        #expect(try !home.settle(step, "triggered", requestedAt: 7))
        #expect(try home.record()?.pending == true)
        #expect(try home.settle(step, "triggered", requestedAt: 1 + alarmArmingSettlesAfter))
        #expect(try home.record() == nil)
    }

    /// `seconds`: when that reading is asked for, from the tap.
    @Test("It ends an Arm that still ran: Disarm on the card drawn meanwhile sends nothing, on the new card it works",
          arguments: [("armed_away", 6.0), ("arming", 6.0)])
    func ownReadingBehindOldCard(state: String, seconds: TimeInterval) throws {
        let home = ArmHoldHome(), panel = ArmHoldHome.panel, scope = "fixture"
        try home.draw(at: -600)
        let arm = try #require(try home.tap("armAway", at: 0))
        #expect(try home.store.claimLockStepDispatch(expectedScope: scope, operationID: arm, now: ArmHoldHome.at(0.4)) == .claimed)
        _ = try #require(try home.store.observeAlarmOperation(expectedScope: scope, operationID: arm, reading: ArmHoldHome.reading(panel, "arming", at: 3)))
        try home.draw(at: 4)
        #expect(home.card.commandPending)
        _ = try #require(try home.store.settleAlarmStep(expectedScope: scope, operationID: arm,
            reading: ArmHoldHome.reading(panel, state, at: seconds), requestedAt: ArmHoldHome.at(seconds), now: ArmHoldHome.at(seconds)))
        #expect(try home.store.snapshot().alarmOperation == nil)
        // No new card was drawn.
        #expect(try home.tap("disarm", at: seconds + 0.5) == nil)
        home.set(panel, state)
        try home.draw(at: seconds + 1)
        #expect(home.card.actions == [.disarm])
        #expect(try home.tap("disarm", at: seconds + 10) != nil)
    }

    /// Seconds count from the card that has Disarm beside the Arm without an answer.
    @Test("A late answer to an Arm, or the siren: the Disarm on the card from before it works, once, but not in its 8 s; Arm never does",
          arguments: [("pending", "triggered"), ("armed_home", "triggered"), ("armed_home", "armed_away"), ("armed_home", "arming")])
    func lateAnswerBehindOldCard(state: String, late: String) throws {
        let home = ArmHoldHome(), panel = ArmHoldHome.panel, scope = "fixture"
        try home.draw(at: -600)
        let arm = try #require(try home.tap("armAway", at: -60))
        #expect(try home.store.claimLockStepDispatch(expectedScope: scope, operationID: arm, now: ArmHoldHome.at(-59)) == .claimed)
        _ = try #require(try home.store.finishAlarmStep(expectedScope: scope, operationID: arm, end: .noAnswer, now: ArmHoldHome.at(-40)))
        try home.draw(at: -39)
        home.set(panel, state)
        try home.draw(at: 0)
        #expect(home.card.actions == [.disarm] && home.card.alarmKeyTitle(for: "disarm") == nil)
        _ = try #require(try home.store.settleAlarmStep(expectedScope: scope, operationID: arm,
            reading: ArmHoldHome.reading(panel, late, at: 3), requestedAt: ArmHoldHome.at(3), now: ArmHoldHome.at(3)))
        #expect(try home.store.snapshot().alarmOperation == nil)
        // No new card was drawn.
        #expect(try home.tap("armAway", at: 3.5) == nil)
        if late != "triggered" { #expect(try home.tap("disarm", at: 7.9) == nil) }
        #expect(try home.tap("disarm", at: late == "triggered" ? 4 : 8) != nil)
        #expect(try home.tap("disarm", at: 8.5) == nil)
    }

    @Test("In the entry delay the alarm is read again 15 s and 65 s after the Arm's end, until it says something else")
    func readsAgain() async throws {
        let home = Home("disarmed", fault: .armingFor(600))
        _ = try await home.run(try home.begin("armAway"))
        let end = home.seconds
        try home.read("pending", at: end)
        func next(_ seconds: TimeInterval) throws -> TimeInterval? {
            alarmProgressTimeline(try home.store.snapshot(), now: home.tap.addingTimeInterval(end + seconds)).reloadAt?
                .timeIntervalSince(home.tap.addingTimeInterval(end))
        }
        #expect(try next(0) == 15)
        try home.read("pending", at: end + 15)
        #expect(try next(15) == 65)
        #expect(try next(65) == nil && next(-600) == nil)
        try home.read("triggered", at: end + 16)
        #expect(try next(16) == nil)
    }

    @Test("Its timed notice goes with that look, and nothing is told")
    func notice() async throws {
        let home = Home("disarmed", fault: .stays("triggered"), tap: .now)
        #expect(try await home.run(try home.begin("armHome", owesNotice: true)) == false)
        #expect(home.noticeWaitedAtSend == [true])
        #expect(home.looksAfterSend == 1, "with the first look, not after the last")
        #expect(home.phone.silent)
        #expect(try home.store.snapshot().armNotices.isEmpty)
    }
}
