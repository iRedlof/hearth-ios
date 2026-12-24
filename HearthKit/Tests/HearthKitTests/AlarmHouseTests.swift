import Foundation
import Testing
@testable import HearthKit

/// The Alarm rail's door table (layout B): the house doors with no row in the body.
@Suite("Alarm house doors")
struct AlarmHouseTests {
    private static let zone = TimeZone(identifier: "America/Los_Angeles") ?? .gmt
    private static let locale = Locale(identifier: "en_US")
    /// 2026-10-21 09:46 in Los Angeles.
    private static let now = Date(timeIntervalSince1970: 1_792_601_160)
    private static let checked = now.addingTimeInterval(-300)
    private static let panelID = "alarm_control_panel.home"
    private static let lockID = "lock.front"
    private static let garageID = "cover.garage"

    private static func sensorJSON(_ id: String, _ name: String, _ state: String, minutesAgo: Int = 70) -> String {
        let changed = ISO8601DateFormatter().string(from: now.addingTimeInterval(Double(-minutesAgo * 60)))
        return #"{"entity_id":"\#(id)","state":"\#(state)","last_changed":"\#(changed)","#
            + #""attributes":{"friendly_name":"\#(name)","device_class":"door"}}"#
    }
    private static let panelJSON = #"{"entity_id":"alarm_control_panel.home","state":"disarmed","attributes":{"friendly_name":"Home Alarm","supported_features":3}}"#
    private static let lockJSON = #"{"entity_id":"lock.front","state":"locked","attributes":{"friendly_name":"Front Door"}}"#
    private static let garageJSON = #"{"entity_id":"cover.garage","state":"closed","attributes":{"friendly_name":"Garage","device_class":"garage","supported_features":11}}"#

    private static func reading(_ id: String, _ json: String) -> HaStateReading {
        HaStateReading(entityID: id, json: json, checkedAt: checked)
    }
    private static func config(doors: [String], garage: String? = garageID) -> HaConfig {
        let json = String(data: try! JSONEncoder().encode(doors), encoding: .utf8)!
        return HaConfig(baseUrl: "https://example.invalid", token: "inert", entityId: panelID,
                        lockId: lockID, lockName: "Front Door", doorIdsJson: json, doorsChosen: true, garageId: garage)
    }
    private static func snapshot(doors: [String], garage: String? = garageID,
                                 sensors: [String: String], failures: [String: HaStateFailure] = [:]) -> AlarmSnapshot {
        var readings = [panelID: reading(panelID, panelJSON), lockID: reading(lockID, lockJSON),
                        garageID: reading(garageID, garageJSON)]
        for (id, json) in sensors { readings[id] = reading(id, json) }
        let context = HaStoreSnapshot(config: config(doors: doors, garage: garage), scope: "scope",
                                      readings: readings, alarmRevision: "rev", failures: failures)
        return alarmStoredSnapshot(context, now: now, zone: zone, locale: locale)
    }
    private static func door(_ id: String, _ name: String, _ state: String, minutesAgo: Int = 70) -> AlarmHouseReading {
        AlarmHouseReading(id: id, door: doorFromState(sensorJSON(id, name, state, minutesAgo: minutesAgo)))
    }
    private static let main = "binary_sensor.main_door", deck = "binary_sensor.deck_door"
    private static let pantry = "binary_sensor.pantry_door", garageSensor = "binary_sensor.garage_door"

    @Test("The table leaves out the doors with a body row: the front door lock and the garage")
    func excludesBodyRows() throws {
        let doors = [Self.lockID, Self.garageID, Self.garageSensor, Self.main, Self.deck, Self.pantry, "lock.back"]
        #expect(alarmHouseDoorIDs(Self.config(doors: doors)) == [Self.garageSensor, Self.main, Self.deck, Self.pantry])
        let snapshot = Self.snapshot(doors: doors, sensors: [
            Self.garageSensor: Self.sensorJSON(Self.garageSensor, "Garage Door Sensor", "off"),
            Self.main: Self.sensorJSON(Self.main, "Main Door", "off"),
            Self.deck: Self.sensorJSON(Self.deck, "Deck Door", "off"),
            Self.pantry: Self.sensorJSON(Self.pantry, "Pantry Door", "off")])
        let house = try #require(snapshot.house)
        // The garage's own contact sensor is the garage: it has its row in the body.
        #expect(house.rows.map(\.name) == ["Main", "Deck", "Pantry"])
        #expect(house.rows.map(\.value) == ["Shut", "Shut", "Shut"])
        #expect(!house.stale)
        #expect(house.openLine == nil)
        #expect(snapshot.garage != nil)
    }

