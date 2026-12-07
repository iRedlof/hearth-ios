#if DEBUG
import Foundation
import HearthKit

/// `-demoCase <name>` (with `-demoHouse`): one variant of the demo house, matching the Android
/// SettingsFixtureActivity case of the same name, so the same Settings pages can be captured in the
/// same setups on both platforms (docs/RENDER-HARNESS.md). Each case trims or alters the seeded
/// Home Assistant config, the fake Home Assistant entities, or how the fake server answers. Without
/// the argument the demo house is unchanged. DEBUG only.
enum DemoHouseCase: String, CaseIterable {
    /// ChargePoint set up, no Home Assistant: no HaConfig is stored at all.
    case chargepointOnly
    /// Home Assistant connected, but it has no alarm panel (none picked, the lock not picked either).
    case haWithoutAlarm
    /// Home Assistant with only a lock for the Alarm card: no alarm panel, the front door picked.
    case lockOnly
    /// Home Assistant unreachable: every request fails to connect.
    case offline
    /// Home Assistant reachable, but discovery (`GET /api/states`) fails.
    case discoveryFailed
    /// Picks with some of their entities missing from Home Assistant.
    case pickerMissing
    /// More picked than a widget allows: 8 scripts (limit 6), 14 tiles (limit 12).
    case pickerOverLimit
    /// Modest picks (2 scripts, 2 tiles, 2 doors), for the pages and their picker sheets.
    case pickers
    /// The first run right after sign-in: an address and a session, nothing picked yet.
    case justSignedIn
    /// The first run after the device confirm was skipped: the sure picks saved, the garage (a
    /// garage and a gate) still to choose.
    case devicesSkipped

    static let argument = "-demoCase"

    /// The requested case, only while the demo house is active.
    static var current: DemoHouseCase? {
        guard DemoHouse.isActive else { return nil }
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: argument), index + 1 < arguments.count else { return nil }
        let name = arguments[index + 1]
        guard let value = DemoHouseCase(rawValue: name) else {
            NSLog("[DemoHouse] unknown -demoCase \(name); the demo house is unchanged")
            return nil
        }
        return value
    }

    // MARK: - Config

    /// The Home Assistant config this case stores; nil stores none (Home Assistant not set up).
    func config(from base: HaConfig) -> HaConfig? {
        var config = base
        switch self {
        case .chargepointOnly:
            return nil
        case .haWithoutAlarm:
            config.entityId = ""
            config.lockId = ""
            config.lockName = ""
        case .lockOnly:
            config.entityId = ""
        case .offline, .discoveryFailed:
            break
        case .pickerMissing:
            config.sensorsJson = DemoHouseCatalog.json(DemoHouseCatalog.sensorIDs + [Missing.sensor])
            config.scriptIdsJson = DemoHouseCatalog.json(DemoHouseCatalog.scriptIDs + [Missing.script])
            config.favouriteIdsJson = DemoHouseCatalog.json(DemoHouseCatalog.favouriteIDs + [Missing.favourite])
            config.lightPinsJson = DemoHouseCatalog.json(DemoHouseCatalog.lightPins + [Missing.light])
            config.doorIdsJson = DemoHouseCatalog.json(DemoHouseCatalog.doorIDs + [Missing.door])
            config.garageId = Missing.garage
        case .pickerOverLimit:
            config.scriptIdsJson = DemoHouseCatalog.json(OverLimit.scriptIDs)
            config.favouriteIdsJson = DemoHouseCatalog.json(OverLimit.favouriteIDs)
        case .justSignedIn:
            return HaConfig(baseUrl: base.baseUrl, token: base.token, entityId: "", refreshToken: base.refreshToken)
        case .devicesSkipped:
            var picked = HaConfig(baseUrl: base.baseUrl, token: base.token, entityId: DemoHouseCatalog.alarmID,
                                  refreshToken: base.refreshToken, lockId: DemoHouseCatalog.lockID,
                                  lockName: "Front Door", climateId: DemoHouseCatalog.climateID)
            picked.sensorsJson = DemoHouseCatalog.json(DemoHouseCatalog.sensorIDs)
            return picked
        case .pickers:
            config.scriptIdsJson = DemoHouseCatalog.json(Array(DemoHouseCatalog.scriptIDs.prefix(2)))
            config.favouriteIdsJson = DemoHouseCatalog.json(Array(DemoHouseCatalog.favouriteIDs.prefix(2)))
            config.doorIdsJson = DemoHouseCatalog.json(Array(DemoHouseCatalog.doorIDs.prefix(2)))
        }
        return config
    }

    /// The first run hasn't set ChargePoint up yet.
    var chargePointSignedOut: Bool { self == .justSignedIn || self == .devicesSkipped }

    /// The devices the first run's confirm left for Get started.
    var devicesToChoose: [HaPickSlot] { self == .devicesSkipped ? [.garage] : [] }

    // MARK: - Fake Home Assistant

    /// The entities `GET /api/states` lists in this case.
    func states(from base: [[String: Any]]) -> [[String: Any]] {
        switch self {
        case .haWithoutAlarm, .lockOnly:
            return base.filter { ($0["entity_id"] as? String)?.hasPrefix("alarm_control_panel.") != true }
        case .pickerOverLimit:
            return base + OverLimit.extraStates
        case .chargepointOnly, .offline, .discoveryFailed, .pickerMissing, .pickers, .justSignedIn, .devicesSkipped:
            return base
        }
    }

    /// Offline: no request reaches the server.
    var connectionFailure: URLError? {
        self == .offline ? URLError(.cannotConnectToHost) : nil
    }

    /// Discovery failed: the server answers, but its entity list is an error.
    func failsDiscovery(path: String) -> Bool {
        self == .discoveryFailed && path == "/api/states"
    }

    // MARK: - Fixture entities

    /// Picked, but no longer in Home Assistant.
    private enum Missing {
        static let sensor = "sensor.old_room_temperature"
        static let script = "script.retired_scene"
        static let favourite = "switch.old_heater"
        static let light = "light.old_lamp"
        static let door = "binary_sensor.shed_door"
        static let garage = "cover.old_garage_door"
    }

    /// Enough scripts and tiles to pick past the widgets' limits.
    private enum OverLimit {
        static let extraScripts: [(String, String)] = [
            ("script.morning_routine", "Morning routine"), ("script.away_mode", "Away mode"),
            ("script.welcome_home", "Welcome home"), ("script.vacuum_upstairs", "Vacuum upstairs")
        ]
        static let extraTiles: [(String, String)] = [
            ("switch.patio_heater", "Patio heater"), ("fan.office", "Office fan"),
            ("input_boolean.vacation_mode", "Vacation mode"), ("switch.dehumidifier", "Dehumidifier")
        ]
        static var scriptIDs: [String] { DemoHouseCatalog.scriptIDs + extraScripts.map(\.0) }
        static var favouriteIDs: [String] {
            DemoHouseCatalog.favouriteIDs + extraTiles.map(\.0)
                + ["light.kitchen", "light.living_room", "light.bedroom", "light.porch",
                   "script.movie_time", "script.good_night"]
        }
        static var extraStates: [[String: Any]] {
            (extraScripts + extraTiles).map { id, name in
                ["entity_id": id, "state": "off", "last_changed": "2026-01-01T08:00:00Z",
                 "last_updated": "2026-01-01T08:00:00Z", "attributes": ["friendly_name": name]]
            }
        }
    }
}
#endif
