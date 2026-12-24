import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// Goodnight reads all of Doors once just before the Arm and names what isn't shut (QA-263). Only the words
/// depend on it: the Arm is always sent.
@Suite("Goodnight names an open or unread door (QA-263)")
struct GoodnightDoorsTests {
    typealias House = GoodnightHouse
    private static let deck = "binary_sensor.test_deck", side = "lock.test_side", all = "/api/states"
    private static let completed = "Goodnight completed successfully."
    private static let sent = ["cover/close_cover", "light/turn_off", "lock/lock", "alarm_control_panel/alarm_arm_night"]

    private static func sensor(_ state: String, name: String? = "Deck door Sensor") -> (id: String, state: String, more: String) {
        (deck, state, #","device_class":"door""# + (name.map { #","friendly_name":"\#($0)""# } ?? ""))
    }
    private static func sideLock(_ state: String) -> (id: String, state: String, more: String) { (side, state, #","friendly_name":"Side door""#) }

    private static func answer(_ house: House, doors: [String] = [deck, side]) async -> String {
        await house.run(ha: house.haConfig(doors: doors)).summary
    }

    @Test(arguments: [("off", "locked", completed),
                      ("on", "locked", "Deck door is open."),
                      ("unavailable", "locked", "Couldn't read Deck door."),
                      ("unknown", "locked", "Couldn't read Deck door."),
                      ("off", "unlocked", "Side door is unlocked."),
                      ("off", "open", "Side door is unlocked."),
                      ("off", "jammed", "Side door isn't locked."),
                      ("off", "unavailable", "Couldn't read Side door."),
                      ("unavailable", "unlocked", "Side door is unlocked. Couldn't read Deck door."),
                      ("on", "unlocked", "Deck door is open. Side door is unlocked.")])
    func eachDoorIsNamedAndTheArmIsStillSent(deck: String, side: String, says: String) async {
        let house = House(House.usual + [Self.sensor(deck), Self.sideLock(side)])
        #expect(await Self.answer(house) == says)
        #expect(house.services() == Self.sent && house.isArmed)
    }

    /// The Arm waits 3 s for the doors, no longer, and what wasn't read in time is never called shut.
    @Test func theArmDoesntWaitForASlowReadingOfTheDoors() async {
        final class Noted: @unchecked Sendable { var armWaited = false }
        let house = House([House.cover(House.garage, "closed")] + House.secure), noted = Noted()
        house.onItsWay = {
            guard $0 == Self.all, house.services().last == "lock/lock" else { return }
            for _ in 0..<1_600 where !house.isArmed { try? await Task.sleep(for: .milliseconds(5)) }
            if !house.isArmed { noted.armWaited = true }
        }
        #expect(await Self.answer(house, doors: []) == "Couldn't read the doors.")
        #expect(house.isArmed && !noted.armWaited)
    }

    /// The name it had when the run began, then one made from its id, never the id.
    @Test func aDoorThatIsGoneKeepsItsName() async {
        let named = House(House.usual + [Self.sensor("off")])
        named.onItsWay = { if $0.hasSuffix("/lock/lock") { named.leave(Self.deck) } }
        #expect(await Self.answer(named, doors: [Self.deck]) == "Couldn't read Deck door.")
        let never = House()
        #expect(await Self.answer(never, doors: [Self.deck]) == "Couldn't read Test Deck.")
    }

    /// Closed at its step and opened before the Arm.
    @Test func aGarageOpenedAgainAfterItsStepIsNamed() async {
        let house = House([House.cover(House.garage, "closed")] + House.usual.dropFirst())
        house.onItsWay = { if $0.hasSuffix("/lock/lock") { house.set(House.garage, "open") } }
        #expect(await Self.answer(house, doors: [House.garage]) == "Test garage is open.")
        #expect(house.isArmed && !house.services().contains("cover/close_cover"))
    }

    /// The same for the chosen lock.
    @Test func theLockUnlockedAgainBeforeTheArmIsNamed() async {
        let house = House()
        // Its step has read it locked: the next reading of the whole house is the one of the doors.
        house.onItsWay = { if $0 == "/api/states/" + House.door, house.services().contains("lock/lock") { house.set(House.door, "unlocked") } }
        #expect(await Self.answer(house, doors: []) == "Test Door is unlocked.")
        #expect(house.isArmed)
    }

    /// Its Close takes 12 s, so just before the Arm its own sensor still says open: the reading that finds it
    /// closed counts.
    @Test func aGarageStillClosingAtTheArmIsNotNamed() async {
        let house = House(House.usual + [Self.sensor("on")])
        house.before = { _ in if house.elapsed > House().closing { house.set(Self.deck, "off") } }
        #expect(await Self.answer(house) == "Couldn't read Test Side.")
        #expect(await Self.answer(House(House.usual + [Self.sensor("off")]), doors: [House.garage, Self.deck]) == Self.completed)
    }

    /// One whose own step says what happened isn't named twice.
    @Test func aDoorWithItsOwnLineIsNamedOnce() async {
        let house = House()
        house.status = ["/api/services/cover/close_cover": 400, "/api/services/lock/lock": 400]
        #expect(await Self.answer(house, doors: [House.garage, House.door]) == "Goodnight didn't finish. Garage wasn't closed. Door wasn't locked.")
    }

    @Test func aFailedStepAndAnOpenDoorAreBothSaid() async {
        let house = House(House.usual + [Self.sensor("on")])
        house.status = ["/api/services/cover/close_cover": 400]
        #expect(await Self.answer(house, doors: [Self.deck]) == "Goodnight didn't finish. Garage wasn't closed. Deck door is open.")
    }

    /// The reading fails: one line, and the Arm goes all the same.
    @Test func aFailedReadingNeverStopsTheArm() async {
        let house = House([House.cover(House.garage, "closed")] + House.secure + [Self.sensor("off")])
        house.onItsWay = { if $0.hasSuffix("/lock/lock") { house.status = [Self.all: 502] } }
        #expect(await Self.answer(house) == "Couldn't read the doors.")
        #expect(house.services() == ["lock/lock", "alarm_control_panel/alarm_arm_night"] && house.isArmed)
    }

    /// Doors never chosen are the house's own, as the Doors page shows them; chosen as none, nothing is named.
    @Test func withoutAChoiceTheHousesOwnDoorsCount() async {
        for (chosen, says) in [(false, "Deck door is open."), (true, Self.completed)] {
            let house = House(House.usual + [Self.sensor("on")])
            #expect(await house.run(ha: house.haConfig(chosen: chosen)).summary == says)
        }
    }

    /// The Arm leaves at most 5 s after the panel's own reading, however long the doors took.
    @Test func aSlowReadingLeavesTheArmItsTime() async {
        let house = House(House.usual + [Self.sensor("on")])
        house.onItsWay = { if $0 == Self.all, house.services().contains("lock/lock"), !house.isArmed { house.pass(10) } }
        #expect(await Self.answer(house, doors: [Self.deck]) == "Deck door is open.")
        #expect(house.isArmed && house.commands.last!.readAge <= 5)
    }

    /// What is remembered for the routines doesn't depend on the doors, as before.
    @Test func theRoutineIsKeptAsBefore() async {
        let house = House(House.usual + [Self.sensor("on")])
        _ = await Self.answer(house, doors: [Self.deck])
        #expect(house.record != nil)
    }

    /// An open door is only in the answer: a notification for it is the owner's decision.
    @Test func anOpenDoorAloneSendsNoNotification() async {
        let house = House(House.usual + [Self.sensor("on")])
        let result = await house.run(ha: house.haConfig(doors: [Self.deck]))
        #expect(result.notice == nil && result.doorNotes == ["Deck door is open."])
    }

    /// Only the Shortcuts action runs Goodnight: no key is wired to it (QA-264's review).
    @Test func onlyTheShortcutsActionRunsGoodnight() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let runs = try ["Hearth", "HearthWidgets", "Shared", "HearthKit/Sources"].flatMap { folder in
            let base = root.appendingPathComponent(folder)
            return try #require(FileManager.default.enumerator(atPath: base.path)).compactMap { $0 as? String }
                .filter { $0.hasSuffix(".swift") }
                .filter { try String(contentsOf: base.appendingPathComponent($0), encoding: .utf8).contains("GoodnightRuntime.run(") }
                .map { folder + "/" + $0 }
        }
        #expect(runs == ["Shared/RunGoodnightIntent.swift"])
    }
}
