import Foundation
import Testing
@testable import HearthKit

private typealias Home = ArmHoldHome

/// Where Unlock stood a moment ago, a tap may still be meant for it. Everywhere else Lock takes a tap at once.
@Suite("Lock in Unlock's place takes no tap for 8 s, and nowhere else it waits")
struct LockAfterUnlockRestTests {
    private static let rest = KeyHold.relockHolds

    /// The front door in this state at -400, as the first card.
    private func home(_ state: String) throws -> Home {
        let home = Home()
        home.set(Home.lock, state)
        try home.draw(at: -400)
        return home
    }
    /// This card's step, sent half a second after its tap. `outcome` nil: done.
    private func step(_ home: Home, _ action: String, at seconds: TimeInterval, ends end: TimeInterval, _ outcome: WidgetHeldOutcome?) throws -> String {
        let id = try #require(try home.tap(action, at: seconds, on: Home.lock))
        #expect(try home.store.claimLockStepDispatch(expectedScope: "fixture", operationID: id, now: Home.at(seconds + 0.5)) == .claimed)
        try home.draw(at: seconds + 1)
        _ = try #require(try home.store.finishLockStep(expectedScope: "fixture", operationID: id, outcome: outcome, heldSince: nil, now: Home.at(end)))
        return id
    }

