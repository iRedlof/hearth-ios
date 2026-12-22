import SwiftUI
import WidgetKit
import HearthKit

/// The compact Thermostat's render fixtures (`thermostat-compact-<state>`), mapped from inert
/// climate states by the production mapper: the approved mock's thermostat "Home" in Heat,
/// heating to 70 at 69.5°, rooms Upstairs 71° and Downstairs 68°, outside 47° and cloudy. No
/// fixture has an entity or opening evidence, so a key on one reaches no thermostat.
enum CompactThermostatFixtures {
    static let states = ["heat", "auto", "heat-only", "off", "pending", "setup", "long-names",
                         "failed-off", "auto-metric"]
    static let outside = CompactOutside(temperature: 47, condition: "cloudy")
    /// The metric fixture's outside: 8 °C and cloudy.
    private static let outsideMetric = CompactOutside(temperature: 8, condition: "cloudy")

    /// The outside weather a fixture's header shows.
    static func outside(_ state: String) -> CompactOutside { state == "auto-metric" ? outsideMetric : outside }
    private static let now = Date(timeIntervalSince1970: 1_792_515_600)
    private static let allModes = ["heat", "cool", "heat_cool", "off"]

    static func catalog() -> [(String, AnyView)] {
        states.map {
            ("thermostat-compact-" + $0, AnyView(CompactThermostatFixtureView(snap: snapshot($0), outside: outside($0))))
        }
    }

    static func snapshot(_ state: String) -> ThermostatSnapshot {
        switch state {
        case "auto": mapped(climate("heat_cool", action: "idle", low: 68, high: 74))
        case "heat-only": mapped(climate("heat", action: "heating", target: 70, modes: ["heat", "off"]))
        case "off": mapped(climate("off", action: "off"))
        case "pending":
            climateApplyingOperation(snapshot("heat"),
                                     ClimateOperation(entityID: "", action: "heatUp", startedAt: now, id: "fixture"))
        case "failed-off":
            climateApplyingOperation(mapped(climate("off", action: "off")),
                                     ClimateOperation(entityID: "", action: "mode", startedAt: now, id: "fixture",
                                                      error: "Couldn't update thermostat"))
        case "auto-metric":
            // A half-degree Celsius range: the widest Auto value the small bar has to hold (I5).
            mapped(ClimateState(mode: "heat_cool", action: "idle", current: 22.5, humidity: nil, target: nil,
                                low: 21.5, high: 24.5, fanMode: nil, fanModes: [], modes: allModes,
                                min: 7, max: 35, step: 0.5, lastChanged: nil), up: "22°", down: "21°")
        case "setup": ThermostatFetchResult(setup: true).snapshot(now: now)
        case "long-names": mapped(climate("heat", action: "heating", target: 70), downstairs: "Downstairs Living Room")
        default: mapped(climate("heat", action: "heating", target: 70))
        }
    }

    private static func climate(_ mode: String, action: String, target: Double? = nil, low: Double? = nil,
                                high: Double? = nil, modes: [String] = allModes) -> ClimateState {
        ClimateState(mode: mode, action: action, current: 69.5, humidity: nil, target: target, low: low, high: high,
                     fanMode: nil, fanModes: [], modes: modes, min: 45, max: 95, step: 1, lastChanged: nil)
    }

    private static func mapped(_ state: ClimateState, downstairs: String = "Downstairs",
                               up: String = "71°", down: String = "68°") -> ThermostatSnapshot {
        thermostatSnapshot(state, name: "Home", now: now, stale: false, checkedAt: now,
                           sensors: [ThermostatSensor(name: "Upstairs Temperature", value: up, id: "sensor.up"),
                                     ThermostatSensor(name: "\(downstairs) Temperature", value: down, id: "sensor.down")])
    }
}

/// A fixture in whatever slot it is drawn in: the slot's size picks the family, as WidgetKit's
/// would (Home Screen small or medium, Lock Screen rectangular or circular). The medium slot draws
/// what the medium widget draws, the Beacon Thermostat, for the same reading: the compact design is
/// the small square's and the Lock Screen's only.
struct CompactThermostatFixtureView: View {
    let snap: ThermostatSnapshot
    let outside: CompactOutside?

    static func family(for size: CGSize) -> WidgetFamily {
        let wide = size.width > size.height * 1.5
        if size.height <= CtScale.lockReference * 1.3 { return wide ? .accessoryRectangular : .accessoryCircular }
        return wide ? .systemMedium : .systemSmall
    }

    var body: some View {
        GeometryReader { geometry in
            let family = Self.family(for: geometry.size)
            if family == .systemMedium {
                ThermostatBeaconView(snap, inlinePicker: true)
            } else {
                CompactThermostatWidgetView(snap, outside: outside, family: family,
                                            readingsLink: family == .systemSmall ? Self.liveReadingsLink : nil)
            }
        }
    }

    /// The tap proof's live fixture (`-parityLiveKeys`): the square's "›" opens the readings page
    /// for an unavailable reading (no ticket is stored for a fixture). Otherwise none: a capture.
    private static var liveReadingsLink: URL? {
        #if DEBUG
        ParityCatalog.widgetSelection(prefix: "thermostat")?.liveKeys == true ? thermostatReadingsURL(for: .unavailable) : nil
        #else
        nil
        #endif
    }
}
