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

    @Test("The entry delay after \"arming\" ends it too: the armed alarm came and went between two looks", arguments: ["armHome", "armAway"])
    func entryDelay(action: String) async throws {
        let home = Home("disarmed", fault: .armingThen("pending"))
        #expect(try await home.run(try home.begin(action)) == false)
        #expect(home.looksAfterSend == 3 && home.sends.count == 1)
        #expect(try home.record() == nil)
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

    @Test("Its timed notice goes with that look, and nothing is told")
    func notice() async throws {
        let home = Home("disarmed", fault: .stays("triggered"), tap: .now)
        #expect(try await home.run(try home.begin("armHome", owesNotice: true)) == false)
        #expect(home.noticeWaitedAtSend == [true])
        #expect(home.phone.silent)
        #expect(try home.store.snapshot().armNotices.isEmpty)
    }
}
