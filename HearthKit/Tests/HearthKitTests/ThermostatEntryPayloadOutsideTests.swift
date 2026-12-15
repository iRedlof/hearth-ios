import Foundation
import Testing
@testable import HearthKit

/// The compact widget's outside weather rides on the entry payload (filled by the widget fetch,
/// set directly by the render fixtures); an entry built the old way has none.
@Suite("Thermostat entry payload outside weather")
struct ThermostatEntryPayloadOutsideTests {
    static func envelope() throws -> ThermostatLiveEnvelope {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = HaStateStore(directory: directory, initialConfig: nil)
        return thermostatEnvelope(try store.snapshot())
    }

    @Test("An entry built without weather has none")
    func outsideDefaultsToNone() throws {
        let payload = ThermostatEntryPayload(date: .now, envelope: try Self.envelope(), destination: .inert)
        #expect(payload.outside == nil)
    }

    @Test("The weather set on an entry is the one the compact model reads")
    func outsideReachesTheModel() throws {
        var payload = ThermostatEntryPayload(date: .now, envelope: try Self.envelope(), destination: .inert)
        payload.outside = CompactOutside(temperature: 47, condition: "cloudy")
        let model = compactThermostatModel(.compactSample, outside: payload.outside, family: .small)
        #expect(model.outside == CompactOutsideText(glyph: "cloud.fill", value: "47°", word: "Cloudy"))
    }
}
