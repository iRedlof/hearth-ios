import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

@Suite("Goodnight's page names what a Disarm left, each until it is done")
struct GoodnightStoppedPageTests {
    private static let start = Date(timeIntervalSince1970: 1_800_000_000), panel = "alarm_control_panel.home", lock = "lock.front", garage = "cover.garage"
    private static let home = HaConfig(baseUrl: "https://home.invalid", token: "inert", entityId: panel, lockId: lock, lockName: "Front Door", garageId: garage)

    /// The run ended 20 s after its start.
    private func run(lock: GoodnightDoorEnd = .stopped, garage: GoodnightGarageEnd = .stopped, name: String = "Front Door") throws -> GoodnightLastRun {
        let door = GoodnightGarage(id: Self.garage, name: "Garage Door", isGarage: true, end: garage, looks: .none)
        var home = Self.home
        home.lockName = name
        let result = GoodnightResult(garages: [door], lightsOff: false, locked: lock == .done, arm: .stopped, lightsStopped: true, lockStopped: lock == .stopped)
        return try #require(result.lastRun(startedAt: Self.start, home: home, endedAt: Self.start.addingTimeInterval(20)))
    }
    private enum GoodnightDoorEnd { case done, stopped, unsure }
    private func says(_ run: GoodnightLastRun?) -> [String]? {
        run?.note(now: Self.start.addingTimeInterval(3_600), time: { _ in "9:41 PM" }).map { [$0.title, $0.detail] }
    }
    private func reading(_ id: String, _ state: String, at seconds: TimeInterval) -> HaStateReading {
        HaStateReading(entityID: id, json: #"{"entity_id":"\#(id)","state":"\#(state)","attributes":{}}"#, checkedAt: Self.start.addingTimeInterval(seconds))
    }
    /// What the store has after these readings, one after another.
    private func after(_ run: GoodnightLastRun, _ readings: [HaStateReading]) throws -> GoodnightLastRun? {
        let name = "goodnight-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        GoodnightStore.saveLastRun(run, defaults: defaults)
        for reading in readings {
            if reading.entityID == Self.panel { GoodnightStore.alarmRead(reading, entityID: Self.panel, defaults: defaults) }
            else { GoodnightStore.doorsRead([reading.entityID: reading], defaults: defaults) }
        }
        return GoodnightStore.lastRun(defaults: defaults)
    }

    @Test("Everything left, in the order in which it has to be looked at")
    func everything() throws {
        #expect(try says(run()) == ["Goodnight stopped", "9:41 PM · A Disarm stopped it. Not done: front door, garage, lights, alarm."])
        #expect(try says(run(name: "Cellar Side Door")) == ["Goodnight stopped", "9:41 PM · A Disarm stopped it. Not done: Cellar Side Door, garage, lights, alarm."])
    }

    @Test("A door nobody saw locked or shut has its own sentence")
    func unsure() throws {
        #expect(try says(run(lock: .unsure, garage: .unconfirmed))?.last == "9:41 PM · A Disarm stopped it. Not done: lights, alarm. "
                + "Couldn't confirm the front door locked. Check it. Couldn't confirm the garage closed. Check it.")
        #expect(try says(run(lock: .done, garage: .unread))?.last == "9:41 PM · A Disarm stopped it. Not done: lights, alarm. Couldn't check the garage. Look at it.")
        #expect(try says(run(lock: .done, garage: .shut))?.last == "9:41 PM · A Disarm stopped it. Not done: lights, alarm.")
    }

    @Test("Armed by hand: the alarm goes from the list, the doors stay until they are secure")
    func armedByHand() throws {
        let armed = reading(Self.panel, "armed_home", at: 60), locked = reading(Self.lock, "locked", at: 70), shut = reading(Self.garage, "closed", at: 80)
        #expect(try says(after(run(), [armed]))?.last == "9:41 PM · A Disarm stopped it. Not done: front door, garage, lights.")
        #expect(try says(after(run(), [armed, locked]))?.last == "9:41 PM · A Disarm stopped it. Not done: garage, lights.")
        #expect(try after(run(), [armed, locked, shut]) == nil)
        #expect(try after(run(), [locked, shut, armed]) == nil)
        #expect(try says(after(run(), [locked, shut]))?.last == "9:41 PM · A Disarm stopped it. Not done: lights, alarm.")
        #expect(try after(run(lock: .done, garage: .shut), [armed]) == nil)
    }

