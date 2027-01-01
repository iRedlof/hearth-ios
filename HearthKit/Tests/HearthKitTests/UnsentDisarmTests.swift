import Foundation
import Testing
@testable import HearthKit

/// A Disarm that wasn't sent (QA-717): the first good reading asked for after "Check again" shows the
/// alarm's keys again; Disarm then takes no tap for 8 s (`DisarmRestTests`: after every other "Check again" too).
/// Times are seconds since the tap on Disarm.
@Suite("After Disarm wasn't sent, Check again shows the alarm's keys again, and Disarm waits 8 s")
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

    @Test("A Disarm that runs or didn't go through stays as it is", arguments: [nil, .failed("x")] as [AlarmStepEnd?])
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
        let home = try checked(at: 20), waiting = try home.store.snapshot().disarmHold, card = try home.card()
        let started = try #require(try home.store.beginAlarmOperation(expectedScope: Self.scope, expectedRevision: card.alarmRevision,
            entityID: "lock.front", action: "lock", now: ArmHoldHome.at(22))?.alarmOperation)
        try home.store.recheckDisarm(now: ArmHoldHome.at(23))
        #expect(try home.record() == started)
        #expect(try home.store.claimLockStepDispatch(expectedScope: Self.scope, operationID: started.id, now: ArmHoldHome.at(23)) == .claimed)
        #expect(try home.store.snapshot().disarmHold == waiting && waiting?.from == ArmHoldHome.at(20) && waiting?.until == ArmHoldHome.at(28))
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

    // MARK: The 8 seconds

    @Test("A tap in the 8 s sends nothing, isn't remembered and doesn't make them longer; the first one after them is accepted, once")
    func waits() throws {
        let home = try checked(at: 20), card = try home.card(), before = try home.store.snapshot()
        for seconds in [20, 21, 25, 27.9] { #expect(try tap(home, on: card, at: seconds) == false) }
        let after = try home.store.snapshot()
        #expect(after.armHold == before.armHold && after.disarmHold == before.disarmHold)
        #expect(after.alarmRevision == before.alarmRevision && after.alarmOperation == nil)
        #expect(try tap(home, on: card, at: 28))
        #expect(try tap(home, on: card, at: 28.5) == false)
    }

    @Test("A slow reading: they begin with its answer, and the card is drawn again, not dimmed, when they end")
    func slowReading() throws {
        let home = ArmHoldHome(), id = try unsentOnTheCard(home)
        try home.store.recheckDisarm(now: ArmHoldHome.at(-1))
        #expect(try settle(home.store, id, "armed_home", asked: 0, answered: 8))
        try home.draw(at: 0, handedOver: 8)
        let end = ArmHoldHome.at(16), first = try #require(home.cards.first { $0.at >= end })
        #expect(first.at == end && first.card.disarmDimmed != true && first.card.actions == [.disarm])
        #expect(home.cards.filter { $0.at < end }.allSatisfy { $0.card.disarmDimmed == true && $0.card.armDimmed != true })
        #expect(home.cards.filter { $0.at >= end }.allSatisfy { $0.card.disarmDimmed != true })
        #expect(try home.tap("disarm", at: 15.9) == nil)
        #expect(try home.tap("disarm", at: 16) != nil)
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
        #expect(try tap(home, on: card, at: 307.9) == false)
        #expect(try tap(home, on: card, at: 308))
    }

    @Test("Arm wasn't sent, then armed at the keypad: Disarm there waits too, 8 s")
    func afterUnsentArm() throws {
        let home = ArmHoldHome()
        try home.draw(at: -600)
        let id = try #require(try home.tap("armHome", at: -120))
        _ = try #require(try home.store.finishAlarmStep(expectedScope: Self.scope, operationID: id, end: .notSent, now: ArmHoldHome.at(-104)))
        try home.draw(at: -60)
        #expect(home.card.alarmKeyTitle(for: "armHome") == AlarmKeyText.checkAgain)
        home.set(Self.panel, "armed_home")
        try home.draw(at: 0)
        #expect(home.card.actions == [.disarm] && home.card.disarmDimmed == true)
        #expect(try home.tap("disarm", at: 7.9) == nil)
        #expect(try home.tap("disarm", at: 8) != nil)
    }

    @Test("A clock set back blocks nothing")
    func clockSetBack() throws {
        let home = try checked(at: 20)
        #expect(try tap(home, on: try home.card(), at: 19))
    }

    @Test("Another alarm chosen meanwhile: its Disarm works 8 s after the check at the latest")
    func otherAlarm() throws {
        let home = try checked(at: 20), other = "alarm_control_panel.other"
        let chosen = try home.store.saveConfig(HaConfig(baseUrl: "https://home.example", token: "fixture", entityId: other,
                                                        lockId: "lock.front", lockName: "Front Door"))
        func tap(at seconds: TimeInterval) throws -> Bool {
            try home.store.beginAlarmOperation(expectedScope: chosen.scope, expectedRevision: chosen.alarmRevision, entityID: other,
                                               action: "disarm", now: ArmHoldHome.at(seconds)) != nil
        }
        #expect(try tap(at: 24) == false)
        #expect(try tap(at: 28))
    }

    // MARK: They begin with the card that has Disarm, whoever read the alarm

    @Test("After a failed check another reading ends the record: they begin when the card with Disarm is handed over", arguments: [11, 60, 900] as [TimeInterval])
    func otherReader(card: TimeInterval) throws {
        let home = ArmHoldHome(), id = try unsentOnTheCard(home)
        try home.store.recheckDisarm(now: ArmHoldHome.at(-50))
        try home.draw(at: -49, unreachable: true)
        #expect(home.card.alarmKeyTitle(for: "disarm") == AlarmKeyText.checkAgain)
        #expect(try settle(home.store, id, "armed_home", asked: 0))
        for seconds in 1...10 { #expect(try settle(home.store, id, "armed_home", asked: TimeInterval(seconds)) == false) }
        try home.draw(at: card)
        let end = ArmHoldHome.at(card + 8), first = try #require(home.cards.first { $0.at >= end })
        #expect(home.card.actions == [.disarm] && home.card.disarmDimmed == true)
        #expect(first.at == end && first.card.disarmDimmed != true)
        #expect(try home.tap("disarm", at: card + 1) == nil)
        #expect(try home.tap("disarm", at: card + 7.9) == nil)
        #expect(try home.tap("disarm", at: card + 8) != nil)
    }

    @Test("No card since the tap could read the home: they still begin with the card that has Disarm", arguments: [false, true])
    func neverReached(checkFails: Bool) throws {
        let home = ArmHoldHome()
        home.set(Self.panel, "armed_home")
        try home.draw(at: -600)
        let id = try #require(try home.tap("disarm", at: -120))
        _ = try home.store.finishAlarmStep(expectedScope: Self.scope, operationID: id, end: .notSent, now: ArmHoldHome.at(-104))
        try home.draw(at: -60, unreachable: true)
        #expect(home.card.actions.isEmpty && home.card.operation?.notSent == true)
        try home.store.recheckDisarm(now: ArmHoldHome.at(-50))
        if checkFails { try home.draw(at: -49, unreachable: true) }
        #expect(try settle(home.store, id, "armed_home", asked: 0))
        try home.draw(at: 60)
        #expect(home.card.actions == [.disarm] && home.card.disarmDimmed == true)
        #expect(try home.tap("disarm", at: 67.9) == nil)
        #expect(try home.tap("disarm", at: 68) != nil)
    }

    @Test("The same card handed over again and again doesn't make them longer or start them again")
    func handedOverAgain() throws {
        let home = ArmHoldHome(), id = try unsentOnTheCard(home)
        try home.store.recheckDisarm(now: ArmHoldHome.at(-50))
        #expect(try settle(home.store, id, "armed_home", asked: 0))
        for seconds in [60, 62, 67.9] as [TimeInterval] {
            try home.draw(at: seconds)
            #expect(home.card.disarmDimmed == true)
        }
        #expect(try home.store.snapshot().disarmHold?.from == ArmHoldHome.at(60))
        for seconds in [68, 70, 900] as [TimeInterval] {
            try home.draw(at: seconds)
            #expect(home.card.actions == [.disarm] && home.card.disarmDimmed != true)
        }
        #expect(try home.tap("disarm", at: 901) != nil)
    }

    @Test("The front door's command in between: Disarm stands on its card already and waits 8 s from there, and not again on the next one")
    func doorCommandBetween() throws {
        let home = ArmHoldHome()
        home.set(ArmHoldHome.lock, "unlocked")
        _ = try unsentOnTheCard(home)
        let door = try #require(try home.tap("lock", at: -10, on: ArmHoldHome.lock))
        try home.draw(at: -9)
        #expect(home.card.commandPending && home.card.disarmStays == true)
        #expect(home.cards.allSatisfy { ($0.card.disarmDimmed == true) == ($0.at < ArmHoldHome.at(-1)) })
        #expect(try home.tap("disarm", at: -1.1) == nil)
        home.set(ArmHoldHome.lock, "locked")
        try home.end(door)
        try home.draw(at: 0)
        #expect(home.card.actions == [.disarm] && home.card.disarmDimmed != true)
        #expect(try home.tap("disarm", at: 0.1) != nil)
    }

    /// With the alarm off, or not readable, none of its keys takes a tap beside the front door's command.
    @Test("The front door's command in between, on a card without any of the alarm's keys: it starts nothing, the next one with Disarm does, and only once",
          arguments: ["off", "unreadable"])
    func doorCommandWithoutKeys(alarm: String) throws {
        let home = ArmHoldHome()
        home.set(ArmHoldHome.lock, "unlocked")
        _ = try unsentOnTheCard(home)
        if alarm == "off" {
            _ = try #require(try home.store.merge([Self.panel: ArmHoldHome.reading(Self.panel, "disarmed", at: -20)], expectedScope: Self.scope,
                                                  checkedAt: ArmHoldHome.at(-20)))
        } else {
            try home.draw(at: -20, unreachable: true)
        }
        let door = try #require(try home.tap("lock", at: -10, on: ArmHoldHome.lock))
        try home.draw(at: -9)
        #expect(home.card.commandPending && home.card.disarmStays == nil && home.card.actions.isEmpty && home.card.disarmDimmed != true)
        #expect(try home.store.snapshot().disarmHold?.holds(at: ArmHoldHome.at(-8)) != true)
        home.set(ArmHoldHome.lock, "locked")
        home.set(Self.panel, "armed_home")
        try home.end(door)
        try home.draw(at: 0)
        #expect(home.card.actions == [.disarm] && home.card.disarmDimmed == true)
        try home.draw(at: 4)                                    // drawn again: not anew
        #expect(home.cards.allSatisfy { ($0.card.disarmDimmed == true) == ($0.at < ArmHoldHome.at(8)) })
        #expect(try home.tap("disarm", at: 7.9) == nil)
        #expect(try home.tap("disarm", at: 8) != nil)
    }

    @Test("Arm stood there in between: Disarm waits 8 s from its own card")
    func armBetween() throws {
        let home = ArmHoldHome(), id = try unsentOnTheCard(home)
        home.set(Self.panel, "disarmed")
        try home.store.recheckDisarm(now: ArmHoldHome.at(-1))
        #expect(try settle(home.store, id, "disarmed", asked: 0))
        try home.draw(at: 0)
        home.set(Self.panel, "armed_home")
        try home.draw(at: 5)
        #expect(home.card.actions == [.disarm] && home.card.disarmDimmed == true)
        #expect(try home.tap("disarm", at: 12.9) == nil)
        #expect(try home.tap("disarm", at: 13) != nil)
    }

    @Test("A file from before this rule, with the record already there: the first card handed over keeps it")
    func olderFile() throws {
        let home = ArmHoldHome(), id = try unsentOnTheCard(home)
        try home.editFile { stored in
            let hold = stored.removeValue(forKey: "disarmHold") as? [String: Any]
            #expect(hold?["oldStood"] as? Bool == true)
        }
        try home.draw(at: -40)
        try home.store.recheckDisarm(now: ArmHoldHome.at(-30))
        #expect(try settle(home.store, id, "armed_home", asked: 0))
        try home.draw(at: 60)
        #expect(home.card.disarmDimmed == true)
        #expect(try home.tap("disarm", at: 64) == nil)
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
        #expect(try home.store.snapshot().disarmHold?.holds(at: ArmHoldHome.at(1)) != true)
        #expect(try home.tap("armHome", at: 5) == nil)
        #expect(try home.tap("armAway", at: 5) == nil)
    }

    @Test("Turned off and on again within the 8 s: they begin again with the new card, and Arm's three minutes are the same")
    func offAndOn() throws {
        let home = ArmHoldHome(), id = try unsentOnTheCard(home)
        try home.store.recheckDisarm(now: ArmHoldHome.at(-1))
        #expect(try settle(home.store, id, "armed_home", asked: 0))
        try home.draw(at: 0)
        home.set(Self.panel, "disarmed")
        try home.draw(at: 1)
        let hold = try #require(try home.store.snapshot().armHold), disarm = try #require(try home.store.snapshot().disarmHold)
        #expect(hold.from == ArmHoldHome.at(1) && hold.until == ArmHoldHome.at(181))
        #expect(disarm.from == ArmHoldHome.at(0) && disarm.until == ArmHoldHome.at(8))
        #expect(home.card.armDimmed == true && home.card.disarmDimmed != true)
        home.set(Self.panel, "armed_home")
        try home.draw(at: 3)
        #expect(home.card.disarmDimmed == true)
        #expect(try home.tap("disarm", at: 10.9) == nil)
        #expect(try home.tap("disarm", at: 11) != nil)
    }

    @Test("A wait of Disarm alone holds no Arm; one stored before this version is read")
    func storedHold() throws {
        let home = try checked(at: 20), stored = try home.store.snapshot()
        #expect(stored.disarmRests(at: ArmHoldHome.at(22)) && stored.armHold?.holds(at: ArmHoldHome.at(22)) != true)
        let old = try JSONDecoder().decode(KeyHold.self, from: Data(#"{"oldStood":true,"from":1,"until":181,"disarmFrom":1,"checkStood":true}"#.utf8))
        #expect(old.oldStood && old.holds(at: Date(timeIntervalSinceReferenceDate: 5)))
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

    @Test("Only the timeline that goes to iOS is noted: not the widget's snapshot, not Hearth's page")
    func onlyHandedOver() throws {
        let widget = try CpWidgetRefreshArrowTests.source("HearthWidgets/HearthWidgetBundle.swift")
        let provider = try #require(widget.range(of: "struct AlarmProvider: TimelineProvider {"))
        let snapshot = try #require(widget[provider.upperBound...].range(of: "func getSnapshot("))
        let timeline = try #require(widget[snapshot.upperBound...].range(of: "func getTimeline("))
        #expect(!widget[snapshot.upperBound..<timeline.lowerBound].contains("progressEntries"))
        #expect(widget.components(separatedBy: "AlarmLiveSnapshot.progressEntries(").count == 2)
        let live = try CpWidgetRefreshArrowTests.source("Shared/AlarmLiveSnapshot.swift")
        let entries = try #require(live.range(of: "static func progressEntries(")), note = try #require(live.range(of: "noteAlarmKeys("))
        #expect(entries.upperBound < note.lowerBound && live.components(separatedBy: "noteAlarmKeys(").count == 2)
        for page in ["Hearth/Home/HomeView.swift", "Hearth/Widgets/CardStylePreview.swift"] {
            let text = try CpWidgetRefreshArrowTests.source(page)
            #expect(!text.contains("progressEntries") && !text.contains("noteAlarmKeys"), "\(page)")
        }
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
