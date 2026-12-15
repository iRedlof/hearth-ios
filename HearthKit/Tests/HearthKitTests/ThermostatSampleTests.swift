import Testing
@testable import HearthKit

/// The medium Beacon draws `sample` (gallery, placeholder, previews) exactly as before the compact
/// Thermostat; the compact small and Lock Screen draw `compactSample` (owner, 2026-12-15).
@Suite("Thermostat samples")
struct ThermostatSampleTests {
    @Test("The medium sample is the pre-compact Beacon sample")
    func mediumSampleIsTheBeaconSample() {
        let sample = ThermostatSnapshot.sample
        #expect(sample.status == "Holding 64–70°")
        #expect(sample.tone == .violet)
        #expect(sample.roomTemp == "71°")
        #expect(sample.heatSetpoint == "64°" && sample.coolSetpoint == "70°")
        #expect(sample.mode == "Auto" && sample.fan == "Auto")
        #expect(sample.sensors.map(\.name) == ["Outside", "Bedroom", "Thermo"])
        // Not mapped from a reading: the compact raw fields stay empty.
        #expect(sample.hvacMode.isEmpty && sample.current == nil)
    }

    @Test("The compact sample is a separate mapped reading")
    func compactSampleIsSeparate() {
        let compact = ThermostatSnapshot.compactSample
        #expect(compact != .sample)
        #expect(compact.hvacMode == "heat")
        #expect(compact.current == 69.5 && compact.target == 70)
        #expect(compact.sensors.map(\.name) == ["Upstairs", "Downstairs"])
    }
}
