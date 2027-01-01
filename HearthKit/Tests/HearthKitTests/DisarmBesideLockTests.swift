import Foundation
import Testing
@testable import HearthKit

private typealias Home = ArmHoldHome

/// A Disarm takes the card over from a running Lock or Unlock. So its key is bright and available there, and dimmed only while it rests.
@Suite("Disarm beside a running Lock or Unlock is drawn as what it is: a key that takes a tap")
struct DisarmBesideLockTests {
    /// The front door's key was tapped at 0, and the card of the running step is drawn at 9. `alarm`: as the cards before it had it.
    private func running(_ action: String, alarm: String) throws -> Home {
        let home = Home()
        home.set(Home.panel, alarm)
        home.set(Home.lock, action == "lock" ? "unlocked" : "locked")
        try home.draw(at: -600)
        try home.draw(at: -1)
        let id = try #require(try home.tap(action, at: 0, on: Home.lock))
        #expect(try home.store.claimLockStepDispatch(expectedScope: "fixture", operationID: id, now: Home.at(0.125)) == .claimed)
        try home.draw(at: 9)
        #expect(home.card.lockProgress != nil && home.card.commandPending && home.card.actions.isEmpty)
        return home
    }

    @Test("Bright on every picture of the running step, armed or arming, in the entry delay and with the siren on; one tap is one Disarm",
          arguments: ["lock", "unlock"], ["armed_home", "armed_away", "arming", "pending", "triggered"])
    func bright(action: String, alarm: String) throws {
        let home = try running(action, alarm: alarm)
        #expect(home.card.disarmStays == true && home.cards.allSatisfy { $0.card.disarmDimmed != true })
        let disarm = try #require(try home.tap("disarm", at: 9.5))
        #expect(try home.tap("disarm", at: 10) == nil)
        #expect(try home.store.snapshot().alarmOperation?.id == disarm)
    }

    @Test("It rests in the place of an Arm key also there: dimmed for 8 s, then bright by a picture of the same timeline", arguments: ["lock", "unlock"])
    func rests(action: String) throws {
        let home = try armedMeanwhile("armed_away", action), end = Home.at(8)
        #expect(home.cards.allSatisfy { ($0.card.disarmDimmed == true) == ($0.at < end) })
        #expect(home.cards.contains { $0.at == end })
        for seconds in [0.1, 4, 7.9] { #expect(try home.tap("disarm", at: seconds) == nil) }
        #expect(try home.tap("disarm", at: 8) != nil)
    }

    @Test("In the entry delay and with the siren on it doesn't rest there either", arguments: ["pending", "triggered"])
    func urgent(alarm: String) throws {
        let home = try armedMeanwhile(alarm, "lock")
        #expect(home.card.disarmStays == true && home.cards.allSatisfy { $0.card.disarmDimmed != true })
        #expect(try home.tap("disarm", at: 0.1) != nil)
    }

    /// The Arm keys stood on the card. The alarm was read in this state at -2, the front door's key was tapped at -1 on the old card, and the card
    /// of the running step, the first with Disarm, is drawn at 0.
    private func armedMeanwhile(_ alarm: String, _ action: String) throws -> Home {
        let home = Home()
        home.set(Home.lock, action == "lock" ? "unlocked" : "locked")
        try home.draw(at: -600)
        #expect(home.card.actions == [.armHome, .armAway])
        _ = try #require(try home.store.merge([Home.panel: Home.reading(Home.panel, alarm, at: -2)], expectedScope: "fixture", checkedAt: Home.at(-2)))
        #expect(try home.tap(action, at: -1, on: Home.lock) != nil)
        try home.draw(at: 0)
        #expect(home.card.lockProgress != nil && home.card.disarmStays == true)
        return home
    }

    @Test("A rest that runs when the front door's key is tapped goes on and doesn't begin anew", arguments: ["lock", "unlock"])
    func restGoesOn(action: String) throws {
        let home = Home()
        home.set(Home.lock, action == "lock" ? "unlocked" : "locked")
        try home.draw(at: -600)
        home.set(Home.panel, "armed_away")
        try home.draw(at: 0)
        #expect(home.card.actions == [.disarm] && home.card.disarmDimmed == true)
        #expect(try home.tap(action, at: 2, on: Home.lock) != nil)
        try home.draw(at: 3)
        #expect(home.card.disarmStays == true && home.cards.allSatisfy { ($0.card.disarmDimmed == true) == ($0.at < Home.at(8)) })
        #expect(try home.tap("disarm", at: 7.9) == nil)
        #expect(try home.tap("disarm", at: 8) != nil)
    }

    @Test("Not beside an Arm or a Disarm of the card's own, and not with the alarm off", arguments: ["armHome", "disarm", "lock", "unlock"])
    func notThere(action: String) throws {
        let home = Home(), isDoor = LockAction(rawValue: action) != nil
        home.set(Home.panel, action == "disarm" ? "armed_home" : "disarmed")
        home.set(Home.lock, action == "lock" ? "unlocked" : "locked")
        try home.draw(at: -600)
        #expect(try home.tap(action, at: 0, on: isDoor ? Home.lock : Home.panel) != nil)
        try home.draw(at: 1)
        #expect(home.card.commandPending && home.card.disarmStays == nil)
    }

    /// The view isn't in this package, so its text is looked at.
    @Test("The view dims it only while it rests; every other key that isn't the pressed one is dimmed as before")
    func look() throws {
        let card = try CpWidgetRefreshArrowTests.source("Shared/AlarmBeaconView.swift")
        let words = card.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        #expect(words.contains("sendingKey(action, held: action == .disarm && snap.disarmStays == true ? snap.disarmDimmed == true "
                               + ": snap.alarmKeyTitle(for: action.rawValue) == nil)"))
    }
}
