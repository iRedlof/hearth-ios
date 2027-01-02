import Foundation
import Testing
@testable import HearthKit

/// Disarm in the place of "Check again", of an Arm key, or of "Settings" and "Sign in" rests 8 s from the hand-over: a tap meant for
/// the key before it sends nothing. In the entry delay and while the alarm is triggered it is live at once.
/// Times are seconds since the card with Disarm was handed over, unless a test says otherwise.
@Suite("Disarm in the place of Check again, Arm or Settings waits 8 s, but never in the entry delay or while the alarm is triggered")
struct DisarmRestTests {
    private static let panel = ArmHoldHome.panel, scope = "fixture", rest: TimeInterval = 8
    private static func at(_ seconds: TimeInterval) -> Date { ArmHoldHome.at(seconds) }

    /// Armed; the last card a minute ago couldn't read the home and shows "Check again" alone.
    private func unread() throws -> ArmHoldHome {
        let home = ArmHoldHome()
        home.set(Self.panel, "armed_home")
        try home.draw(at: -600)
        try home.draw(at: -60, unreachable: true)
        #expect(home.card.actionSlots.isEmpty && home.card.error != nil)
        return home
    }

    /// This card's `action` ended so a minute ago; its key says "Check again".
    private func ended(_ action: String, _ end: AlarmStepEnd) throws -> ArmHoldHome {
        let home = ArmHoldHome()
        home.set(Self.panel, action == "disarm" ? "armed_home" : "disarmed")
        try home.draw(at: -600)
        let id = try #require(try home.tap(action, at: -120))
        if end == .noAnswer {
            #expect(try home.store.claimLockStepDispatch(expectedScope: Self.scope, operationID: id, now: Self.at(-119)) == .claimed)
        }
        _ = try #require(try home.store.finishAlarmStep(expectedScope: Self.scope, operationID: id, end: end, now: Self.at(-100)))
        try home.draw(at: -60)
        #expect(home.card.alarmKeyTitle(for: action) == AlarmKeyText.checkAgain)
        return home
    }

