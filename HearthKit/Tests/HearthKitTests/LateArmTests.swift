import Foundation
import Testing
@testable import HearthKit

/// An Arm the home never answered may arrive after the Disarm. The card then doesn't say "Disarmed" until its next ordinary
/// reading: it asks for one more, 12 s after the Disarm's end. Nothing is sent by itself.
@Suite("After a Disarm behind an Arm without an answer the card reads the alarm once more")
struct LateArmTests {
    typealias Home = AlarmStepHome

    private func reload(_ home: Home, after seconds: TimeInterval = 0) throws -> Date? {
        alarmProgressTimeline(try home.store.snapshot(), now: home.date.addingTimeInterval(seconds)).reloadAt
    }
    /// Every Disarm asks for that reading; only behind such an Arm "Disarmed" also turns old without it, 8 s later.
    private func old(_ home: Home) throws -> Date? { try home.store.snapshot().lateArmOldAt }
    /// The card's Disarm works.
    private func disarm(_ home: Home) async throws {
        home.fault = .none
        #expect(try await home.run(try home.begin("disarm")))
    }

    @Test("The siren, then Disarm: one reading 12 s later finds the alarm armed, with a bright Disarm and nothing sent", arguments: ["armHome", "armAway"])
    func siren(action: String) async throws {
        let home = Home("disarmed", fault: .deliveryUnknownThen("triggered"))
        #expect(try await home.run(try home.begin(action)) == false)
        #expect(try reload(home) == home.date.addingTimeInterval(60))       // the door's only: nothing extra before the Disarm
        try await disarm(home)
        let due = home.date.addingTimeInterval(12)
        #expect(try home.card().actions == [.armHome, .armAway])
        #expect(try reload(home) == due && old(home) == due.addingTimeInterval(8))
        #expect(try reload(home, after: 5) == due)      // a card drawn in between keeps it
        try home.read(action == "armHome" ? "armed_home" : "armed_away", at: home.seconds + 12)
        let card = try home.card()
        #expect(card.actions == [.disarm] && card.disarmDimmed != true && !card.commandPending && card.commandFeedback == nil)
        #expect(try reload(home) == nil)
        #expect(home.sends.count == 2)
        #expect(try home.begin("disarm").operation.pending)
    }

    /// A Disarm behind an Arm without an answer, confirmed. When it ended.
    private func disarmedBehindArm() async throws -> (home: Home, end: TimeInterval) {
        let home = Home("disarmed", fault: .deliveryUnknownThen("triggered"))
        _ = try await home.run(try home.begin("armAway"))
        try await disarm(home)
        return (home, home.seconds)
    }

    @Test("That reading says disarmed: the card stays as it is, and no other one follows", arguments: [10.5, 12, 15])
    func stillDisarmed(at seconds: TimeInterval) async throws {
        let (home, end) = try await disarmedBehindArm()
        try home.read("disarmed", at: end + seconds)
        #expect(try reload(home) == nil)
        #expect(alarmWidgetCards(try home.card(), try home.store.snapshot(), now: home.date).allSatisfy { $0.card.error == nil })
    }

    @Test("A reading from before it is due doesn't take its place, unless it shows the alarm on")
    func tooSoon() async throws {
        let (home, end) = try await disarmedBehindArm()
        try home.read("disarmed", at: end + 5)
        #expect(try reload(home) == home.tap.addingTimeInterval(end + 12))
        try home.read("armed_away", at: end + 6)
        #expect(try reload(home) == nil)
        #expect(try home.card().actions == [.disarm])
    }

    @Test("It doesn't come: the card handed over before turns old by itself, and stays so until a reading comes, however late", arguments: ["disarmed", "armed_away"])
    func neverCame(late: String) async throws {
        let (home, end) = try await disarmedBehindArm()
        let cards = alarmWidgetCards(try home.card(), try home.store.snapshot(), now: home.date)
        let old = home.tap.addingTimeInterval(end + 20)
        #expect(cards.contains { $0.at == old })
        #expect(cards.allSatisfy { ($0.card.error == alarmOldDataError) == ($0.at >= old) })
        #expect(cards.filter { $0.at >= old }.allSatisfy { $0.card.actions.isEmpty })      // "Check again", no key that sends
        home.seconds = end + 600
        #expect(try home.card().error == alarmOldDataError)
        try home.read(late, at: end + 601)
        #expect(try home.card().error == nil)
        #expect(try home.card().actions == (late == "disarmed" ? [.armHome, .armAway] : [.disarm]))
    }

