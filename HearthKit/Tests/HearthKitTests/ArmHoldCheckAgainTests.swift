import Foundation
import Testing
@testable import HearthKit

/// QA-532: an old "Check again" can stay on screen too, with the Arm keys under it. Whoever has just tapped it taps it
/// again when nothing seems to happen, so Arm that comes there within a minute of a tap on it is held as after a Disarm.
@Suite("Arm in the place of a tapped Check again takes no tap for a while")
struct ArmHoldCheckAgainTests {
    static let holds = AlarmDrawnKeys.armHolds, more = AlarmDrawnKeys.armHoldsAfterTap

    /// The alarm is off, the home was out of reach, and the Arm keys are handed over at 0. `tapped`: "Check again", then.
    private func back(tapped: TimeInterval?, readFailedFirst: Bool = false) throws -> AlarmKeyHome {
        let home = AlarmKeyHome()
        try home.draw(at: -900)
        try home.draw(at: -300, unreachable: true)
        #expect(home.key(.panel).isEmpty)
        if let tapped { try home.checkAgain(.panel, at: tapped) }
        if readFailedFirst, let tapped { try home.draw(at: tapped + 1, unreachable: true) }
        try home.draw(at: 0)
        #expect(home.key(.panel, 0) == "armHome" && home.key(.panel, 1) == "armAway")
        return home
    }

    /// An Arm home nobody answered: its key says "Check again", and Arm away stands beside it from 4 s.
    private func besideCheckAgain() throws -> AlarmKeyHome {
        let home = AlarmKeyHome()
        try home.draw(at: -600)
        let id = try #require(try home.tap(.panel, at: 0))
        try home.draw(at: 0.1)
        try home.store.markLockSendUncertain(expectedScope: "fixture", operationID: id)
        try home.end(.panel, id, at: 4, error: "Couldn't confirm")
        try home.draw(at: 4)
        #expect(home.key(.panel, 0).isEmpty && home.key(.panel, 1) == "armAway")
        return home
    }

    @Test("Tapped up to a minute before: both Arm keys send nothing for as long as it holds, and one Arm goes out after it",
          arguments: [-0.5, -59, -60], [0, 1])
    func holds(tapped: TimeInterval, key: Int) throws {
        for seconds in [0.5, 2, 5, 60, Self.holds - 0.1] {
            #expect(try back(tapped: tapped).tap(.panel, key, at: seconds) == nil, "armed at \(seconds) s")
        }
        #expect(try back(tapped: tapped).tap(.panel, key, at: Self.holds + 0.1) != nil)
    }

    @Test("A first read that failed doesn't end it")
    func failedFirst() throws {
        #expect(try back(tapped: -20, readFailedFirst: true).tap(.panel, at: 5) == nil)
    }

    @Test("A held tap holds it at least that much longer")
    func heldTap() throws {
        let home = try back(tapped: -1)
        #expect(try home.tap(.panel, at: Self.holds - 5) == nil)
        #expect(try home.tap(.panel, at: Self.holds + 1) == nil)
        #expect(try home.tap(.panel, at: Self.holds + 1 + Self.more + 0.1) != nil)
    }

    @Test("The Arm keys are dimmed as long as they are held, then bright by an entry of their own")
    func dimmed() throws {
        let home = try back(tapped: -1)
        let last = try #require(home.cards.last)
        #expect(last.at == AlarmKeyHome.at(Self.holds) && last.card.armDimmed != true)
        #expect(home.cards.count > 1 && home.cards.dropLast().allSatisfy { $0.card.armDimmed == true })
    }

