import Foundation
import Testing
@testable import HearthKit

/// A Disarm that wasn't sent (QA-717): the first good reading asked for after "Check again" shows the
/// alarm's keys again; Disarm then takes no tap for 10 s.
/// Times are seconds since the tap on Disarm.
@Suite("After Disarm wasn't sent, Check again shows the alarm's keys again, and Disarm waits 10 s")
struct UnsentDisarmTests {
    typealias Home = AlarmStepHome
    private static let panel = ArmHoldHome.panel, scope = "fixture"

    /// A home whose `action` wasn't sent, and the command's id.
    private func unsent(_ action: String = "disarm") throws -> (home: Home, id: String) {
        let home = Home(action == "disarm" ? "armed_home" : "disarmed"), step = try home.begin(action)
        #expect(try home.store.finishAlarmStep(expectedScope: Self.scope, operationID: step.operation.id, end: .notSent, now: home.date) != nil)
        return (home, step.operation.id)
    }

    /// The card's reading, asked for at `asked` and answered at `answered`; its `checkedAt` is from before the request, as the
    /// card's own is. Whether it took the record away.
    private func settle(_ store: HaStateStore, _ id: String, _ state: String, asked: TimeInterval, answered: TimeInterval? = nil) throws -> Bool {
        try store.settleAlarmStep(expectedScope: Self.scope, operationID: id, reading: ArmHoldHome.reading(Self.panel, state, at: asked),
                                  requestedAt: ArmHoldHome.at(asked), now: ArmHoldHome.at(answered ?? asked)) != nil
    }

    /// Whether a tap on this key of the card is accepted.
    private func tap(_ home: Home, _ action: String = "disarm", on card: AlarmSnapshot, at seconds: TimeInterval) throws -> Bool {
        try home.store.beginAlarmOperation(expectedScope: card.requestScope, expectedRevision: card.alarmRevision, entityID: Home.panel,
                                           action: action, now: ArmHoldHome.at(seconds)) != nil
    }

    /// Checked at `seconds`: the card shows the alarm's keys.
    private func checked(at seconds: TimeInterval) throws -> Home {
        let (home, id) = try unsent()
        try home.store.recheckDisarm(now: ArmHoldHome.at(seconds))
        #expect(try settle(home.store, id, "armed_home", asked: seconds))
        home.seconds = seconds
        return home
    }

    // MARK: The alarm's keys after a check

    @Test("Stopped before or after the store's claim: a check shows Disarm, no words, nothing sent; a tap then sends once", arguments: [
        Home.Fault.lateBeforeClaim, .lateAtRequest,
    ])
    func keysAfterCheck(fault: Home.Fault) async throws {
        let home = Home("armed_home", fault: fault), step = try home.begin("disarm")
        #expect(try await home.run(step) == false)
        let record = try #require(try home.record())
        #expect(record.notSent == true && (record.dispatchedAt != nil) == (fault == .lateAtRequest))
        let number = try home.store.snapshot().alarmRevision
        try home.store.recheckDisarm(now: ArmHoldHome.at(50))
        #expect(try settle(home.store, record.id, "armed_home", asked: 51))
        home.seconds = 52
        let card = try home.card()
        #expect(card.operation == nil && card.commandFeedback == nil && card.actions == [.disarm] && card.alarmKeyTitle(for: "disarm") == nil)
        #expect(try home.store.snapshot().alarmRevision == number)
        #expect(home.sends.isEmpty)
        home.fault = .none
        #expect(try await home.run(try home.begin("disarm")))       // this home's clock starts again with each tap
        #expect(home.sends.count == 1)
    }

    @Test("Without a check no reading takes the words away")
    func nobodyChecked() throws {
        let (home, id) = try unsent()
        #expect(try settle(home.store, id, "armed_home", asked: 100) == false)
        #expect(try home.card().alarmKeyTitle(for: "disarm") == AlarmKeyText.checkAgain)
    }