    @Test("It fails: the card says so, and a second reading is asked for 18 s later, not a third")
    func fails() async throws {
        let (home, end) = try await disarmedBehindArm()
        home.seconds = end + 12
        _ = try #require(try home.store.merge([:], expectedScope: Home.scope, failures: [Home.panel: "Can't reach home"], checkedAt: home.date))
        #expect(try home.card().error == "Can't reach home")
        #expect(try reload(home) == home.tap.addingTimeInterval(end + 30))
        #expect(try reload(home, after: 18) == nil)
        try home.read("armed_away", at: end + 30)
        #expect(try home.card().error == nil)
        #expect(try home.card().actions == [.disarm])
        #expect(home.sends.count == 2)
    }

    @Test("The same without a siren: the Arm ended without an answer, and Disarm follows later")
    func withoutSiren() async throws {
        let home = Home("disarmed"), arm = try home.begin("armAway")
        try home.claim(arm, at: 0.5)
        _ = try #require(try home.store.finishAlarmStep(expectedScope: Home.scope, operationID: arm.operation.id, end: .noAnswer, now: home.date))
        #expect(try home.card().commandFeedback == alarmNoAnswer)
        try await disarm(home)
        #expect(try reload(home) == home.date.addingTimeInterval(12) && old(home) == home.date.addingTimeInterval(20))
    }

