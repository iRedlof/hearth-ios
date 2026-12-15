import Testing
@testable import HearthKit

/// The medium Thermostat is the Beacon again; only the small and the Lock Screen are compact
/// (owner, 2026-12-15: "the only thing I requested was for the small one").
@Suite("Thermostat widget slots")
struct ThermostatWidgetSlotTests {
    @Test("The medium draws the Beacon, with its inline picker timeline and no weather read")
    func mediumIsTheBeacon() {
        let medium = ThermostatWidgetSlot.medium
        #expect(!medium.drawsCompact)
        #expect(medium.timelinesInlinePicker)
        #expect(!medium.readsOutsideWeather)
        #expect(!medium.reloadsAfterPendingCommand)
    }

    @Test("The small and the Lock Screen pair draw the compact Thermostat",
          arguments: [ThermostatWidgetSlot.small, .lockRectangular, .lockCircular])
    func compactSlots(slot: ThermostatWidgetSlot) {
        #expect(slot.drawsCompact)
        #expect(slot.reloadsAfterPendingCommand)
        #expect(!slot.timelinesInlinePicker)
    }

    @Test("Only the small reads the outside weather")
    func onlySmallReadsWeather() {
        #expect(ThermostatWidgetSlot.allCases.filter(\.readsOutsideWeather) == [.small])
    }
}
