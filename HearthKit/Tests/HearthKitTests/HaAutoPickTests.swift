import Foundation
import Testing
@testable import HearthKit

@Suite("After sign-in: devices picked by themselves when it's clear")
struct HaAutoPickTests {
    private let signedIn = HaConfig(baseUrl: "https://home.example.com", token: "", entityId: "", refreshToken: "r")

    private func state(_ id: String, _ value: String = "off", name: String, _ extra: [String: Any] = [:]) -> [String: Any] {
        var attributes = extra
        attributes["friendly_name"] = name
        return ["entity_id": id, "state": value, "attributes": attributes]
    }

    private func json(_ rows: [[String: Any]]) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: rows), encoding: .utf8)!
    }

    private func temperature(_ id: String, _ name: String, _ value: String = "70") -> [String: Any] {
        state(id, value, name: name, ["device_class": "temperature", "unit_of_measurement": "°F"])
    }

    /// One of each, plus a garage and a gate, and four temperature sensors.
    private var house: String {
        json([
            state("alarm_control_panel.home", "disarmed", name: "Home Alarm"),
            state("lock.front_door", "locked", name: "Front Door"),
            state("cover.garage_door", "closed", name: "Garage", ["device_class": "garage"]),
            state("cover.side_gate", "closed", name: "Side gate", ["device_class": "gate"]),
            state("cover.blinds", "open", name: "Blinds", ["device_class": "blind"]),
            state("climate.hallway", "heat", name: "Thermo"),
            temperature("sensor.hallway", "Hallway"),
            temperature("sensor.bedroom", "Bedroom"),
            temperature("sensor.outside", "Outside"),
            temperature("sensor.attic", "Attic", "unavailable"),
            temperature("sensor.office", "Office"),
            state("sensor.phone_battery", "80", name: "Phone", ["device_class": "battery", "unit_of_measurement": "%"]),
        ])
    }

    @Test("one candidate is sure; several wait for a confirm with a best guess")
    func proposals() {
        let found = HaAutoPick.proposals(config: signedIn, statesJSON: house)
        #expect(found.map(\.slot) == [.alarm, .frontDoor, .garage, .thermostat, .roomSensors])
        let bySlot = Dictionary(uniqueKeysWithValues: found.map { ($0.slot, $0) })
        #expect(bySlot[.alarm]?.isSure == true)
        #expect(bySlot[.frontDoor]?.isSure == true)
        #expect(bySlot[.thermostat]?.guess == ["climate.hallway"])
        // garage + gate: not sure, the garage-class one is the guess; the blind is never a garage
        #expect(bySlot[.garage]?.isSure == false)
        #expect(bySlot[.garage]?.candidates.map(\.id) == ["cover.garage_door", "cover.side_gate"])
        #expect(bySlot[.garage]?.guess == ["cover.garage_door"])
        // four temperature sensors (only numeric °F/°C), more than the card's three: confirm, the
        // three that report pre-selected; the battery is not a room sensor
        #expect(bySlot[.roomSensors]?.isSure == false)
        #expect(bySlot[.roomSensors]?.candidates.count == 4)   // the unavailable attic has no number
        #expect(bySlot[.roomSensors]?.guess == ["sensor.bedroom", "sensor.hallway", "sensor.office"])
        #expect(Set(HaAutoPick.surePicks(found).keys) == [.alarm, .frontDoor, .thermostat])
    }

    @Test("a slot already decided is never proposed or replaced")
    func keepsChoices() {
        var config = signedIn
        config.entityId = "alarm_control_panel.other"
        config.garageId = ""       // None chosen
        config.lockId = "lock.back"
        let found = HaAutoPick.proposals(config: config, statesJSON: house)
        #expect(!found.map(\.slot).contains(.alarm))
        #expect(!found.map(\.slot).contains(.garage))
        #expect(!found.map(\.slot).contains(.frontDoor))
        let applied = HaAutoPick.applying([.alarm: ["alarm_control_panel.home"], .garage: ["cover.garage_door"]], to: config)
        #expect(applied.entityId == "alarm_control_panel.other")
        #expect(applied.garageId == "")
    }

    @Test("applying fills each slot, the lock with its name; None for an optional one")
    func applying() {
        let picks: [HaPickSlot: [String]] = [.alarm: ["alarm_control_panel.home"], .frontDoor: ["lock.front_door"],
                                             .garage: [], .thermostat: ["climate.hallway"],
                                             .roomSensors: ["sensor.a", "sensor.b", "sensor.c", "sensor.d"]]
        let applied = HaAutoPick.applying(picks, to: signedIn, names: ["lock.front_door": "Front Door"])
        #expect(applied.entityId == "alarm_control_panel.home")
        #expect(applied.lockId == "lock.front_door")
        #expect(applied.lockName == "Front Door")
        #expect(applied.garageId == "")
        #expect(applied.climateId == "climate.hallway")
        #expect(applied.sensorIds == ["sensor.a", "sensor.b", "sensor.c"])
        #expect(applied.isComplete)
    }

    @Test("best guesses: a lock called front, a thermostat that is on, sensors that report")
    func guesses() {
        let rows = json([
            state("lock.back_door", "locked", name: "Back door"),
            state("lock.front", "locked", name: "Main entrance front"),
            state("climate.attic", "off", name: "Attic"),
            state("climate.living", "heat", name: "Living"),
        ])
        let found = HaAutoPick.proposals(config: signedIn, statesJSON: rows)
        #expect(found.first { $0.slot == .frontDoor }?.guess == ["lock.front"])
        #expect(found.first { $0.slot == .thermostat }?.guess == ["climate.living"])
        // no temperature sensors: nothing proposed for them
        #expect(!found.map(\.slot).contains(.roomSensors))
    }

    @Test("room sensors only alongside a thermostat; three or fewer are sure")
    func sensors() {
        let noClimate = json([temperature("sensor.hallway", "Hallway")])
        #expect(HaAutoPick.proposals(config: signedIn, statesJSON: noClimate).isEmpty)
        let small = json([state("climate.hall", "heat", name: "Hall"), temperature("sensor.hallway", "Hallway"),
                          temperature("sensor.bedroom", "Bedroom")])
        let sensors = HaAutoPick.proposals(config: signedIn, statesJSON: small).first { $0.slot == .roomSensors }
        #expect(sensors?.isSure == true)
        #expect(sensors?.guess == ["sensor.bedroom", "sensor.hallway"])
        #expect(sensors?.names(of: sensors?.guess ?? []) == "Bedroom and Hallway")
    }

    @Test("an error body or nothing found proposes nothing")
    func nothing() {
        #expect(HaAutoPick.proposals(config: signedIn, statesJSON: #"{"message":"401"}"#).isEmpty)
        #expect(HaAutoPick.proposals(config: signedIn, statesJSON: "[]").isEmpty)
    }

    @Test("words: no ids, the widget page to change it on")
    func words() {
        #expect(HaPickSlot.garage.title == "Garage door")
        #expect(HaPickSlot.roomSensors.widgetName == "Thermostat")
        #expect(HaPickSlot.frontDoor.allowsNone && !HaPickSlot.alarm.allowsNone)
        let proposal = HaPickProposal(slot: .alarm, candidates: [HaEntity(id: "alarm_control_panel.x", name: "House")],
                                      guess: ["alarm_control_panel.x"])
        #expect(proposal.names(of: proposal.guess) == "House")
        #expect(proposal.names(of: []) == "None")
    }
}