    @Test("No house doors: no table, and the rail keeps today's layout")
    func noHouseDoors() {
        #expect(Self.snapshot(doors: [Self.lockID, Self.garageID], sensors: [:]).house == nil)
        #expect(Self.snapshot(doors: [], sensors: [:]).house == nil)
    }

    @Test("Beside the garage at most three rows: two doors and Others")
    func foldsIntoOthersBesideGarage() throws {
        let readings = [Self.door(Self.main, "Main Door", "off"), Self.door(Self.deck, "Deck Door", "on"),
                        Self.door(Self.pantry, "Pantry Door", "off"), Self.door("binary_sensor.side_door", "Side Door", "on", minutesAgo: 5)]
        let table = try #require(alarmHouseTable(readings, garageTitle: "Garage",
            limit: alarmHouseRowLimit(hasGarage: true), panelStale: false, now: Self.now))
        // Open longest first, then the rest fold into "Others".
        #expect(table.rows.map(\.name) == ["Deck", "Side", "Others"])
        #expect(table.rows.map(\.value) == ["Open 1h", "Open 5m", "All shut"])
        #expect(table.rows.map(\.open) == [true, true, false])
        #expect(table.openLine == "2 open")
    }

    @Test("Others counts the open doors it hides, and never says all shut over a silent one")
    func othersSummary() throws {
        let open = [Self.door(Self.main, "Main Door", "on"), Self.door(Self.deck, "Deck Door", "on"),
                    Self.door(Self.pantry, "Pantry Door", "on", minutesAgo: 3)]
        let openTable = try #require(alarmHouseTable(open, garageTitle: "Garage", limit: 2, panelStale: false, now: Self.now))
        #expect(openTable.rows.last == AlarmHouseRow(name: "Others", value: "2 open", open: true))
        let silent = [Self.door(Self.main, "Main Door", "off"), Self.door(Self.deck, "Deck Door", "off"),
                      AlarmHouseReading(id: Self.pantry, door: nil)]
        let silentTable = try #require(alarmHouseTable(silent, garageTitle: nil, limit: 2, panelStale: false, now: Self.now))
        #expect(silentTable.rows.map(\.name) == ["Pantry", "Others"])
        #expect(silentTable.rows.map(\.value) == ["No signal", "All shut"])
    }

    @Test("Exactly as many doors as rows: all shown in saved order, no Others")
    func fullTableNoOthers() throws {
        let readings = [Self.door(Self.main, "Main Door", "off"), Self.door(Self.deck, "Deck Door", "on"),
                        Self.door(Self.pantry, "Pantry Door", "off")]
        let table = try #require(alarmHouseTable(readings, garageTitle: "Garage", limit: 3, panelStale: false, now: Self.now))
        #expect(table.rows.map(\.name) == ["Main", "Deck", "Pantry"])
        #expect(table.openLine == "Deck open")
    }

    @Test("Open says how long, bold and underlined; unknown and unread say No signal")
    func wording() throws {
        let readings = [Self.door(Self.main, "Main Door", "on", minutesAgo: 3),
                        Self.door(Self.deck, "Deck Door", "unknown"),
                        Self.door(Self.pantry, "Pantry Door", "unavailable"),
                        AlarmHouseReading(id: "binary_sensor.side_door", door: nil)]
        let table = try #require(alarmHouseTable(readings, garageTitle: nil, limit: 4, panelStale: false, now: Self.now))
        #expect(table.rows.map(\.value) == ["Open 3m", "No signal", "No signal", "No signal"])
        #expect(table.rows.map(\.open) == [true, false, false, false])
        #expect(table.rows.map(\.name).last == "Side")
        #expect(table.rows[0].spoken == "Main, open 3 minutes")
        #expect(table.rows[1].spoken == "Deck, no signal")
        #expect(houseOpenLength(30).short == "1m")
        #expect(houseOpenLength(2 * 3600).short == "2h")
        #expect(houseOpenLength(26 * 3600) == ("1d", "1 day"))
    }

    @Test("No garage: the table takes one more door, and a garage sensor has its row in it")
    func noGarage() throws {
        let doors = [Self.lockID, Self.garageSensor, Self.main, Self.deck, Self.pantry]
        let snapshot = Self.snapshot(doors: doors, garage: "", sensors: [
            Self.garageSensor: Self.sensorJSON(Self.garageSensor, "Garage Door", "on", minutesAgo: 3),
            Self.main: Self.sensorJSON(Self.main, "Main Door", "off"),
            Self.deck: Self.sensorJSON(Self.deck, "Deck Door", "off"),
            Self.pantry: Self.sensorJSON(Self.pantry, "Pantry Door", "off")])
        #expect(snapshot.garage == nil)
        let house = try #require(snapshot.house)
        #expect(alarmHouseRowLimit(hasGarage: false) == 4)
        #expect(house.rows.map(\.name) == ["Garage", "Main", "Deck", "Pantry"])
        #expect(house.rows.map(\.value) == ["Open 3m", "Shut", "Shut", "Shut"])
        #expect(house.openLine == "Garage open")
    }

    @Test("A failed read keeps the last known value and dims the table")
    func failedReadIsLastKnown() throws {
        let snapshot = Self.snapshot(doors: [Self.main], sensors: [Self.main: Self.sensorJSON(Self.main, "Main Door", "off")],
            failures: [Self.main: HaStateFailure(message: "Can't reach Home Assistant", checkedAt: Self.now)])
        let house = try #require(snapshot.house)
        #expect(house.rows == [AlarmHouseRow(name: "Main", value: "Shut")])
        #expect(house.stale)
    }

    @Test("Doors sharing a label are one row, open if either is")
    func mergesSameLabel() throws {
        let readings = [Self.door("binary_sensor.deck", "Deck", "off"), Self.door(Self.deck, "Deck Door", "on")]
        let table = try #require(alarmHouseTable(readings, garageTitle: nil, limit: 4, panelStale: false, now: Self.now))
        #expect(table.rows == [AlarmHouseRow(name: "Deck", value: "Open 1h", open: true, spoken: "Deck, open 1 hour")])
    }

    @Test("A door with no signal is never hidden by a shut door of the same name (QA-265)",
          arguments: [["off", "unavailable"], ["unavailable", "off"]])
    func sameNameNoSignal(states: [String]) throws {
        let decks = [Self.door("binary_sensor.deck_a", "Deck", states[0]), Self.door("binary_sensor.deck_b", "Deck", states[1])]
        let table = try #require(alarmHouseTable(decks, garageTitle: nil, limit: 4, panelStale: false, now: Self.now))
        #expect(table.rows.map(\.name) == ["Deck"])
        #expect(table.rows.map(\.value) == ["No signal"])
        #expect(table.rows.map(\.spoken) == ["Deck, no signal"])
        #expect(table.openLine == nil)
        // Folded into "Others" behind the open doors.
        let opens = [Self.door(Self.main, "Main", "on"), Self.door(Self.pantry, "Pantry", "on")]
        let folded = try #require(alarmHouseTable(opens + decks + [Self.door("binary_sensor.side", "Side", "off")],
                                                  garageTitle: nil, limit: 3, panelStale: false, now: Self.now))
        #expect(folded.rows.map(\.name) == ["Main", "Pantry", "Others"])
        #expect(folded.rows.last?.value == "No signal")
    }

    @Test("Of doors with one name, open still comes before no signal, and all shut is Shut (QA-265)",
          arguments: [(["on", "unavailable"], "Open 3m"), (["unavailable", "on"], "Open 3m"), (["off", "off"], "Shut")])
    func sameNameOpenFirst(states: [String], value: String) throws {
        let decks = [Self.door("binary_sensor.deck_a", "Deck", states[0], minutesAgo: 3),
                     Self.door("binary_sensor.deck_b", "Deck", states[1], minutesAgo: 3)]
        let table = try #require(alarmHouseTable(decks, garageTitle: nil, limit: 4, panelStale: false, now: Self.now))
        #expect(table.rows.map(\.value) == [value])
    }

    @Test("Labels drop a trailing door; a blank name reads Door")
    func labels() {
        #expect(alarmHouseLabel("Main Door") == "Main")
        #expect(alarmHouseLabel("back DOOR ") == "back")
        #expect(alarmHouseLabel("Door") == "Door")
        #expect(alarmHouseLabel("  ") == "Door")
        #expect(alarmHouseLabel("Side gate") == "Side gate")
    }

    @Test("The fetch reads the house doors beside the panel, front door and garage")
    func fetchReadsHouseDoors() async throws {
        let replies = [Self.panelID: Self.panelJSON, Self.lockID: Self.lockJSON, Self.garageID: Self.garageJSON,
                       Self.main: Self.sensorJSON(Self.main, "Main Door", "off"),
                       Self.deck: #"{"entity_id":"binary_sensor.other","state":"on","attributes":{"device_class":"door"}}"#]
        let result = await fetchAlarmReadings(Self.config(doors: [Self.main, Self.deck]), now: Self.now) { id in
            replies[id] ?? ""
        }
        #expect(result.houseIDs == [Self.main, Self.deck])
        #expect(result.errors[Self.deck] != nil)
        #expect(result.errors[Self.panelID] == nil)
        let house = try #require(result.snapshot(now: Self.now, zone: Self.zone, locale: Self.locale).house)
        #expect(house.rows.map(\.value) == ["Shut", "No signal"])
    }

    /// The panel in `state`, changed 70 minutes ago (8:36 AM), with Main shut and the deck
    /// opened `deckMinutesAgo` minutes ago (nil: shut).
    private static func causeSnapshot(_ state: String, deckMinutesAgo: Int?, pantryOpen: Bool = false,
                                      operation: AlarmOperation? = nil) -> AlarmSnapshot {
        let changed = ISO8601DateFormatter().string(from: now.addingTimeInterval(-70 * 60))
        let panel = #"{"entity_id":"alarm_control_panel.home","state":"\#(state)","last_changed":"\#(changed)","#
            + #""attributes":{"friendly_name":"Home Alarm","supported_features":3}}"#
        var readings = [panelID: reading(panelID, panel), lockID: reading(lockID, lockJSON), garageID: reading(garageID, garageJSON),
                        main: reading(main, sensorJSON(main, "Main Door", "off")),
                        deck: reading(deck, sensorJSON(deck, "Deck Door", deckMinutesAgo == nil ? "off" : "on",
                                                       minutesAgo: deckMinutesAgo ?? 70))]
        readings[pantry] = reading(pantry, sensorJSON(pantry, "Pantry Door", pantryOpen ? "on" : "off", minutesAgo: 5))
        let context = HaStoreSnapshot(config: config(doors: [main, deck, pantry]), scope: "scope",
                                      readings: readings, alarmRevision: "rev", alarmOperation: operation)
        return alarmStoredSnapshot(context, now: now, zone: zone, locale: locale)
    }
    private static func failedArm() -> AlarmOperation {
        AlarmOperation(entityID: panelID, action: "armHome", startedAt: now, error: "Service rejected: check Home Assistant")
    }

    @Test("A failed arm names the open door under Didn't arm, as Android does")
    func failedArmNamesDoor() {
        let snapshot = Self.causeSnapshot("disarmed", deckMinutesAgo: 70, operation: Self.failedArm())
        #expect(snapshot.railDetail == "Didn't arm\nDeck open")
        #expect(snapshot.railDetailSpoken == "Didn't arm, Deck open")
        let two = Self.causeSnapshot("disarmed", deckMinutesAgo: 70, pantryOpen: true, operation: Self.failedArm())
        #expect(two.railDetail == "Didn't arm\n2 doors open")
    }

    @Test("A door names the cause only when it was open before the tap, and reads so now (QA-292)")
    func failedArmOtherCause() {
        func tapped(minutesAgo: Int) -> AlarmOperation {
            var operation = Self.failedArm()
            operation.startedAt = Self.now - Double(minutesAgo * 60)
            return operation
        }
        // The Deck opened 10 minutes ago: after an Arm tapped 11 minutes ago, before one tapped 9 ago.
        #expect(Self.causeSnapshot("disarmed", deckMinutesAgo: 10, operation: tapped(minutesAgo: 11)).railDetail == "Didn't arm")
        #expect(Self.causeSnapshot("disarmed", deckMinutesAgo: 10, operation: tapped(minutesAgo: 9)).railDetail == "Didn't arm\nDeck open")
        // One of two opened since: neither count nor name is what the arm met.
        #expect(Self.causeSnapshot("disarmed", deckMinutesAgo: 70, pantryOpen: true, operation: tapped(minutesAgo: 6)).railDetail == "Didn't arm")
        // A reading that failed can't say the door is open.
        let open = Self.door(Self.deck, "Deck Door", "on")
        #expect(alarmHouseTable([open], garageTitle: nil, limit: 3, panelStale: false, now: Self.now)?.openDoorsLine == "Deck open")
        let old = AlarmHouseReading(id: open.id, door: open.door, failed: true)
        #expect(alarmHouseTable([old], garageTitle: nil, limit: 3, panelStale: false, now: Self.now)?.openDoorsLine == nil)
    }

    @Test("A failed arm with every house door shut keeps today's line")
    func failedArmNoOpenDoor() {
        let snapshot = Self.causeSnapshot("disarmed", deckMinutesAgo: nil, operation: Self.failedArm())
        #expect(snapshot.railDetail == "Didn't arm")
        #expect(snapshot.railDetailSpoken == "Service rejected: check Home Assistant")
        // Another failure (a door command) is not about the house doors.
        let unlock = Self.causeSnapshot("disarmed", deckMinutesAgo: 70, operation: AlarmOperation(entityID: Self.lockID,
            action: "unlock", startedAt: Self.now, error: "Service rejected: check Home Assistant"))
        #expect(unlock.railDetail == "Didn't unlock")
    }

    @Test("The time line drops the state word the hero says, with or without the door table")
    func timeLineDropsStateWord() {
        let snapshot = Self.causeSnapshot("disarmed", deckMinutesAgo: nil)
        #expect(snapshot.railDetail == "at 8:36 AM")
        #expect(snapshot.railDetailSpoken == "Disarmed at 8:36 AM")
        // A failure or a trigger keeps its own lines.
        let failed = Self.causeSnapshot("disarmed", deckMinutesAgo: 70, operation: Self.failedArm())
        #expect(failed.railDetail == "Didn't arm\nDeck open")
        #expect(Self.causeSnapshot("triggered", deckMinutesAgo: 71).railDetail == "Deck · 8:36 AM")
        // No house doors: the same rule.
        var plain = Self.causeSnapshot("armed_home", deckMinutesAgo: nil)
        plain.house = nil
        #expect(plain.railDetail == "at 8:36 AM")
        #expect(plain.railDetailSpoken == "Armed at 8:36 AM")
    }

    @Test("Only a line saying when the state began loses its word")
    func timeLineRule() {
        #expect(alarmRailTimeLine("Disarmed at 8:36 AM") == "at 8:36 AM")
        #expect(alarmRailTimeLine("Armed at 8:36 AM") == "at 8:36 AM")
        #expect(alarmRailTimeLine("Triggered at 8:36 AM") == "at 8:36 AM")
        #expect(alarmRailTimeLine("Armed Mon 8:36 AM") == "Armed Mon 8:36 AM")
        #expect(alarmRailTimeLine("Exit delay") == "Exit delay")
        #expect(alarmRailTimeLine("Can't reach home") == "Can't reach home")
        #expect(alarmRailTimeLine("Didn't arm") == "Didn't arm")
        // A sentence that merely contains " at " is not a time line.
        #expect(alarmRailTimeLine("Look at the panel") == "Look at the panel")
        #expect(alarmRailTimeLine("Can't reach home\nArmed at 8:36 AM") == "Can't reach home\nat 8:36 AM")
    }

    @Test("A line that only repeats the answer is not drawn; VoiceOver still reads it")
    func lineRepeatingAnswerDropped() {
        var pending = Self.causeSnapshot("pending", deckMinutesAgo: nil)
        pending.house = nil
        #expect(pending.stateWord == "Entry delay")
        #expect(pending.railDetail == "")
        #expect(pending.railDetailSpoken == "Entry delay")
        var arming = Self.causeSnapshot("arming", deckMinutesAgo: nil)
        arming.house = nil
        #expect(arming.stateWord == "Arming…")
        #expect(arming.railDetail == "Exit delay")
        #expect(alarmRailDroppingAnswer("Arming", answer: "arming…") == "")
        #expect(alarmRailDroppingAnswer("Can't reach home\nArmed home", answer: "Armed home") == "Can't reach home")
    }

    @Test("Every line under the answer is set right, on the table's value edge")
    func detailTrailing() {
        #expect(Self.causeSnapshot("disarmed", deckMinutesAgo: nil).railDetailTrailing)
        #expect(Self.causeSnapshot("disarmed", deckMinutesAgo: 70, operation: Self.failedArm()).railDetailTrailing)
        var plain = Self.causeSnapshot("armed_away", deckMinutesAgo: nil)
        plain.house = nil
        #expect(plain.railDetailTrailing)
        // Not set up reads the same on every card.
        plain.setup = true
        #expect(!plain.railDetailTrailing)
    }

    @Test("A trigger's door is highlighted at the start of its line; nothing else is")
    func triggerHighlight() {
        let triggered = Self.causeSnapshot("triggered", deckMinutesAgo: 71)
        #expect(triggered.railDetailHighlight == "Deck")
        #expect(triggered.railDetail.hasPrefix("Deck" + GarageText.separator))
        #expect(Self.causeSnapshot("triggered", deckMinutesAgo: 90).railDetailHighlight == nil)
        #expect(Self.causeSnapshot("disarmed", deckMinutesAgo: 70, operation: Self.failedArm()).railDetailHighlight == nil)
        #expect(Self.causeSnapshot("disarmed", deckMinutesAgo: nil).railDetailHighlight == nil)
    }

    @Test("A failed door command never hides the door that set the alarm off")
    func triggerCauseBeatsDoorFailure() {
        let unlock = AlarmOperation(entityID: Self.lockID, action: "unlock", startedAt: Self.now,
                                    error: "Service rejected: check Home Assistant")
        let snapshot = Self.causeSnapshot("triggered", deckMinutesAgo: 71, operation: unlock)
        #expect(snapshot.railDetail == "Deck · 8:36 AM")
        #expect(snapshot.railDetailHighlight == "Deck")
        #expect(snapshot.alarmKeyTitle(for: "unlock") == AlarmKeyText.tryAgain)
    }

    @Test("A trigger names the door that opened as it went off")
    func triggerNamesDoor() {
        let snapshot = Self.causeSnapshot("triggered", deckMinutesAgo: 71)
        #expect(snapshot.house?.triggerCause == "Deck")
        #expect(snapshot.railDetail == "Deck · 8:36 AM")
        #expect(snapshot.railDetailSpoken == "Deck · 8:36 AM")
    }

    @Test("A trigger with no house door opening in its window keeps the plain time line")
    func triggerWithoutHouseCause() {
        // Open since well before the trigger, or not open at all: not the cause.
        #expect(Self.causeSnapshot("triggered", deckMinutesAgo: 90).railDetail == "at 8:36 AM")
        #expect(Self.causeSnapshot("triggered", deckMinutesAgo: nil).railDetail == "at 8:36 AM")
        // A door open as the panel is armed (not triggered) is never a cause.
        #expect(Self.causeSnapshot("armed_home", deckMinutesAgo: 70).railDetail == "at 8:36 AM")
    }

    @Test("The garage body row says Shut, the table's word")
    func garageSaysShut() throws {
        let garage = try #require(Self.causeSnapshot("disarmed", deckMinutesAgo: nil).garage)
        #expect(garage.state == "Shut")
        #expect(alarmGarageStatusLines(garage) == ["Shut"])
    }

    @Test("A snapshot saved before the door table still decodes")
    func oldSnapshotDecodes() throws {
        let encoded = try #require(try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(AlarmSnapshot.sample)) as? [String: Any])
        #expect(encoded["house"] == nil)
        let decoded = try JSONDecoder().decode(AlarmSnapshot.self, from: JSONSerialization.data(withJSONObject: encoded))
        #expect(decoded.house == nil)
    }
}
