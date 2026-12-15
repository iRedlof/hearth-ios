import SwiftUI
import HearthKit

#if DEBUG
/// DEBUG only: `thermostat-compact-snapshot`, a read-only offline copy of a real Home Assistant's
/// thermostat, room sensors and weather (`climate-0.json`, `sensors-<n>.json`, `weather-0.json`,
/// each one `/api/states/<id>` reply) placed in Documents/thermostat-snapshot/. They go through
/// the production path: `ThermostatFetchResult.snapshot` (climate parse, sensors from their
/// friendly_name and state), `compactOutside(stateJson:)`, then `compactThermostatModel`. Nothing
/// is read when the folder is absent, and nothing here reaches a Release build.
enum CompactThermostatSnapshotFixture {
    static let id = "thermostat-compact-snapshot"

    static var directory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("thermostat-snapshot", isDirectory: true)
    }

    static func catalog() -> [(String, AnyView)] {
        guard let loaded = load() else { return [] }
        return [(id, AnyView(CompactThermostatFixtureView(snap: loaded.snapshot, outside: loaded.outside)))]
    }

    static func load(now: Date = .now) -> (snapshot: ThermostatSnapshot, outside: CompactOutside?)? {
        guard let climate = reading("climate-0.json", now: now) else { return nil }
        let sensors = (0..<3).compactMap { reading("sensors-\($0).json", now: now) }
        let readings = Dictionary(([climate] + sensors).map { ($0.entityID, $0) }) { first, _ in first }
        let result = ThermostatFetchResult(entityID: climate.entityID, sensorIDs: sensors.map(\.entityID),
                                           readings: readings)
        let weather = try? Data(contentsOf: directory.appendingPathComponent("weather-0.json"))
        return (result.snapshot(now: now), weather.flatMap(compactOutside(stateJson:)))
    }

    /// One saved state reply, keyed by its own `entity_id`.
    private static func reading(_ file: String, now: Date) -> HaStateReading? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(file)),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entityID = object["entity_id"] as? String,
              let json = String(data: data, encoding: .utf8) else { return nil }
        return HaStateReading(entityID: entityID, json: json, checkedAt: now)
    }
}

/// DEBUG only: draws a box over a room or thermostat name (the leading `width`, or all of it), so
/// renders of a real home's snapshot can be shared with the numbers visible and the names hidden.
struct CtNameMaskKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    var ctNameMask: Bool {
        get { self[CtNameMaskKey.self] }
        set { self[CtNameMaskKey.self] = newValue }
    }
}

private struct CtNameMask: ViewModifier {
    let width: CGFloat?
    @Environment(\.ctNameMask) private var masked

    func body(content: Content) -> some View {
        content.overlay(alignment: .leading) {
            if masked {
                Rectangle().fill(Color(red: 0.5, green: 0.5, blue: 0.5))
                    .frame(width: width).frame(maxWidth: width == nil ? .infinity : nil)
            }
        }
    }
}
#endif

extension View {
    /// A name (room, thermostat) that DEBUG snapshot renders box out; nothing in Release.
    @ViewBuilder func ctName(width: CGFloat? = nil) -> some View {
        #if DEBUG
        modifier(CtNameMask(width: width))
        #else
        self
        #endif
    }
}
