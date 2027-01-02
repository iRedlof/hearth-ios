import Foundation
import Testing
@testable import HearthKit

/// Which door sensor is the garage's own: Home Assistant's class and the name decide, both.
@Suite("The garage's own sensor has the class garage_door")
struct GarageDoorClassTests {
    typealias Sensor = (id: String, state: String, deviceClass: String?)
    private static let now = Date(timeIntervalSince1970: 1_792_601_160)
    private static let panel = "alarm_control_panel.home", opener = "cover.garage", entry = "binary_sensor.garage_door"

    private static func json(_ id: String, _ name: String, _ state: String, _ more: String) -> String {
        #"{"entity_id":"\#(id)","state":"\#(state)","last_changed":"\#(now.addingTimeInterval(-180).ISO8601Format())","#
            + #""attributes":{"friendly_name":"\#(name)"\#(more)}}"#
    }
    /// The card of a home with this garage and these sensors, all named `name`; `unread`: chosen, but not read yet.
    private static func card(_ openerSays: String, _ sensors: [Sensor], name: String = "Garage Door", unread: [String] = []) -> AlarmSnapshot {
        var readings: [String: HaStateReading] = [:]
        func add(_ id: String, _ json: String) { readings[id] = HaStateReading(entityID: id, json: json, checkedAt: now) }
        add(panel, json(panel, "Home Alarm", "disarmed", #","supported_features":3"#))
        add("lock.front", json("lock.front", "Front Door", "locked", ""))
        add(opener, json(opener, "Garage", openerSays, #","device_class":"garage","supported_features":11"#))
        for sensor in sensors { add(sensor.id, json(sensor.id, name, sensor.state, sensor.deviceClass.map { #","device_class":"\#($0)""# } ?? "")) }
        let doors = (sensors.map(\.id) + unread).map { "\"\($0)\"" }.joined(separator: ",")
        let config = HaConfig(baseUrl: "https://home.example", token: "fixture", entityId: panel, lockId: "lock.front", lockName: "Front Door",
                              doorIdsJson: "[\(doors)]", doorsChosen: true, garageId: opener)
        return alarmStoredSnapshot(HaStoreSnapshot(config: config, scope: "scope", readings: readings, alarmRevision: "rev"),
                                   now: now, zone: .gmt, locale: Locale(identifier: "en_US"))
    }
    /// The rows as "name: value".
    private static func rows(_ card: AlarmSnapshot) -> [String] { (card.house?.rows ?? []).map { "\($0.name): \($0.value)" } }

    @Test("A door named like the garage has its own row with its full name, and the garage's row is as without it",
          arguments: ["open", "closed"], [("on", "Garage Door: Open 3m"), ("off", "Garage Door: Shut")])
    func anotherDoor(opener: String, sensor: (says: String, row: String)) {
        let card = Self.card(opener, [(Self.entry, sensor.says, "door")])
        #expect(Self.rows(card) == [sensor.row])
        #expect(card.garage == Self.card(opener, []).garage)
        #expect(card.house?.openLine == (sensor.says == "on" ? "Garage Door open" : nil))
    }

    @Test("Without a class it is a door of its own: its row stays, as No signal", arguments: ["open", "closed"], ["on", "off"])
    func noClass(opener: String, says: String) {
        let card = Self.card(opener, [(Self.entry, says, nil)])
        #expect(Self.rows(card) == ["Garage Door: No signal"])
        #expect(card.garage == Self.card(opener, []).garage)
    }

    @Test("Chosen but not read yet: the same", arguments: ["open", "closed"])
    func neverRead(opener: String) {
        let card = Self.card(opener, [], unread: [Self.entry])
        #expect(Self.rows(card) == ["Garage Door: No signal"])
        #expect(card.garage == Self.card(opener, []).garage)
    }

    @Test("The garage's own sensor has no row while the garage's row speaks for it", arguments: [("open", "on"), ("open", "off"), ("closed", "off")])
    func ownSensor(opener: String, says: String) {
        let card = Self.card(opener, [(Self.entry, says, "garage_door")])
        #expect(Self.rows(card).isEmpty)
        #expect(card.garage == Self.card(opener, []).garage)
    }

    @Test("Two sensors of one name, one of them the garage's own: only the other has a row", arguments: ["open", "closed"], [false, true])
    func oneOfTwo(opener: String, ownFirst: Bool) {
        let own: Sensor = (Self.entry, "off", "garage_door"), other: Sensor = ("binary_sensor.side_entry", "on", "door")
        let card = Self.card(opener, ownFirst ? [own, other] : [other, own])
        #expect(Self.rows(card) == ["Garage Door: Open 3m"])
        #expect(card.garage == Self.card(opener, []).garage)
    }

    @Test("The class alone isn't enough: a garage door with another name keeps its row", arguments: ["open", "closed"])
    func otherName(opener: String) {
        #expect(Self.rows(Self.card(opener, [("binary_sensor.shed", "on", "garage_door")], name: "Shed Door")) == ["Shed: Open 3m"])
    }

    @Test("Only a sensor of the class garage_door is a garage door", arguments: [("garage_door", true), ("door", false), ("opening", false), ("window", false)])
    func reading(deviceClass: String, isGarage: Bool) throws {
        let sensor = try #require(doorFromState(Self.json(Self.entry, "Garage Door", "off", #","device_class":"\#(deviceClass)""#)))
        #expect(sensor.isGarageDoor == isGarage)
        let cover = try #require(doorFromState(Self.json(Self.opener, "Garage", "closed", #","device_class":"garage""#)))
        #expect(!cover.isGarageDoor)
    }
}