    @Test("Only a good reading asked for from the last check on")
    func whichReading() throws {
        let (home, id) = try unsent()
        try home.store.recheckDisarm(now: ArmHoldHome.at(50))
        #expect(try settle(home.store, id, "armed_home", asked: 49.9) == false)
        #expect(try settle(home.store, id, "unavailable", asked: 51) == false)
        #expect(try settle(home.store, id, "unknown", asked: 52) == false)
        try home.store.recheckDisarm(now: ArmHoldHome.at(60))
        #expect(try settle(home.store, id, "armed_home", asked: 59) == false)
        #expect(try home.card().alarmKeyTitle(for: "disarm") == AlarmKeyText.checkAgain)
        #expect(try settle(home.store, id, "armed_home", asked: 60))
    }

    // MARK: What a check leaves alone

    @Test("Arm wasn't sent: a check changes neither the record nor the keys")
    func unsentArm() throws {
        let (home, id) = try unsent("armHome"), before = try home.store.snapshot(), card = try home.card()
        try home.store.recheckDisarm(now: ArmHoldHome.at(20))
        #expect(try settle(home.store, id, "disarmed", asked: 21) == false)
        let after = try home.store.snapshot()
        #expect(after.alarmOperation == before.alarmOperation && after.alarmRevision == before.alarmRevision && after.armHold == before.armHold)
        #expect(try home.card() == card && card.alarmKeyTitle(for: "armHome") == AlarmKeyText.checkAgain)
    }

    @Test("A Disarm that runs, had no answer or didn't go through stays as it is", arguments: [nil, .noAnswer, .failed("x")] as [AlarmStepEnd?])
    func otherEnds(end: AlarmStepEnd?) throws {
        let home = Home("armed_home"), step = try home.begin("disarm")
        try home.claim(step, at: 1)
        if let end { _ = try home.store.finishAlarmStep(expectedScope: Self.scope, operationID: step.operation.id, end: end) }
        let before = try home.record()
        try home.store.recheckDisarm(now: ArmHoldHome.at(50))
        #expect(try settle(home.store, step.operation.id, "armed_home", asked: 51) == false)
        #expect(try home.record() == before && before != nil)
    }

