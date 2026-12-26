import Foundation
import Testing
@testable import HearthKit

/// QA-532: iOS can keep the old card on screen while a tap already goes to the new one. Arm that took Disarm's place then
/// lies under a drawn "Disarm", so it takes no tap for `AlarmDrawnKeys.armHolds`, whoever turned the alarm off.
@Suite("Arm in Disarm's place takes no tap for a while")
struct ArmHoldTests {
    static let holds = AlarmDrawnKeys.armHolds, more = AlarmDrawnKeys.armHoldsAfterTap

    /// Disarm on the card, the alarm off by now, and the new card handed over at 0. `tapped`: by a Disarm from this card.
    /// `handedOver`: when that is, if its read, begun at 0, took long.
    private func disarmed(byThisCard tapped: Bool, handedOver: TimeInterval? = nil) throws -> AlarmKeyHome {
        let home = AlarmKeyHome()
        home.set(AlarmKeyHome.panel, "armed_home")
        try home.draw(at: -600)
        #expect(home.key(.panel) == "disarm")
        home.set(AlarmKeyHome.panel, "disarmed")
        if tapped {
            let id = try #require(try home.tap(.panel, at: -3))
            try home.draw(at: -2)                       // "Working…" in between doesn't end it
            #expect(home.key(.panel).isEmpty)
            try home.end(.panel, id, at: -0.05)
        }
        try home.draw(at: 0, handedOver: handedOver)
        #expect(home.key(.panel, 0) == "armHome" && home.key(.panel, 1) == "armAway")
        return home
    }

    @Test("Both Arm keys send nothing for as long as it holds, and one Arm goes out after it",
          arguments: [true, false], [0, 1])
    func holds(byThisCard: Bool, key: Int) throws {
        for seconds in [0.5, 2, 5, 20, 50, Self.holds - 0.1] {
            #expect(try disarmed(byThisCard: byThisCard).tap(.panel, key, at: seconds) == nil, "armed at \(seconds) s")
        }
        let home = try disarmed(byThisCard: byThisCard)
        #expect(try home.tap(.panel, key, at: Self.holds + 0.1) != nil)
        #expect(try home.store.snapshot().alarmOperation?.action == (key == 0 ? "armHome" : "armAway"))
    }

    @Test("A refused tap changes no command and no revision")
    func refusedChangesNothing() throws {
        let home = try disarmed(byThisCard: true), before = try home.store.snapshot()
        #expect(try home.tap(.panel, at: 5) == nil)
        let after = try home.store.snapshot()
        #expect(after.alarmOperation == before.alarmOperation && after.alarmRevision == before.alarmRevision)
    }

    @Test("A held tap holds it at least that much longer, and never shorter")
    func heldTap() throws {
        let late = try disarmed(byThisCard: true)
        #expect(try late.tap(.panel, at: Self.holds - 5) == nil)
        #expect(try late.tap(.panel, at: Self.holds + 1) == nil)                       // it would have been over
        #expect(try late.tap(.panel, at: Self.holds + 1 + Self.more + 0.1) != nil)     // counted from the last held tap
        let early = try disarmed(byThisCard: true)
        #expect(try early.tap(.panel, at: 1) == nil)
        #expect(try early.tap(.panel, at: 1 + Self.more + 1) == nil)
    }

    @Test("Tapping on and on never arms")
    func impatient() throws {
        let home = try disarmed(byThisCard: true)
        for seconds in stride(from: 0.3, through: Self.holds * 3, by: Self.more - 1) {
            #expect(try home.tap(.panel, at: seconds) == nil, "armed at \(seconds) s")
        }
    }

    @Test("Drawing the same keys again, a card without a reading, or a new process doesn't start or end it")
    func redraws() throws {
        let home = try disarmed(byThisCard: false)
        try home.draw(at: 60)
        try home.draw(at: 90, unreachable: true)
        try home.draw(at: 100)
        #expect(try home.tap(.panel, at: Self.holds - 1) == nil)
        let again = try disarmed(byThisCard: false)
        try again.draw(at: 60)
        #expect(try again.tap(.panel, at: Self.holds + 0.1) != nil)
    }

    @Test("Arm that was there all along, or that follows a failed Arm, isn't held by this")
    func notHeld() throws {
        let home = AlarmKeyHome()
        try home.draw(at: -600)
        try home.draw(at: 0)
        let id = try #require(try home.tap(.panel, at: 0.1))
        try home.draw(at: 1)
        try home.end(.panel, id, at: 3, error: "Action no longer available")
        try home.draw(at: 3)
        #expect(home.key(.panel) == "armHome")
        #expect(try home.tap(.panel, at: 4.1) != nil)          // the 1-second rule only
    }

    @Test("Hearth was updated while Disarm stood there: the first Arm after it is held too")
    func updated() throws {
        let home = AlarmKeyHome()
        home.set(AlarmKeyHome.panel, "armed_home")
        try home.draw(at: -600)
        try home.editFile { stored in
            var keys = try #require(stored["drawnKeys"] as? [String: Any])
            keys["disarmStood"] = nil
            stored["drawnKeys"] = keys
        }
        try home.draw(at: -300, unreachable: true)
        home.set(AlarmKeyHome.panel, "disarmed")
        try home.draw(at: 0)
        #expect(home.key(.panel) == "armHome")
        #expect(try home.tap(.panel, at: 5) == nil)
    }