    /// The card with Lock was handed over at 0.
    private func rests(_ home: Home) throws {
        #expect(home.card.doorAction == .lock)
        #expect(home.cards.allSatisfy { ($0.card.lockDimmed == true) == ($0.at < Home.at(Self.rest)) })
        #expect(home.cards.contains { $0.at == Home.at(Self.rest) })       // bright by a picture that was handed over at 0 too
        let before = try home.store.snapshot()
        for seconds in [0.1, 2, Self.rest - 0.1] { #expect(try home.tap("lock", at: seconds, on: Home.lock) == nil, "locked at \(seconds) s") }
        let after = try home.store.snapshot()
        #expect(after.alarmOperation == before.alarmOperation && after.alarmRevision == before.alarmRevision)
        #expect(try home.tap("lock", at: Self.rest, on: Home.lock) != nil)
    }
    private func isFree(_ home: Home) throws {
        #expect(home.cards.allSatisfy { $0.card.lockDimmed != true })
        #expect(try home.tap("lock", at: 0.1, on: Home.lock) != nil)
    }

    // MARK: It rests

    @Test("After this card's Unlock, and when somebody else has unlocked", arguments: [true, false])
    func afterUnlock(byThisCard: Bool) throws {
        let home = try home("locked")
        if byThisCard { _ = try step(home, "unlock", at: -20, ends: -1, nil) }
        home.set(Home.lock, "unlocked")
        try home.draw(at: 0)
        try rests(home)
    }

    @Test("In the place of Try again, after an Unlock that failed and unlocked all the same")
    func afterTryAgainOfUnlock() throws {
        let home = try home("locked")
        _ = try step(home, "unlock", at: -20, ends: -10, .refused)
        try home.draw(at: -9)
        #expect(home.card.lockRetry == "unlock")
        home.set(Home.lock, "unlocked")
        try home.draw(at: 0)
        #expect(home.card.lockHeld?.key == .rowAction)      // "Didn't unlock" still stands, and the key is the door's own
        try rests(home)
    }

    @Test("Drawn again during the rest it doesn't begin anew, and a refused tap doesn't make it longer")
    func drawnAgain() throws {
        let home = try home("locked")
        home.set(Home.lock, "unlocked")
        for seconds in [0.0, 4, 7] {
            try home.draw(at: seconds)
            #expect(home.card.lockDimmed == true)
            #expect(try home.tap("lock", at: seconds + 0.5, on: Home.lock) == nil)
        }
        #expect(try home.tap("lock", at: Self.rest, on: Home.lock) != nil)
    }

    @Test("After a card without a key for any other reason it rests all the same, however long that one stood")
    func afterNoReading() throws {
        let home = try home("locked")
        try home.draw(at: -60, unreachable: true)
        home.set(Home.lock, "unlocked")
        try home.draw(at: 0)
        try rests(home)
    }

    /// This card's Unlock has left, and a Disarm tapped at 3 took its place: the door takes no command until 15. The Disarm ends at `end`, and the card
    /// that shows the door's key as off is handed over then. `drawn`: one was also drawn while the Disarm ran.
    private func takenOver(offFrom end: TimeInterval, drawn: Bool = false) throws -> Home {
        let home = try home("locked")
        home.set(Home.panel, "armed_home")
        try home.draw(at: -60)
        let unlock = try #require(try home.tap("unlock", at: 0, on: Home.lock))
        #expect(try home.store.claimLockStepDispatch(expectedScope: "fixture", operationID: unlock, now: Home.at(0.125)) == .claimed)
        let disarm = try #require(try home.tap("disarm", at: 3))
        if drawn { try home.draw(at: 4) }
        home.set(Home.panel, "disarmed")
        home.set(Home.lock, "unlocked")
        _ = try #require(try home.store.finishAlarmStep(expectedScope: "fixture", operationID: disarm, end: .confirmed, now: Home.at(end)))
        try home.draw(at: end)
        #expect(home.card.doorAction == nil && home.card.doorDimmed == true && !home.card.commandPending)
        #expect(home.cards.first { $0.card.doorAction != nil }?.at == Home.at(15))
        return home
    }

    @Test("After a Disarm that took a running Unlock's place it rests if the key was off for less than 8 s, also if the Disarm ran longer",
          arguments: [(7.25, false), (9.0, true)], [false, true])
    func offShortly(off: (from: TimeInterval, drawn: Bool), readAgain: Bool) throws {
        let home = try takenOver(offFrom: off.from, drawn: off.drawn), ends = Home.at(15 + Self.rest)
        if readAgain { try home.draw(at: 15) }
        let locks = home.cards.filter { $0.card.doorAction == .lock }
        #expect(!locks.isEmpty && locks.allSatisfy { ($0.card.lockDimmed == true) == ($0.at < ends) })
        #expect(locks.contains { $0.at == ends })
        for seconds in [14.9, 15.1, 15 + Self.rest - 0.1] { #expect(try home.tap("lock", at: seconds, on: Home.lock) == nil, "locked at \(seconds) s") }
        #expect(try home.tap("lock", at: 15 + Self.rest, on: Home.lock) != nil)
    }

    // MARK: It doesn't

    @Test("After a Disarm that took a running Unlock's place it is free once it comes back, if the key was off for at least 8 s",
          arguments: [4.25, 7], [false, true])
    func offLong(from: TimeInterval, readAgain: Bool) throws {
        let home = try takenOver(offFrom: from)
        if readAgain { try home.draw(at: 15) }
        #expect(home.cards.contains { $0.card.doorAction == .lock } && home.cards.allSatisfy { $0.card.lockDimmed != true })
        #expect(try home.tap("lock", at: 14.9, on: Home.lock) == nil)
        #expect(try home.tap("lock", at: 15.1, on: Home.lock) != nil)
    }

    @Test("That counts once: where Unlock stands again after it, Lock rests as ever", arguments: [false, true])
    func offCountsOnce(byThisCard: Bool) throws {
        let home = try takenOver(offFrom: 4.25)
        home.set(Home.lock, "locked")
        try home.draw(at: 60)
        #expect(home.card.doorAction == .unlock)
        if byThisCard { _ = try step(home, "unlock", at: 300, ends: 305, nil) }
        home.set(Home.lock, "unlocked")
        try home.draw(at: 306)
        #expect(home.card.doorAction == .lock && home.card.lockDimmed == true)
        #expect(try home.tap("lock", at: 306.5, on: Home.lock) == nil)
    }

    @Test("Lock that was there all along is free, also after a card without a reading")
    func alwaysThere() throws {
        let home = try home("unlocked")
        try home.draw(at: -200, unreachable: true)
        try home.draw(at: 0)
        try isFree(home)
    }

    @Test("Where Settings or Sign in stood last it is free, also with Unlock before that", arguments: ["Check the token in Settings", "Sign in again"])
    func afterSettings(problem: String) throws {
        let home = try home("locked")
        try home.draw(at: -60, unreachable: true, problem: problem)
        home.set(Home.lock, "unlocked")
        try home.draw(at: 0)
        #expect(home.card.doorAction == .lock)
        try isFree(home)
    }

    @Test("Where Check again was tapped it is free, also after an Unlock without an answer")
    func afterCheckAgain() throws {
        let home = try home("locked"), id = try step(home, "unlock", at: -60, ends: -20, .noAnswer)
        try home.draw(at: -19)
        #expect(home.card.lockHeld?.key == .checkAgain)
        _ = try #require(try home.store.recheckLockOperation(expectedScope: "fixture", operationID: id, now: Home.at(-1)))
        home.set(Home.lock, "unlocked")
        try home.draw(at: 0)
        #expect(home.card.doorAction == .lock)
        try isFree(home)
    }

    @Test("Try again of a Lock that failed is free at once")
    func tryAgainOfLock() throws {
        let home = try home("unlocked")
        _ = try step(home, "lock", at: -20, ends: -1, .refused)
        try home.draw(at: 0)
        #expect(home.card.lockRetry == "lock")
        try isFree(home)
    }

    @Test("Unlock's three minutes in Lock's place count as ever")
    func unlockKeepsItsOwn() throws {
        let home = try home("unlocked")
        home.set(Home.lock, "locked")
        try home.draw(at: 0)
        #expect(home.card.unlockDimmed == true && home.card.lockDimmed != true)
        #expect(try home.tap("unlock", at: KeyHold.doorHolds - 0.1, on: Home.lock) == nil)
    }

    @Test("A stored file without this rest, or with one that can't be read, keeps the home and holds nothing", arguments: [false, true])
    func olderFile(unreadable: Bool) throws {
        let home = try home("locked")
        home.set(Home.lock, "unlocked")
        try home.draw(at: 0)
        try home.editFile { $0["relockHold"] = unreadable ? "x" : nil }
        #expect(try home.store.snapshot().config != nil)
        #expect(try home.tap("lock", at: 1, on: Home.lock) != nil)
    }

    /// The view isn't in this package, so its text is looked at.
    @Test("A resting Lock is grey, read out as unavailable, and a plain key without the look of a tap that was taken")
    func look() throws {
        let words = try CpWidgetRefreshArrowTests.source("Shared/AlarmBeaconView.swift").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let begin = try #require(words.range(of: "} else if snap.lockDimmed == true {")), end = try #require(words[begin.upperBound...].range(of: "Toggle(isOn: false,"))
        let key = words[begin.upperBound..<end.lowerBound]
        #expect(key.contains("Button(intent: AlarmControlIntent(action.rawValue,") && key.contains(".opacity(PanelMetrics.keyPendingOpacity)"))
        #expect(key.contains(#"on: snap.doorName) + ", unavailable")"#))
    }
}