    /// Another program of Hearth's reads the panel; no card is handed over.
    private func read(_ home: ArmHoldHome, _ state: String, at seconds: TimeInterval) throws {
        _ = try #require(try home.store.merge([Self.panel: ArmHoldHome.reading(Self.panel, state, at: seconds)],
                                              expectedScope: Self.scope, checkedAt: Self.at(seconds)))
    }

    private func rests(_ home: ArmHoldHome, from start: TimeInterval = 0) throws {
        #expect(home.card.actions == [.disarm] && home.card.disarmDimmed == true)
        #expect(try home.tap("disarm", at: start + 0.4) == nil)
        #expect(try home.tap("disarm", at: start + Self.rest - 0.1) == nil)
        #expect(try home.tap("disarm", at: start + Self.rest) != nil)
    }

    // MARK: Every Check again in Disarm's place

    @Test("After a card that couldn't read the home, armed or in the exit delay", arguments: ["armed_home", "armed_away", "armed_night", "arming"])
    func afterFailedReading(state: String) throws {
        let home = try unread()
        home.set(Self.panel, state)
        try home.draw(at: 0)
        try rests(home)
    }

    @Test("After an Arm that wasn't sent or had no answer, armed all the same", arguments: [AlarmStepEnd.notSent, .noAnswer], ["armHome", "armAway"])
    func afterArm(end: AlarmStepEnd, action: String) throws {
        let home = try ended(action, end)
        home.set(Self.panel, "armed_away")
        if end == .noAnswer, let id = home.card.operation?.id {
            _ = try home.store.settleAlarmStep(expectedScope: Self.scope, operationID: id,
                                               reading: ArmHoldHome.reading(Self.panel, "armed_away", at: 0), requestedAt: Self.at(0), now: Self.at(0))
        }
        try home.draw(at: 0)
        #expect(home.card.alarmKeyTitle(for: "disarm") == nil)
        try rests(home)
    }

    /// The front door's command takes the record's place; the card then has the alarm's keys again.
    @Test("After a Disarm that had no answer: a real Disarm goes out once the 8 s are over, also within the minute after the first")
    func afterUnansweredDisarm() throws {
        let home = ArmHoldHome()
        home.set(Self.panel, "armed_home"); home.set(ArmHoldHome.lock, "unlocked")
        try home.draw(at: -600)
        let id = try #require(try home.tap("disarm", at: -40))
        #expect(try home.store.claimLockStepDispatch(expectedScope: Self.scope, operationID: id, now: Self.at(-39)) == .claimed)
        _ = try #require(try home.store.finishAlarmStep(expectedScope: Self.scope, operationID: id, end: .noAnswer, now: Self.at(-20)))
        try home.draw(at: -19)
        #expect(home.card.alarmKeyTitle(for: "disarm") == AlarmKeyText.checkAgain)
        let door = try #require(try home.tap("lock", at: -10, on: ArmHoldHome.lock))
        home.set(ArmHoldHome.lock, "locked")
        try home.end(door)
        try home.draw(at: 0)
        try rests(home)
    }

    @Test("While a garage command runs, Disarm that comes back waits too")
    func garageRuns() throws {
        let home = ArmHoldHome()
        home.set(Self.panel, "armed_home"); home.set(ArmHoldHome.garage, "open")
        try home.draw(at: -600)
        let revision = try #require(home.card.garage).actionRevision
        try home.draw(at: -60, unreachable: true)
        #expect(home.card.actionSlots.isEmpty)
        _ = try #require(try home.store.beginDoorOperation(expectedScope: Self.scope, expectedRevision: revision, entityID: ArmHoldHome.garage,
                                                           action: "close", now: Self.at(-1)))
        try home.draw(at: 0)
        #expect(home.card.garage?.progress != nil)
        try rests(home)
    }

    // MARK: In Arm's place, whoever armed

    /// The card shows the Arm keys; `refused`: after an Arm the home refused, so one of them says "Try again".
    private func disarmed(refused: Bool = false) throws -> ArmHoldHome {
        let home = ArmHoldHome()
        try home.draw(at: -600)
        if refused {
            let id = try #require(try home.tap("armHome", at: -100))
            _ = try #require(try home.store.finishAlarmStep(expectedScope: Self.scope, operationID: id, end: .failed("x"), now: Self.at(-99)))
            try home.draw(at: -98)
            #expect(home.card.alarmKeyTitle(for: "armHome") == AlarmKeyText.tryAgain)
        }
        #expect(home.card.actions == [.armHome, .armAway])
        return home
    }

    @Test("Armed elsewhere: Disarm comes where an Arm key or its Try again stood, and waits", arguments: ["armed_home", "armed_away", "armed_night", "arming"],
          [false, true])
    func armedElsewhere(state: String, refused: Bool) throws {
        let home = try disarmed(refused: refused)
        home.set(Self.panel, state)
        try home.draw(at: 0)
        #expect(home.cards.contains { $0.at == Self.at(Self.rest) && $0.card.disarmDimmed != true })
        try rests(home)
    }

    @Test("It waits once: the same Disarm drawn again, or armed after the exit delay, doesn't begin it again")
    func armedElsewhereOnce() throws {
        let home = try disarmed()
        home.set(Self.panel, "arming")
        try home.draw(at: 0)
        home.set(Self.panel, "armed_away")
        try home.draw(at: 3)
        #expect(home.card.disarmDimmed == true)
        #expect(try home.tap("disarm", at: 7.9) == nil)
        try home.draw(at: 20)
        #expect(home.card.disarmDimmed != true)
        #expect(try home.tap("disarm", at: 20.1) != nil)
    }

    @Test("After a slow read it counts from when the card with Disarm is handed over")
    func armedElsewhereSlowRead() throws {
        let home = try disarmed()
        home.set(Self.panel, "armed_away")
        try home.draw(at: 0, handedOver: 12)
        try rests(home, from: 12)
    }

    @Test("The entry delay or the siren on a card with the Arm keys: Disarm is live and bright at once", arguments: ["pending", "triggered"], [false, true])
    func urgentInArmsPlace(state: String, refused: Bool) throws {
        let home = try disarmed(refused: refused)
        home.set(Self.panel, state)
        try home.draw(at: 0)
        #expect(home.card.actions == [.disarm] && home.cards.allSatisfy { $0.card.disarmDimmed != true })
        #expect(try home.tap("disarm", at: 0.1) != nil)
    }

    @Test("Armed elsewhere, then the entry delay or the siren within the 8 s: a newer reading is enough for the tap", arguments: ["pending", "triggered"])
    func urgentAfterArmedElsewhere(state: String) throws {
        let home = try disarmed()
        home.set(Self.panel, "armed_away")
        try home.draw(at: 0)
        #expect(try home.tap("disarm", at: 1) == nil)
        try read(home, state, at: 2)
        #expect(try home.tap("disarm", at: 2.1) != nil)
    }

    // MARK: A panel that says "pending" for its exit delay

    /// This phone's own Arm went out at -5 and has ended at -1; the panel has said only `says` since. The card with Disarm at 0.
    private func ownArm(_ end: AlarmStepEnd, says: String = "pending", sent: Bool = true) throws -> ArmHoldHome {
        let home = try disarmed(), id = try #require(try home.tap("armAway", at: -6))
        if sent { #expect(try home.store.claimLockStepDispatch(expectedScope: Self.scope, operationID: id, now: Self.at(-5)) == .claimed) }
        #expect(try home.tap("disarm", at: -4.8) == nil)        // the double tap: the Arm runs
        _ = try #require(try home.store.observeAlarmOperation(expectedScope: Self.scope, operationID: id, reading: ArmHoldHome.reading(Self.panel, says, at: -4)))
        _ = try #require(try home.store.finishAlarmStep(expectedScope: Self.scope, operationID: id, end: end, now: Self.at(-1)))
        home.set(Self.panel, says)
        try home.draw(at: 0)
        #expect(home.card.actions == [.disarm])
        return home
    }

    @Test("Right after this phone's own Arm it is no entry delay: one Arm and no Disarm for 8 s, then Disarm works", arguments: [AlarmStepEnd.failed("x"), .arming])
    func pendingExitDelay(end: AlarmStepEnd) throws {
        try rests(try ownArm(end))
    }

    @Test("Each new \"pending\" reading and card leaves the 8 s as they are: none begins them again")
    func pendingAgain() throws {
        let home = try ownArm(.failed("x"))
        for seconds in 1...7 {
            try home.draw(at: TimeInterval(seconds))
            #expect(home.card.disarmDimmed == true)
            #expect(try home.tap("disarm", at: TimeInterval(seconds) + 0.5) == nil)
        }
        try home.draw(at: 8)
        #expect(home.cards.allSatisfy { $0.card.disarmDimmed != true })
        #expect(try home.tap("disarm", at: 8) != nil)
    }

    @Test("Armed or disarmed was read in between, the alarm goes off, or the Arm was never sent: live at once",
          arguments: ["armed_away", "disarmed", "siren", "never sent"])
    func pendingIsEntryDelay(why: String) throws {
        let home = try ownArm(.failed("x"), sent: why != "never sent")
        if ["armed_away", "disarmed"].contains(why) { try read(home, why, at: 1) }
        try read(home, why == "siren" ? "triggered" : "pending", at: 2)
        #expect(try home.tap("disarm", at: 2.1) != nil)
    }

    /// "pending" on the card handed over at `seconds`: Disarm is bright and works at once.
    private func entryDelay(_ home: ArmHoldHome, at seconds: TimeInterval) throws {
        home.set(Self.panel, "pending")
        try home.draw(at: seconds)
        #expect(home.card.actions == [.disarm] && home.cards.allSatisfy { $0.card.disarmDimmed != true })
        #expect(try home.tap("disarm", at: seconds + 0.1) != nil)
    }

    @Test("Arming, then the home can't be reached, once or twice, and \"pending\" comes back: another key stood there since, so it is the entry delay", arguments: [1, 2])
    func pendingAfterLostConnection(times: Int) throws {
        let home = try ownArm(.arming, says: "arming")
        for time in 1...times {
            if time > 1 { try home.draw(at: TimeInterval(time) * 6 - 5) }
            try home.draw(at: TimeInterval(time) * 6 - 2, unreachable: true)
            #expect(home.card.actionSlots.isEmpty)
        }
        try entryDelay(home, at: TimeInterval(times) * 6)
    }

    /// An Arm sent so long before the card at 0, and ended so long after that.
    private func ownArm(sentBefore: TimeInterval, endedAfter: TimeInterval, _ end: AlarmStepEnd, reads state: String?) throws -> ArmHoldHome {
        let home = try disarmed(), id = try #require(try home.tap("armAway", at: -sentBefore - 0.5))
        #expect(try home.store.claimLockStepDispatch(expectedScope: Self.scope, operationID: id, now: Self.at(-sentBefore)) == .claimed)
        if let state {
            _ = try #require(try home.store.observeAlarmOperation(expectedScope: Self.scope, operationID: id, reading: ArmHoldHome.reading(Self.panel, state, at: 1 - sentBefore)))
        }
        _ = try #require(try home.store.finishAlarmStep(expectedScope: Self.scope, operationID: id, end: end, now: Self.at(endedAfter - sentBefore)))
        return home
    }

    @Test("The looks end after 21 s and the panel still says \"pending\": Disarm waits its 8 s to the end, also past 30 s after the Arm, once")
    func pendingAtTheLooksEnd() throws {
        let home = try ownArm(sentBefore: 25, endedAfter: 21, .failed("x"), reads: "pending")
        home.set(Self.panel, "pending")
        try home.draw(at: 0)
        try home.draw(at: 6)
        try rests(home)
    }

    @Test("The first card with Disarm comes 90 s after the Arm and says \"pending\": it works at once")
    func pendingOnALateCard() throws {
        try entryDelay(try ownArm(sentBefore: 90, endedAfter: 21, .failed("x"), reads: "pending"), at: 0)
    }

    @Test("Armed, but \"armed\" was never read: somebody comes home 10 minutes later and the alarm says \"pending\". Disarm works at once, whether the card knows it or not",
          arguments: [true, false], [true, false])
    func comesHome(byThisPhone: Bool, cardKnows: Bool) async throws {
        let home = byThisPhone ? try ownArm(.arming, says: "arming") : try disarmed()
        home.set(Self.panel, "arming")
        try home.draw(at: 0)
        #expect(home.card.actions == [.disarm] && home.card.disarmDimmed == true)
        try home.draw(at: 300)
        #expect(home.card.actions == [.disarm])
        if cardKnows { return try entryDelay(home, at: 600) }
        let tap = try await home.store.beginAlarmTap(expectedScope: Self.scope, expectedRevision: home.card.alarmRevision, entityID: Self.panel, action: "disarm",
                                                     now: { ArmHoldHome.at(600) }, read: { ArmHoldHome.reading(ArmHoldHome.panel, "pending", at: 600) })
        #expect(tap?.started.alarmOperation?.action == "disarm")
        #expect(try home.store.snapshot().alarmOperation?.pending == true)
    }

    @Test("A card is drawn by the wait that began with it, not by the one in the store before it: bright for a late card, grey for an early one",
          arguments: [(90.0, false), (25.0, true)])
    func drawnByItsOwnWait(sentBefore: TimeInterval, grey: Bool) throws {
        let home = try ownArm(sentBefore: sentBefore, endedAfter: 21, .failed("x"), reads: "pending")
        let before = try home.store.snapshot(), first = alarmStoredSnapshot(before, now: Self.at(0))
        #expect(before.disarmHold?.restsAfterOwnArm == true)
        let holds = try home.store.noteAlarmKeys(alarmWidgetCards(first, before, now: Self.at(0)), now: Self.at(0))
        let card = try #require(alarmWidgetCards(first, before, holds: holds, now: Self.at(0)).first?.card)
        #expect(card.actions == [.disarm] && (card.disarmDimmed == true) == grey)
        #expect(try home.store.snapshot().disarmRests(at: Self.at(0)) == grey)
    }

    @Test("The clock is set back after the Arm: \"pending\" makes Disarm work at once")
    func pendingAfterClockSetBack() throws {
        // 40 s, not more: a reading over 60 s in the future counts as old, and the card shows "Check again" instead of Disarm.
        try entryDelay(try ownArm(sentBefore: 5, endedAfter: 1, .arming, reads: "pending"), at: -40)
        let far = try ownArm(sentBefore: 5, endedAfter: 1, .arming, reads: "pending")
        try far.draw(at: -100)
        #expect(far.card.actionSlots.isEmpty && far.card.error == alarmOldDataError, "Check again")
    }

    @Test("The Arm had no answer and \"Check again\" stood there: \"pending\" 20 s after the Arm makes Disarm work at once")
    func pendingAfterCheckAgain() throws {
        let home = try ownArm(sentBefore: 20, endedAfter: 10, .noAnswer, reads: nil)
        try home.draw(at: -9)
        #expect(home.card.alarmKeyTitle(for: "armAway") == AlarmKeyText.checkAgain)
        try entryDelay(home, at: 0)
    }

    // MARK: In the place of Settings or Sign in

    private static let signIn = "Signed out: sign in again", settings = "Not found: check the entity"
    /// The card says so a minute ago, in place of the alarm's keys. `before`: the alarm's state on the card before that.
    private func needsHearth(_ problem: String, before: String) throws -> ArmHoldHome {
        let home = ArmHoldHome()
        home.set(Self.panel, before)
        try home.draw(at: -600)
        try home.draw(at: -60, unreachable: true, problem: problem)
        #expect(beaconNeedsSettings(home.card.error) && home.card.error == problem)
        return home
    }

    @Test("Readable again and armed: Disarm where Settings or Sign in stood waits", arguments: [signIn, settings], ["armed_home", "disarmed"])
    func afterSettings(problem: String, before: String) throws {
        let home = try needsHearth(problem, before: before)
        home.set(Self.panel, "armed_away")
        try home.draw(at: 0)
        try rests(home)
    }

    @Test("Settings in the middle of Disarm's 8 s: they begin again with the card after it, and never end sooner")
    func settingsInTheMiddle() throws {
        let home = try disarmed()
        home.set(Self.panel, "armed_away")
        try home.draw(at: 0)
        try home.draw(at: 2, unreachable: true, problem: Self.signIn)
        try home.draw(at: 4)
        try rests(home, from: 4)
    }

    @Test("Arm keys only planned for later count once their time has come, and not if another card comes before", arguments: [(3.0, false), (6.0, true)])
    func plannedArm(next: TimeInterval, waits: Bool) throws {
        let home = ArmHoldHome()
        home.set(Self.panel, "armed_home")
        try home.draw(at: -600)
        let disarm = home.card
        home.set(Self.panel, "disarmed")
        try home.draw(at: -500, noted: false)
        #expect(home.card.actions == [.armHome, .armAway])
        try home.store.noteAlarmKeys([(at: Self.at(0), card: disarm), (at: Self.at(5), card: home.card)], now: Self.at(0))
        home.set(Self.panel, "armed_home")
        try home.draw(at: next)
        #expect((home.card.disarmDimmed == true) == waits)
        if waits { try rests(home, from: next) } else { #expect(try home.tap("disarm", at: next + 0.1) != nil) }
    }

    @Test("Readable again in the entry delay or with the siren on: Disarm is live at once", arguments: ["pending", "triggered"])
    func urgentAfterSettings(state: String) throws {
        let home = try needsHearth(Self.signIn, before: "disarmed")
        home.set(Self.panel, state)
        try home.draw(at: 0)
        #expect(home.card.actions == [.disarm] && home.cards.allSatisfy { $0.card.disarmDimmed != true })
        #expect(try home.tap("disarm", at: 0.1) != nil)
    }

    // MARK: Entry delay and triggered

    @Test("In the entry delay or triggered it is live and bright at once, whatever Check again stood there",
          arguments: ["pending", "triggered"], ["no reading", "not sent", "arm"])
    func urgentAtOnce(state: String, before: String) throws {
        let home = switch before {
        case "no reading": try unread()
        case "arm": try ended("armHome", .notSent)
        default: try ended("disarm", .notSent)
        }
        home.set(Self.panel, state)
        if before == "not sent" {
            let id = try #require(home.card.operation?.id)
            try home.store.recheckDisarm(now: Self.at(-1))
            #expect(try home.store.settleAlarmStep(expectedScope: Self.scope, operationID: id, reading: ArmHoldHome.reading(Self.panel, state, at: 0),
                                                   requestedAt: Self.at(0), now: Self.at(0)) != nil)
        }
        try home.draw(at: 0)
        #expect(home.card.actions == [.disarm] && home.cards.allSatisfy { $0.card.disarmDimmed != true })
        #expect(try home.tap("disarm", at: 0.1) != nil)
    }

    @Test("The entry delay begins in the middle of the wait: the new card is bright and its Disarm goes out", arguments: ["pending", "triggered"])
    func urgentInTheMiddle(state: String) throws {
        let home = try unread()
        try home.draw(at: 0)
        #expect(home.card.disarmDimmed == true)
        #expect(try home.tap("disarm", at: 1) == nil)
        home.set(Self.panel, state)
        try home.draw(at: 2)
        #expect(home.card.actions == [.disarm] && home.cards.allSatisfy { $0.card.disarmDimmed != true })
        #expect(try home.tap("disarm", at: 2.1) != nil)
    }

    @Test("A newer reading is enough for the tap, before any new card", arguments: ["pending", "triggered"])
    func urgentByReading(state: String) throws {
        let home = try unread()
        try home.draw(at: 0)
        #expect(try home.tap("disarm", at: 1) == nil)
        try read(home, state, at: 2)
        #expect(try home.tap("disarm", at: 2.1) != nil)
    }

    // MARK: How long

    @Test("Going from the exit delay to armed doesn't begin the wait again")
    func exitDelayEnds() throws {
        let home = try unread()
        home.set(Self.panel, "arming")
        try home.draw(at: 0)
        home.set(Self.panel, "armed_away")
        try home.draw(at: 3)
        #expect(home.card.disarmDimmed == true)
        #expect(try home.tap("disarm", at: 7.9) == nil)
        try home.draw(at: 8)
        #expect(home.card.disarmDimmed != true)
        #expect(try home.tap("disarm", at: 8.1) != nil)
    }

    @Test("It is dimmed until the 8 s are over and then bright by an entry of the same timeline; taps in between change nothing")
    func brightByItself() throws {
        let home = try unread()
        try home.draw(at: 0)
        let end = Self.at(Self.rest)
        #expect(home.cards.contains { $0.at == end })
        for (at, card) in home.cards { #expect((card.disarmDimmed == true) == (at < end)) }
        let before = try home.store.snapshot()
        for seconds in [0, 1, 2.5, 5, 7.9] { #expect(try home.tap("disarm", at: seconds) == nil) }
        let after = try home.store.snapshot()
        #expect(after.disarmHold == before.disarmHold && after.armHold == before.armHold && after.alarmOperation == nil
                && after.alarmRevision == before.alarmRevision)
        #expect(try home.tap("disarm", at: Self.rest) != nil)
    }

    @Test("Another card that couldn't be read begins it again, and it is never longer than 8 s from the last hand-over")
    func again() throws {
        let home = try unread()
        try home.draw(at: -3)
        try home.draw(at: -1, unreachable: true)
        try home.draw(at: 0)
        try rests(home)
    }

    @Test("Disarm in the place of Check again on the card of the front door's running command waits from that hand-over, 8 s, and not again after it")
    func behindDoorCommand() throws {
        let home = ArmHoldHome()
        home.set(Self.panel, "armed_home"); home.set(ArmHoldHome.lock, "unlocked")
        try home.draw(at: -600)
        try home.draw(at: -60, unreachable: true)
        try read(home, "armed_home", at: -50)
        let id = try #require(try home.store.beginAlarmOperation(expectedScope: Self.scope, expectedRevision: home.card.alarmRevision,
            entityID: ArmHoldHome.lock, action: "lock", now: Self.at(-10))?.alarmOperation?.id)
        try home.draw(at: -9)
        #expect(home.card.commandPending && home.card.disarmStays == true && home.cards.last?.card.actions == [.disarm])
        #expect(home.cards.allSatisfy { ($0.card.disarmDimmed == true) == ($0.at < Self.at(-9 + Self.rest)) })
        #expect(home.cards.contains { $0.at == Self.at(-9 + Self.rest) })       // bright by a picture of this timeline
        #expect(try home.tap("disarm", at: -1.1) == nil)
        home.set(ArmHoldHome.lock, "locked")
        try home.end(id)
        try home.draw(at: 0)
        #expect(home.card.actions == [.disarm] && home.card.disarmDimmed != true)
        #expect(try home.tap("disarm", at: 0.1) != nil)
    }

    // MARK: No wait

    @Test("Disarm stood there before: no wait", arguments: ["armed_home", "arming", "pending", "triggered"])
    func ordinary(state: String) throws {
        let home = ArmHoldHome()
        home.set(Self.panel, "armed_home")
        try home.draw(at: -60)
        home.set(Self.panel, state)
        try home.draw(at: 0)
        #expect(home.card.actions == [.disarm] && home.card.disarmDimmed != true)
        #expect(try home.tap("disarm", at: 0.1) != nil)
    }

    @Test("Arm stood there since: it waits from the card with Disarm")
    func armSince() throws {
        let home = try unread()
        home.set(Self.panel, "disarmed")
        try home.draw(at: -10)
        #expect(home.card.actions == [.armHome, .armAway])
        home.set(Self.panel, "armed_home")
        try home.draw(at: 0)
        try rests(home)
    }

    @Test("Check again planned for a Disarm without an answer counts only once its time has come", arguments: [(50.0, false), (95.0, true)])
    func planned(end: TimeInterval, waits: Bool) throws {
        let home = ArmHoldHome()
        home.set(Self.panel, "armed_home")
        try home.draw(at: -600)
        let id = try #require(try home.tap("disarm", at: 0))
        #expect(try home.store.claimLockStepDispatch(expectedScope: Self.scope, operationID: id, now: Self.at(1)) == .claimed)
        try home.draw(at: 2)
        #expect(home.card.commandPending && home.cards.last?.at == Self.at(alarmStepLimit + 1))
        #expect(home.cards.last?.card.alarmKeyTitle(for: "disarm") == AlarmKeyText.checkAgain)
        _ = try #require(try home.store.finishAlarmStep(expectedScope: Self.scope, operationID: id, end: .failed("x"), now: Self.at(end)))
        try home.draw(at: end)
        #expect(home.card.alarmKeyTitle(for: "disarm") == AlarmKeyText.tryAgain)
        #expect((home.card.disarmDimmed == true) == waits)
        let sent = try home.tap("disarm", at: end + 1)
        #expect((sent == nil) == waits)
        if waits { #expect(try home.tap("disarm", at: end + Self.rest) != nil) }
    }

    @Test("A stored file with Disarm's wait keeps the waits of the other places apart")
    func apart() throws {
        let home = try unread()
        try home.draw(at: 0)
        let stored = try home.store.snapshot()
        #expect(stored.disarmHold?.until == Self.at(Self.rest))
        for hold in [stored.armHold, stored.lockHold, stored.garageHold] { #expect(hold?.until != Self.at(Self.rest)) }
    }
}