    @Test("Also when iOS ended Hearth during the Arm, and when the card's own reading ends the Disarm")
    func hearthEnded() throws {
        let home = Home("disarmed"), arm = try home.begin("armAway")
        try home.claim(arm, at: 1)
        home.seconds = 91
        #expect(try home.store.expireAlarmOperation(now: home.date).alarmOperation?.pending == false)
        let step = try home.begin("disarm")
        try home.claim(step, at: 1)
        _ = try #require(try home.store.settleAlarmStep(expectedScope: Home.scope, operationID: step.operation.id,
            reading: HaStateReading(entityID: Home.panel, json: #"{"entity_id":"\#(Home.panel)","state":"disarmed","attributes":{"supported_features":3}}"#,
                                    checkedAt: home.tap.addingTimeInterval(6)),
            requestedAt: home.tap.addingTimeInterval(6), now: home.tap.addingTimeInterval(6)))
        home.seconds = 6
        #expect(try reload(home) == home.tap.addingTimeInterval(18) && old(home) == home.tap.addingTimeInterval(26))
    }

    @Test("An Arm the home answered, or that never went out, leaves nothing behind: only the reading after every Disarm", arguments: [
        AlarmStepHome.Fault.stays("triggered"), .stays("disarmed"), .none, .refused, .lateBeforeClaim, .lateAtRequest, .signInFails,
    ])
    func answered(fault: Home.Fault) async throws {
        let home = Home("disarmed", fault: fault)
        _ = try await home.run(try home.begin("armAway"))
        #expect(try home.store.snapshot().lateArm == nil)
        home.nextTap(after: 60)
        try await disarm(home)
        #expect(try reload(home) == home.date.addingTimeInterval(12))
        #expect(try home.store.snapshot().lateArmOldAt == nil)
    }

    @Test("An ordinary Disarm is behind no such Arm; the next Arm or another alarm ends the wait", arguments: ["ordinary", "next Arm", "other alarm"])
    func ends(how: String) async throws {
        let home = Home(how == "ordinary" ? "armed_home" : "disarmed", fault: how == "ordinary" ? .none : .deliveryUnknown)
        if how != "ordinary" {
            _ = try await home.run(try home.begin("armAway"))
            #expect(try home.store.snapshot().lateArm != nil)
        }
        switch how {
        case "next Arm": _ = try home.begin("armHome")
        case "other alarm":
            _ = try home.store.saveConfig(HaConfig(baseUrl: "https://home.example", token: "fixture", entityId: "alarm_control_panel.other",
                                                   lockId: "lock.front", lockName: "Front Door"))
        default: try await disarm(home)
        }
        #expect(try home.store.snapshot().lateArm == nil)
    }

    /// An Arm tapped at 0, sent at 1, without an answer at 20; the alarm is on or goes off all the same, drawn at `seen`.
    private func unanswered(seen: TimeInterval, alarm: String = "armed_home") throws -> ArmHoldHome {
        let home = ArmHoldHome()
        try home.draw(at: -600)
        let arm = try #require(try home.tap("armAway", at: 0))
        #expect(try home.store.claimLockStepDispatch(expectedScope: "fixture", operationID: arm, now: ArmHoldHome.at(1)) == .claimed)
        _ = try #require(try home.store.finishAlarmStep(expectedScope: "fixture", operationID: arm, end: .noAnswer, now: ArmHoldHome.at(20)))
        try home.draw(at: 30)
        home.set(ArmHoldHome.panel, alarm)
        try home.draw(at: seen)
        return home
    }
    /// The card's Disarm works 2 s after its tap.
    private func disarm(_ home: ArmHoldHome, at seconds: TimeInterval) throws {
        let id = try #require(try home.tap("disarm", at: seconds))
        _ = try #require(try home.store.finishAlarmStep(expectedScope: "fixture", operationID: id, end: .confirmed, now: ArmHoldHome.at(seconds + 2)))
        home.set(ArmHoldHome.panel, "disarmed")
    }

    @Test("Only a Disarm tapped within 5 minutes of that Arm's send asks for it; a later one forgets the Arm", arguments: [(301.0, true), (302.0, false)])
    func daysLater(tapped: TimeInterval, asks: Bool) throws {
        let home = try unanswered(seen: tapped - 10)
        try disarm(home, at: tapped)
        #expect(try home.store.snapshot().lateArm?.readAt == (asks ? ArmHoldHome.at(tapped + 14) : nil))
    }

    @Test("Once its reading has come it is over: armed at the keypad and disarmed again, only the reading after every Disarm and no \"Not checked recently\"")
    func readingCame() throws {
        let home = try unanswered(seen: 40)
        try disarm(home, at: 50)
        #expect(try home.store.snapshot().lateArm?.readAt == ArmHoldHome.at(64))
        try home.draw(at: 64)
        home.set(ArmHoldHome.panel, "armed_home")
        try home.draw(at: 100)
        try disarm(home, at: 110)
        #expect(try home.store.snapshot().lateArm == nil)
        try home.draw(at: 113)
        #expect(alarmProgressTimeline(try home.store.snapshot(), now: ArmHoldHome.at(113)).reloadAt == ArmHoldHome.at(124))
        #expect(home.cards.allSatisfy { $0.card.error == nil && $0.card.actions == [.armHome, .armAway] })
    }

    @Test("Its reading says only siren or entry delay, behind a Disarm without an answer: the next Disarm still asks for one, which finds the late Arm",
          arguments: ["triggered", "pending"])
    func sirenAtItsReading(alarm: String) throws {
        let home = try unanswered(seen: 40, alarm: alarm)
        let first = try #require(try home.tap("disarm", at: 50))
        #expect(try home.store.claimLockStepDispatch(expectedScope: "fixture", operationID: first, now: ArmHoldHome.at(51)) == .claimed)
        _ = try #require(try home.store.finishAlarmStep(expectedScope: "fixture", operationID: first, end: .noAnswer, now: ArmHoldHome.at(70)))
        #expect(try home.store.snapshot().lateArm?.readAt == ArmHoldHome.at(82))
        try home.draw(at: 82)
        try disarm(home, at: 90)
        try home.draw(at: 93)
        #expect(home.card.actions == [.armHome, .armAway])
        #expect(alarmProgressTimeline(try home.store.snapshot(), now: ArmHoldHome.at(93)).reloadAt == ArmHoldHome.at(104))
        #expect(try home.store.snapshot().lateArmOldAt == ArmHoldHome.at(112))
        home.set(ArmHoldHome.panel, "armed_away")
        try home.draw(at: 104)
        #expect(home.card.actions == [.disarm])
    }

    @Test("A 408 says no but proves nothing: that Arm may still arrive")
    func unclearNo() async throws {
        let home = Home("disarmed", fault: .unclearNo)
        _ = try await home.run(try home.begin("armAway"))
        #expect(try home.store.snapshot().lateArm != nil)
        try await disarm(home)
        #expect(try reload(home) == home.date.addingTimeInterval(12))
    }

    @Test("A clock set back asks for no reading far ahead")
    func clockSetBack() async throws {
        let (home, _) = try await disarmedBehindArm()
        #expect(try reload(home, after: -60) == nil)
    }
}