    @Test("The front door's command stays as it is, and writes a running wait back unchanged")
    func frontDoor() throws {
        let home = try checked(at: 20), waiting = try home.store.snapshot().armHold, card = try home.card()
        let started = try #require(try home.store.beginAlarmOperation(expectedScope: Self.scope, expectedRevision: card.alarmRevision,
            entityID: "lock.front", action: "lock", now: ArmHoldHome.at(22))?.alarmOperation)
        try home.store.recheckDisarm(now: ArmHoldHome.at(23))
        #expect(try home.record() == started)
        #expect(try home.store.claimLockStepDispatch(expectedScope: Self.scope, operationID: started.id, now: ArmHoldHome.at(23)) == .claimed)
        #expect(try home.store.snapshot().armHold == waiting && waiting?.disarmFrom == ArmHoldHome.at(20))
    }

    @Test("After the check, a key from before the failed command and its old task send nothing")
    func oldKeyAndTask() throws {
        let home = Home("armed_home")
        try home.read("armed_home", at: 0)
        let old = try home.card(), id = try home.begin("disarm").operation.id
        _ = try home.store.finishAlarmStep(expectedScope: Self.scope, operationID: id, end: .notSent)
        try home.store.recheckDisarm(now: ArmHoldHome.at(20))
        #expect(try settle(home.store, id, "armed_home", asked: 21))
        #expect(try tap(home, on: old, at: 40) == false)
        #expect(try home.store.claimLockStepDispatch(expectedScope: Self.scope, operationID: id, now: ArmHoldHome.at(40)) == .notCurrent)
        #expect(try home.record() == nil)
    }

    // MARK: The 10 seconds

    @Test("A tap in the 10 s sends nothing, isn't remembered and doesn't make them longer; the first one after them is accepted, once")
    func waits() throws {
        let home = try checked(at: 20), card = try home.card(), before = try home.store.snapshot()
        for seconds in [20, 21, 25, 29, 29.9] { #expect(try tap(home, on: card, at: seconds) == false) }
        let after = try home.store.snapshot()
        #expect(after.armHold == before.armHold && after.alarmRevision == before.alarmRevision && after.alarmOperation == nil)
        #expect(try tap(home, on: card, at: 31))
        #expect(try tap(home, on: card, at: 31.5) == false)
    }

    @Test("A slow reading: they begin with its answer, and the card is drawn again, not dimmed, when they end")
    func slowReading() throws {
        let home = ArmHoldHome(), id = try unsentOnTheCard(home)
        try home.store.recheckDisarm(now: ArmHoldHome.at(-1))
        #expect(try settle(home.store, id, "armed_home", asked: 0, answered: 8))
        try home.draw(at: 0, handedOver: 8)
        let end = ArmHoldHome.at(18), first = try #require(home.cards.first { $0.at >= end })
        #expect(first.at == end && first.card.disarmDimmed != true && first.card.actions == [.disarm])
        #expect(home.cards.filter { $0.at < end }.allSatisfy { $0.card.disarmDimmed == true && $0.card.armDimmed != true })
        #expect(home.cards.filter { $0.at >= end }.allSatisfy { $0.card.disarmDimmed != true })
        #expect(try home.tap("disarm", at: 17) == nil)
        #expect(try home.tap("disarm", at: 19) != nil)
    }

    @Test("A check that couldn't read: they begin with the later good reading")
    func afterFailedCheck() throws {
        let (home, id) = try unsent()
        try home.store.recheckDisarm(now: ArmHoldHome.at(20))
        _ = try home.store.merge([:], expectedScope: Self.scope, failures: [Self.panel: "Can't reach home"], checkedAt: ArmHoldHome.at(21))
        #expect(try home.record()?.notSent == true)
        #expect(try settle(home.store, id, "armed_home", asked: 300))
        home.seconds = 300
        let card = try home.card()
        #expect(try tap(home, on: card, at: 309) == false)
        #expect(try tap(home, on: card, at: 311))
    }

    @Test("Arm wasn't sent, then armed at the keypad: Disarm there doesn't wait")
    func afterUnsentArm() throws {
        let (home, id) = try unsent("armHome")
        try home.read("armed_home", at: 20)
        try home.store.recheckDisarm(now: ArmHoldHome.at(21))
        #expect(try settle(home.store, id, "armed_home", asked: 22) == false)
        #expect(try tap(home, on: try home.card(), at: 22.5))
    }

    @Test("A clock set back blocks nothing")
    func clockSetBack() throws {
        let home = try checked(at: 20)
        #expect(try tap(home, on: try home.card(), at: 19))
    }

    @Test("Another alarm chosen meanwhile: its Disarm works 10 s after the check at the latest")
    func otherAlarm() throws {
        let home = try checked(at: 20), other = "alarm_control_panel.other"
        let chosen = try home.store.saveConfig(HaConfig(baseUrl: "https://home.example", token: "fixture", entityId: other,
                                                        lockId: "lock.front", lockName: "Front Door"))
        func tap(at seconds: TimeInterval) throws -> Bool {
            try home.store.beginAlarmOperation(expectedScope: chosen.scope, expectedRevision: chosen.alarmRevision, entityID: other,
                                               action: "disarm", now: ArmHoldHome.at(seconds)) != nil
        }
        #expect(try tap(at: 25) == false)
        #expect(try tap(at: 30))
    }

    // MARK: Arm in Disarm's place

    @Test("Turned off at the keypad, then checked: both Arm keys wait as ever, and no Disarm does")
    func turnedOff() throws {
        let home = ArmHoldHome(), id = try unsentOnTheCard(home)
        home.set(Self.panel, "disarmed")
        try home.store.recheckDisarm(now: ArmHoldHome.at(-1))
        #expect(try settle(home.store, id, "disarmed", asked: 0))
        try home.draw(at: 0)
        #expect(home.card.actions == [.armHome, .armAway] && home.card.armDimmed == true && home.card.disarmDimmed != true)
        #expect(try home.store.snapshot().armHold?.disarmFrom == nil)
        #expect(try home.tap("armHome", at: 5) == nil)
        #expect(try home.tap("armAway", at: 5) == nil)
    }

    @Test("Turned off and on again within the 10 s: what is left of them still counts, and Arm's three minutes are the same")
    func offAndOn() throws {
        let home = ArmHoldHome(), id = try unsentOnTheCard(home)
        try home.store.recheckDisarm(now: ArmHoldHome.at(-1))
        #expect(try settle(home.store, id, "armed_home", asked: 0))
        try home.draw(at: 0)
        home.set(Self.panel, "disarmed")
        try home.draw(at: 3)
        let hold = try #require(try home.store.snapshot().armHold)
        #expect(hold.from == ArmHoldHome.at(3) && hold.until == ArmHoldHome.at(183) && hold.disarmFrom == ArmHoldHome.at(0))
        #expect(home.card.armDimmed == true && home.card.disarmDimmed != true)
        home.set(Self.panel, "armed_home")
        try home.draw(at: 6)
        #expect(home.card.disarmDimmed == true)
        #expect(try home.tap("disarm", at: 9) == nil)
        #expect(try home.tap("disarm", at: 11) != nil)
    }

    @Test("A wait of Disarm alone holds no Arm; one stored before this version is read")
    func storedHold() throws {
        var hold = KeyHold()
        hold.disarmFrom = ArmHoldHome.at(0)
        #expect(hold.disarmWaits(at: ArmHoldHome.at(5)) && !hold.holds(at: ArmHoldHome.at(5)))
        #expect(hold.newTapped(at: ArmHoldHome.at(5), unnoted: KeyHold.armHolds) == nil && hold.redraws(after: ArmHoldHome.at(5)).isEmpty)
        let old = try JSONDecoder().decode(KeyHold.self, from: Data(#"{"oldStood":true,"from":1,"until":181}"#.utf8))
        #expect(old.oldStood && old.disarmFrom == nil && !old.disarmWaits(at: Date(timeIntervalSinceReferenceDate: 5)))
        #expect(old.holds(at: Date(timeIntervalSinceReferenceDate: 5)))
    }

    // MARK: Only in the source

    @Test("The Alarm card's Check again notes the check before it asks for the reading; its key is dimmed by its own mark")
    func source() throws {
        let intent = try CpWidgetRefreshArrowTests.source("Shared/WidgetRefreshIntent.swift")
        let alarm = try #require(intent.range(of: #"if kind == "com.rohit.hearth.alarm" {"#))
        let check = try #require(intent.range(of: "HaConfigStore.store?.recheckDisarm()"))
        #expect(alarm.upperBound < check.lowerBound && !intent[alarm.upperBound..<check.lowerBound].contains("}"))
        for read in ["WidgetCenter.shared.reloadTimelines(ofKind: kind)", "RefreshSignal.shared.bump()"] {
            let asks = try #require(intent.range(of: read, options: .backwards))
            #expect(check.upperBound < asks.lowerBound)
        }
        let card = try CpWidgetRefreshArrowTests.source("Shared/AlarmBeaconView.swift")
        #expect(card.contains(#"kind = "com.rohit.hearth.alarm""#))
        #expect(card.contains("held: (action.isArm ? snap.armDimmed : snap.disarmDimmed) == true"))
    }

    /// The card says "Disarm wasn't sent", drawn and noted a minute before 0. The command's id.
    private func unsentOnTheCard(_ home: ArmHoldHome) throws -> String {
        home.set(Self.panel, "armed_home")
        try home.draw(at: -600)
        let id = try #require(try home.tap("disarm", at: -120))
        _ = try home.store.finishAlarmStep(expectedScope: Self.scope, operationID: id, end: .notSent, now: ArmHoldHome.at(-104))
        try home.draw(at: -60)
        #expect(home.card.alarmKeyTitle(for: "disarm") == AlarmKeyText.checkAgain && home.card.disarmDimmed != true)
        return id
    }
}