    @Test("The card's Check again says that it is one; the header's key gives no place")
    func wiring() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        func source(_ name: String) throws -> String { try String(contentsOf: root.appendingPathComponent("Shared/\(name)"), encoding: .utf8) }
        #expect(try source("WidgetRefreshIntent.swift").contains("noteTap(in: place, at: .now, checks: true)"))
        #expect(try source("BeaconFreshness.swift").contains("WidgetRefreshIntent(kind, thermostatOrigin: thermostatOriginBinding(thermostatSelection))"))
        #expect(AlarmKeyPlace.tapped("") == nil)
    }

    // MARK: Not held by it: the one second only

    @Test("LIMIT: tapped more than a minute before, an old Check again can still arm")
    func tappedEarlier() throws {
        #expect(try back(tapped: -61).tap(.panel, at: 1.1) != nil)
    }

    @Test("LIMIT: not tapped at all, the first tap on an old Check again can still arm")
    func neverTapped() throws {
        #expect(try back(tapped: nil).tap(.panel, at: 1.1) != nil)
    }

    @Test("The header's key holds nothing, as it lies on no Arm key")
    func header() throws {
        let home = AlarmKeyHome()
        try home.draw(at: -900)
        try home.draw(at: -300, unreachable: true)
        try home.refresh(named: "", at: -1)
        try home.draw(at: 0)
        #expect(home.key(.panel) == "armHome")
        #expect(try home.tap(.panel, at: 1.1) != nil)
    }

    @Test("The front door's Check again holds no Arm")
    func otherPlace() throws {
        let home = AlarmKeyHome()
        try home.draw(at: -900)
        try home.draw(at: -300, unreachable: true)
        _ = try home.store.noteAlarmTap(in: .door, at: AlarmKeyHome.at(-1), checks: true)
        try home.draw(at: 0)
        #expect(home.key(.panel) == "armHome")
        #expect(try home.tap(.panel, at: 1.1) != nil)
    }

    @Test("Disarm that comes there is never held by it", arguments: ["armed_home", "armed_away", "pending"])
    func disarm(state: String) throws {
        let home = AlarmKeyHome()
        try home.draw(at: -900)
        try home.draw(at: -300, unreachable: true)
        try home.checkAgain(.panel, at: -2)
        home.set(AlarmKeyHome.panel, state)
        try home.draw(at: 0)
        #expect(home.key(.panel) == "disarm")
        #expect(try home.tap(.panel, at: 0.1) != nil)
    }

    @Test("Try again after an Arm that failed isn't held, though Check again was tapped before that Arm")
    func tryAgain() throws {
        let home = try besideCheckAgain()
        try home.checkAgain(.panel, at: 10)
        let id = try #require(try home.tap(.panel, 1, at: 12))
        try home.draw(at: 12.1)
        #expect(home.key(.panel, 1).isEmpty)                    // "Working…"
        try home.end(.panel, id, at: 15, error: "Action no longer available")
        try home.draw(at: 15)
        #expect(home.key(.panel, 1) == "armAway" && home.card.alarmKeyTitle(for: "armAway") == "Try again")
        #expect(try home.tap(.panel, 1, at: 16.1) != nil)
    }

    @Test("An Arm key that stood beside Check again all along isn't held")
    func beside() throws {
        let home = try besideCheckAgain()
        try home.checkAgain(.panel, at: 10)
        try home.draw(at: 11)
        #expect(home.key(.panel, 0).isEmpty && home.key(.panel, 1) == "armAway")
        #expect(try home.tap(.panel, 1, at: 11.5) != nil)
    }

    @Test("A tap timed after the Arm keys, as after a clock set back, holds nothing")
    func clockSetBack() throws {
        #expect(try back(tapped: 900).tap(.panel, at: 1.1) != nil)
    }

    @Test("A stored file from before this is still read, and holds nothing")
    func olderFile() throws {
        let home = AlarmKeyHome()
        try home.draw(at: -900)
        try home.draw(at: -300, unreachable: true)
        try home.checkAgain(.panel, at: -1)
        try home.editFile { stored in
            var keys = try #require(stored["drawnKeys"] as? [String: Any])
            keys["panelCheckedAt"] = nil
            stored["drawnKeys"] = keys
        }
        try home.draw(at: 0)
        #expect(home.key(.panel) == "armHome")
        #expect(try home.tap(.panel, at: 1.1) != nil)
    }
}
