import Foundation
import Testing
@testable import HearthKit

/// The compact Thermostat widget's outside weather (R5) and room labels (R6).
@Suite("Compact weather and rooms")
struct CompactWeatherTests {
    private static func json(_ text: String) -> Data { Data(text.utf8) }
    private struct Offline: Error {}

    @Test("A weather entity's state and temperature become the outside reading")
    func outsideWeatherParses() {
        let reading = compactOutside(stateJson: Self.json(
            #"{"state":"cloudy","attributes":{"temperature":47,"temperature_unit":"°F"}}"#))
        #expect(reading == CompactOutside(temperature: 47, condition: "cloudy"))
    }

    @Test("Unavailable, missing or non-numeric weather is dropped, and the status still shows")
    func outsideWeatherDropsWhenUnreadable() {
        let unreadable = [
            #"{"state":"unavailable","attributes":{"temperature":47}}"#,
            #"{"state":"unknown","attributes":{"temperature":47}}"#,
            #"{"state":"cloudy","attributes":{}}"#,
            #"{"state":"cloudy","attributes":{"temperature":"n/a"}}"#,
            #"{"state":"cloudy","attributes":{"temperature":true}}"#,
            #"{"state":"","attributes":{"temperature":47}}"#,
            #"{"attributes":{"temperature":47}}"#,
            #"not json"#,
        ]
        for text in unreadable { #expect(compactOutside(stateJson: Self.json(text)) == nil, "\(text)") }
        let snap = CompactThermostatModelTests.heat
        let model = compactThermostatModel(snap, outside: nil, family: .small)
        #expect(model.outside == nil)
        #expect(model.status.word == "Heating")
        #expect(model.status.glyph == "flame.fill")
    }

    @Test("Every weather choice survives a JSON round trip")
    func weatherChoiceRoundTrips() throws {
        for choice: CompactWeatherChoice in [.auto, .none, .entity("weather.home")] {
            let data = try JSONEncoder().encode(choice)
            #expect(try JSONDecoder().decode(CompactWeatherChoice.self, from: data) == choice)
        }
    }

    @Test("The Automatic template asks for the first weather entity id by entity id")
    func firstWeatherTemplateSortsByEntityID() {
        #expect(compactFirstWeatherTemplate.contains("states.weather"))
        #expect(compactFirstWeatherTemplate.contains("sort(attribute='entity_id')"))
        #expect(compactFirstWeatherTemplate.contains("map(attribute='entity_id')"))
        #expect(compactFirstWeatherTemplate.contains("first"))
    }

    @Test("Room labels drop a Temperature suffix; the short label drops 'stairs' or keeps the first word")
    func roomLabels() {
        #expect(compactRoomLabel("Upstairs Temperature") == ("Upstairs", "Up"))
        #expect(compactRoomLabel("Kitchen temp") == ("Kitchen", "Kitchen"))
        #expect(compactRoomLabel("Living Room") == ("Living Room", "Living"))
    }

    @Test("The picker's selection id maps to each choice and back")
    func weatherSelectionIDMaps() {
        #expect(compactWeatherSelectionID(.auto) == compactWeatherAutomaticID)
        #expect(compactWeatherSelectionID(.none) == "")
        #expect(compactWeatherSelectionID(.entity("weather.home")) == "weather.home")
        #expect(compactWeatherChoice(selectionID: compactWeatherAutomaticID) == .auto)
        #expect(compactWeatherChoice(selectionID: "") == CompactWeatherChoice.none)
        #expect(compactWeatherChoice(selectionID: "weather.home") == .entity("weather.home"))
        #expect(!compactIsWeatherEntityID(compactWeatherAutomaticID))
    }

    @Test("None reads nothing from Home Assistant")
    func noneReadsNothing() async throws {
        let calls = CallLog()
        let reading = try await compactOutsideReading(.none,
            template: { await calls.add("template \($0)"); return "weather.home" },
            state: { await calls.add("state \($0)"); return "" })
        #expect(reading == nil)
        #expect(await calls.entries.isEmpty)
    }

    @Test("A chosen entity is read directly, with no template")
    func entityReadsItsState() async throws {
        let calls = CallLog()
        let reading = try await compactOutsideReading(.entity("weather.home"),
            template: { _ in await calls.add("template"); return "" },
            state: { id in
                await calls.add("state \(id)")
                return #"{"state":"sunny","attributes":{"temperature":61.5}}"#
            })
        #expect(reading == CompactOutside(temperature: 61.5, condition: "sunny"))
        #expect(await calls.entries == ["state weather.home"])
    }

    @Test("Automatic renders the template once, then reads that entity")
    func automaticResolvesThenReads() async throws {
        let calls = CallLog()
        let reading = try await compactOutsideReading(.auto,
            template: { source in
                await calls.add(source == compactFirstWeatherTemplate ? "template" : "other template")
                return "  weather.forecast_home\n"
            },
            state: { id in
                await calls.add("state \(id)")
                return #"{"state":"rainy","attributes":{"temperature":52}}"#
            })
        #expect(reading == CompactOutside(temperature: 52, condition: "rainy"))
        #expect(await calls.entries == ["template", "state weather.forecast_home"])
    }

    @Test("Automatic with no weather entity reads nothing more")
    func automaticWithNoWeather() async throws {
        let calls = CallLog()
        let reading = try await compactOutsideReading(.auto,
            template: { _ in await calls.add("template"); return "" },
            state: { id in await calls.add("state \(id)"); return "" })
        #expect(reading == nil)
        #expect(await calls.entries == ["template"])
    }

    @Test("A reply that isn't a weather entity id is refused, never requested")
    func foreignIDsAreRefused() async {
        let calls = CallLog()
        await #expect(throws: CompactWeatherError.self) {
            try await compactOutsideReading(.auto, template: { _ in "{}" },
                state: { id in await calls.add("state \(id)"); return "" })
        }
        await #expect(throws: CompactWeatherError.self) {
            try await compactOutsideReading(.entity("sensor.outside/../x"), template: { _ in "" },
                state: { id in await calls.add("state \(id)"); return "" })
        }
        #expect(await calls.entries.isEmpty)
    }

    @Test("A failed read is thrown for the caller to log")
    func failuresPropagate() async {
        await #expect(throws: Offline.self) {
            try await compactOutsideReading(.entity("weather.home"), template: { _ in "" },
                state: { _ in throw Offline() })
        }
    }
}

private actor CallLog {
    private(set) var entries: [String] = []
    func add(_ entry: String) { entries.append(entry) }
}