    @Test("It begins with a planned entry too, and a held tap makes that one longer")
    func plannedEntry() throws {
        let home = AlarmKeyHome()
        home.set(AlarmKeyHome.panel, "armed_home")
        try home.draw(at: -900)
        let disarm = home.card
        home.set(AlarmKeyHome.panel, "disarmed")
        try home.draw(at: -600)
        try home.store.noteAlarmKeys([(at: AlarmKeyHome.at(0), card: disarm), (at: AlarmKeyHome.at(5), card: home.card)], now: AlarmKeyHome.at(0))
        #expect(try home.tap(.panel, at: 5 + Self.holds - 1) == nil)
        #expect(try home.tap(.panel, at: 5 + Self.holds + 5) == nil)
        #expect(try home.tap(.panel, at: 5 + Self.holds + 5 + Self.more + 0.1) != nil)
    }

    @Test("Disarm is never held by it, not even right after")
    func disarmFree() throws {
        let home = try disarmed(byThisCard: true)
        home.set(AlarmKeyHome.panel, "armed_away")              // someone else armed it
        try home.draw(at: 10)
        #expect(home.key(.panel) == "disarm")
        #expect(try home.tap(.panel, at: 10.2) != nil)
    }

    @Test("Door and garage keep their own second")
    func otherPlaces() throws {
        let home = try disarmed(byThisCard: true)
        #expect(home.key(.door) == "unlock" && home.key(.garage) == "open")
        #expect(try home.tap(.door, at: 2) != nil)
        #expect(try home.tap(.garage, at: 2) != nil)
    }

    @Test("A clock set back doesn't block")
    func clockSetBack() throws {
        #expect(try disarmed(byThisCard: true).tap(.panel, at: -30) != nil)
    }

    // MARK: The look

    @Test("The Arm keys are dimmed as long as they are held, then bright by an entry of their own")
    func dimmed() throws {
        let home = try disarmed(byThisCard: true)
        #expect(home.card.armDimmed == true && home.card.actions == [.armHome, .armAway])
        let last = try #require(home.cards.last)
        #expect(last.at == AlarmKeyHome.at(Self.holds) && last.card.armDimmed != true)
        #expect(home.cards.dropLast().allSatisfy { $0.card.armDimmed == true })
    }

    @Test("In between the card is drawn again a few times, all from this one read")
    func drawnAgain() throws {
        let home = try disarmed(byThisCard: true)
        #expect(home.cards.map(\.at) == ([0] + AlarmDrawnKeys.armHeldRedraws + [Self.holds]).map(AlarmKeyHome.at))
        try home.draw(at: 50)
        #expect(home.cards.first?.at == AlarmKeyHome.at(50))
        #expect(home.cards.dropFirst().allSatisfy { $0.at > AlarmKeyHome.at(50) })
    }

    @Test("After a slow read the redraws and the bright Arm count from the hand-over, as the store does", arguments: [0, 0.25, 3, 12])
    func slowRead(read: TimeInterval) throws {
        let home = try disarmed(byThisCard: true, handedOver: read), end = read + Self.holds
        #expect(home.cards.map(\.at) == [0, read + 2, read + 10, read + 30, read + 60, read + 120, end].map(AlarmKeyHome.at))
        #expect(home.cards.map { $0.card.armDimmed == true } == [true, true, true, true, true, true, false])
        #expect(try home.tap(.panel, at: end + 0.1) != nil)
        #expect(try disarmed(byThisCard: true, handedOver: read).tap(.panel, at: end - 0.1) == nil)
    }

    @Test("A later slow read moves neither its end nor its redraws")
    func laterSlowRead() throws {
        let home = try disarmed(byThisCard: true)
        try home.draw(at: 50, handedOver: 55)
        #expect(home.cards.map(\.at) == [50, 60, 120, Self.holds].map(AlarmKeyHome.at))
        #expect(home.cards.map { $0.card.armDimmed == true } == [true, true, true, false])
    }

    @Test("After a held tap the new timeline's bright entry has moved with it")
    func brightMoves() throws {
        let home = try disarmed(byThisCard: true)
        #expect(try home.tap(.panel, at: Self.holds - 5) == nil)
        try home.draw(at: Self.holds - 4)
        #expect(home.card.armDimmed == true)
        #expect(home.cards.last?.at == AlarmKeyHome.at(Self.holds - 5 + Self.more))
    }

    @Test("A stored file from before the hold is still read")
    func olderFile() throws {
        let home = try disarmed(byThisCard: false)
        try home.editFile { stored in
            var keys = try #require(stored["drawnKeys"] as? [String: Any])
            for name in ["disarmStood", "armHeldFrom", "armHeldUntil"] { keys[name] = nil }
            stored["drawnKeys"] = keys
        }
        #expect(try home.tap(.panel, at: 5) != nil)
    }
}