    @Test("Only a door that is secure, read after the run's end, goes", arguments: [
        ("unlocked", 30), ("jammed", 30), ("unavailable", 30), ("locked", 19)] as [(String, TimeInterval)])
    func staysNamed(state: String, seconds: TimeInterval) throws {
        let run = try run()
        #expect(try after(run, [reading(Self.lock, state, at: seconds)]) == run)
        #expect(try after(run, [reading(Self.garage, state == "locked" ? "closed" : "open", at: seconds)]) == run)
        #expect(try after(run, [reading("lock.other", "locked", at: 30)]) == run)
    }

    @Test("Armed in the morning takes nothing away, and after a day it is gone")
    func later() throws {
        let run = try run()
        #expect(try after(run, [reading(Self.panel, "armed_away", at: 28_800)]) == run)
        let dayLater = run.note(now: Self.start.addingTimeInterval(86_400), time: { _ in "" })
        #expect(dayLater == nil)
    }

    @Test("A Goodnight that failed by itself is called as before, and doors change nothing about it")
    func notStopped() throws {
        let failed = try #require(GoodnightResult(garages: [], lightsOff: true, locked: true, arm: .refused).lastRun(startedAt: Self.start, home: Self.home))
        #expect(says(failed)?.first == "Goodnight didn't arm")
        #expect(try after(failed, [reading(Self.lock, "locked", at: 60)]) == failed)
        #expect(try after(failed, [reading(Self.panel, "armed_home", at: 60)]) == nil)
    }

    @Test("When the page opens, a door that is secure in the home's answer with all states goes too, also one the card never reads", arguments: [
        ("locked", "closed", 30, nil), ("locked", "open", 30, "garage, lights, alarm"), ("unlocked", "closed", 30, "front door, lights, alarm"),
        ("locked", "closed", 19, "front door, garage, lights, alarm"), (nil, nil, 30, "front door, garage, lights, alarm"),
    ] as [(String?, String?, TimeInterval, String?)])
    func allStates(lock: String?, garage: String?, asked: TimeInterval, left: String?) throws {
        let name = "goodnight-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        GoodnightStore.saveLastRun(try run(), defaults: defaults)
        let states: [(String, String?)] = [(Self.lock, lock), (Self.garage, garage), ("light.attic", "on")]
        let rows = states.compactMap { id, state in state.map { #"{"entity_id":"\#(id)","state":"\#($0)","attributes":{}}"# } }
        GoodnightStore.doorsRead(inAllStates: "[" + rows.joined(separator: ",") + "]", askedAt: Self.start.addingTimeInterval(asked), defaults: defaults)
        #expect(says(GoodnightStore.lastRun(defaults: defaults))?.last == "9:41 PM · A Disarm stopped it. Not done: \(left ?? "lights, alarm").")
        let kept = GoodnightStore.lastRun(defaults: defaults)
        GoodnightStore.doorsRead(inAllStates: "no answer", askedAt: Self.start.addingTimeInterval(40), defaults: defaults)
        #expect(GoodnightStore.lastRun(defaults: defaults) == kept)
    }

    /// These places aren't in this package, so their text is looked at.
    @Test("Every reading of the doors goes there, but not one that failed, and the run says whose lock it was")
    func places() throws {
        #expect(try CpWidgetRefreshArrowTests.source("Shared/AlarmLiveSnapshot.swift").contains("GoodnightStore.doorsRead(result.readings.filter { result.errors[$0.key] == nil })"))
        #expect(try CpWidgetRefreshArrowTests.source("Shared/RunGoodnightIntent.swift").contains("result.lastRun(startedAt: now, home: haConfig)"))
        #expect(try CpWidgetRefreshArrowTests.source("Hearth/Settings/GoodnightPage.swift").contains("GoodnightStore.doorsRead(inAllStates: statesJson, askedAt: asked)\n            lastRun = GoodnightStore.lastRun()"))
    }
}