@Suite("After sign-in: Your home opens only with something new to pick")
struct HaOffersPicksTests {
    private let states = #"""
    [{"entity_id":"alarm_control_panel.home","state":"disarmed","attributes":{"friendly_name":"Home Alarm"}},
     {"entity_id":"climate.hall","state":"heat","attributes":{"friendly_name":"Hall"}},
     {"entity_id":"sensor.hall","state":"70","attributes":{"friendly_name":"Hall","device_class":"temperature","unit_of_measurement":"°F"}}]
    """#
    private var fresh: HaConfig { HaConfig(baseUrl: "https://home.example.com", token: "", entityId: "", refreshToken: "r") }

    @Test("a fresh account with devices in Home Assistant: offered")
    func freshAccount() {
        #expect(HaAutoPick.hasOpenSlot(fresh))
        #expect(HaAutoPick.offersPicks(config: fresh, statesJSON: states))
    }

    @Test("everything already chosen (signing in again): never offered, no network look needed")
    func allChosen() {
        var config = fresh
        config.entityId = "alarm_control_panel.home"; config.lockId = "lock.front"; config.garageId = ""
        config.climateId = "climate.hall"; config.sensorsJson = #"["sensor.hall"]"#
        #expect(!HaAutoPick.hasOpenSlot(config))
        #expect(!HaAutoPick.offersPicks(config: config, statesJSON: states))
        // no thermostat chosen and none to have: empty room sensors don't count as open
        var noClimate = config
        noClimate.climateId = ""; noClimate.sensorsJson = "[]"
        #expect(HaAutoPick.hasOpenSlot(noClimate))   // the thermostat slot itself is open
        #expect(!HaAutoPick.offersPicks(config: noClimate, statesJSON: "[]"))
    }

    @Test("empty slots but Home Assistant has nothing for them: not offered (no 'nothing found' sheet)")
    func nothingToFill() {
        var config = fresh
        config.entityId = "alarm_control_panel.home"
        #expect(HaAutoPick.hasOpenSlot(config))
        #expect(!HaAutoPick.offersPicks(config: config,
            statesJSON: #"[{"entity_id":"alarm_control_panel.home","state":"disarmed","attributes":{}}]"#))
        #expect(!HaAutoPick.offersPicks(config: fresh, statesJSON: #"{"message":"error"}"#))
    }
}
