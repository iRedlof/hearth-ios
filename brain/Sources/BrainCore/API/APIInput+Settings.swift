import Foundation
import HearthCore
import Hummingbird

// `GET /v1/locations?lat=&lon=` and `PUT /v1/settings` input. Like every body, nothing a caller
// sends is logged or echoed: each refusal names the rule only.
extension APIInput {
    static let settingKeys: Set<String> = ["location", "acceptMode", "alerts", "excludedChargers",
                                           "avoidShared", "includeShared", "fullSpeedOnly"]
    static let watchOnlyRefusal = "watchOnly is changed only by the watchOnlyOn and watchOnlyOff commands"
    static let watchOnlyNote = "Watch-only can't be changed here"
    static let nothingToChange = "Name a setting to change: location, acceptMode, alerts, excludedChargers, "
        + "avoidShared or includeShared"
    static let locationRule = "location must be null or {\"id\": ...} from GET /v1/locations"
    static let acceptModeRule = "acceptMode must be rightAway or lastTwoMinutes"
    static let alertsRule = "alerts must name offer, accepted, snoozed, second or move, each true or false"
    static let excludedChargersRule = "excludedChargers must be a list of at most "
        + "\(ExcludedChargersPolicy.maxCount) different charger ids (positive whole numbers) from the location"
    static let avoidSharedRule = "avoidShared must be true or false"
    static let fullSpeedOnlyRule = "fullSpeedOnly must be true or false"
    /// F-44: a setting this brain has but does not offer yet ("Full speed only").
    static let unsupportedSetting = "unsupported-setting"
    static let unsupportedSettingNote = "Full speed only is not available in this brain"
    static let includeSharedRule = "includeShared must be a list of at most "
        + "\(LocationPolicy.maxChargers) different charger ids (positive whole numbers) from the location"
    static let latRule = "lat must be a number from -90 to 90"
    static let lonRule = "lon must be a number from -180 to 180"
    /// Up to 3 whole digits and 17 decimals (a double's full precision, as Home Assistant's zones
    /// carry it), an optional leading minus; no exponent, hex, sign, spaces, `nan` or `inf`.
    nonisolated(unsafe) static let coordinateShape = #/-?[0-9]{1,3}(\.[0-9]{1,17})?/#

    /// The point to search around: `lat` in -90...90 and `lon` in -180...180, each given once,
    /// finite, in plain decimal.
    static func coordinates(_ query: Parameters) -> Result<(lat: Double, lon: Double), InputRefusal> {
        let lats = query.getAll("lat"), lons = query.getAll("lon")
        guard !lats.isEmpty, !lons.isEmpty else { return .failure(.bad("lat and lon are required")) }
        guard lats.count == 1, lons.count == 1 else { return .failure(.bad("lat and lon must each be given once")) }
        guard let lat = coordinate(lats[0], within: -90...90) else { return .failure(.bad(latRule)) }
        guard let lon = coordinate(lons[0], within: -180...180) else { return .failure(.bad(lonRule)) }
        return .success((lat, lon))
    }

    private static func coordinate(_ text: String, within range: ClosedRange<Double>) -> Double? {
        guard text.wholeMatch(of: coordinateShape) != nil, let value = Double(text), value.isFinite,
              range.contains(value) else { return nil }
        return value
    }

    /// A `PUT /v1/settings` body: any of `location` (null, or `{"id"}` of an offered site),
    /// `acceptMode`, `alerts` and `excludedChargers` (a list of the location's charger ids). A body
    /// naming `watchOnly` is refused whole.
    static func settingsChange(from request: Request) async -> Result<SettingsChange, InputRefusal> {
        let object: [String: Any]
        switch await jsonObject(request) {
        case .failure(let refused): return .failure(refused)
        case .success(let value): object = value
        }
        guard object["watchOnly"] == nil else { return .failure(.bad(watchOnlyRefusal, note: watchOnlyNote)) }
        guard Set(object.keys).isSubset(of: settingKeys) else { return .failure(.bad("Unknown setting")) }
        guard !object.isEmpty else { return .failure(.bad(nothingToChange)) }
        var location: SettingsChange.Location?
        if let raw = object["location"] {
            guard let parsed = locationChange(raw) else { return .failure(.bad(locationRule)) }
            location = parsed
        }
        var acceptMode: CpAcceptMode?
        if let raw = object["acceptMode"] {
            guard let mode = (raw as? String).flatMap(CpAcceptMode.init(rawValue:)) else {
                return .failure(.bad(acceptModeRule))
            }
            acceptMode = mode
        }
        var alerts: AlertsChange?
        if let raw = object["alerts"] {
            guard let parsed = alertsChange(raw) else { return .failure(.bad(alertsRule)) }
            alerts = parsed
        }
        var excluded: [Int64]?
        if let raw = object["excludedChargers"] {
            guard let parsed = excludedChange(raw) else { return .failure(.bad(excludedChargersRule)) }
            excluded = parsed
        }
        var change = SettingsChange(location: location, acceptMode: acceptMode, alerts: alerts,
                                    excludedChargers: excluded)
        if let raw = object["avoidShared"] {
            guard let on = jsonBoolean(raw) else { return .failure(.bad(avoidSharedRule)) }
            change.avoidShared = on
        }
        if let raw = object["fullSpeedOnly"] {
            guard FullSpeedPolicy.fullSpeedEnabled else {
                return .failure(.bad(unsupportedSetting, note: unsupportedSettingNote))
            }
            guard let on = jsonBoolean(raw) else { return .failure(.bad(fullSpeedOnlyRule)) }
            change.fullSpeedOnly = on
        }
        if let raw = object["includeShared"] {
            guard let ids = idList(raw), validIncluded(ids) else { return .failure(.bad(includeSharedRule)) }
            change.includeShared = ids
        }
        return .success(change)
    }

    /// `null`, or exactly `{"id": "loc-…"}`: a caller never describes a site (its chargers or
    /// bounds); the brain saves its own copy of one it offered.
    private static func locationChange(_ raw: Any) -> SettingsChange.Location? {
        if raw is NSNull { return .clear }
        guard let object = raw as? [String: Any], object.count == 1, let id = object["id"] as? String,
              LocationPolicy.isID(id) else { return nil }
        return .offered(id: id)
    }

    /// A JSON list of whole positive numbers (never booleans or strings), as `validExcluded` says.
    private static func excludedChange(_ raw: Any) -> [Int64]? {
        idList(raw).flatMap { validExcluded($0) ? $0 : nil }
    }

    /// At most `LocationPolicy.maxChargers` ids, each positive, none twice (0.3.9). Whether they
    /// are the location's is the runtime's check, as for the excluded list.
    static func validIncluded(_ ids: [Int64]) -> Bool {
        ids.count <= LocationPolicy.maxChargers && ids.allSatisfy { $0 > 0 } && Set(ids).count == ids.count
    }

    /// A JSON list of whole numbers (never booleans, strings or fractions); nil for anything else.
    private static func idList(_ raw: Any) -> [Int64]? {
        guard let list = raw as? [Any] else { return nil }
        var ids: [Int64] = []
        for value in list {
            guard let number = value as? NSNumber, jsonBoolean(number) == nil else { return nil }
            let id = number.int64Value
            guard NSNumber(value: id).isEqual(to: number) else { return nil }
            ids.append(id)
        }
        return ids
    }

    /// At most `ExcludedChargersPolicy.maxCount` ids, each positive, none twice. Whether they are
    /// the location's is the runtime's check (`SettingsChangeError.unknownCharger`).
    static func validExcluded(_ ids: [Int64]) -> Bool {
        ids.count <= ExcludedChargersPolicy.maxCount && ids.allSatisfy { $0 > 0 } && Set(ids).count == ids.count
    }

    private static func alertsChange(_ raw: Any) -> AlertsChange? {
        let known = Set(AlertsChange.names.map(\.name))
        guard let object = raw as? [String: Any], !object.isEmpty, Set(object.keys).isSubset(of: known) else {
            return nil
        }
        var values: [String: Bool] = [:]
        for (name, value) in object {
            guard let on = jsonBoolean(value) else { return nil }
            values[name] = on
        }
        return AlertsChange(values: values)
    }

    /// A JSON `true`/`false`, never a number or a string. Darwin's parser hands back `CFBoolean`;
    /// swift-corelibs-foundation an `NSNumber` whose type encoding is `c` (a JSON number never
    /// is), as HearthCore checks it.
    static func jsonBoolean(_ value: Any) -> Bool? {
        if type(of: value) == Bool.self { return value as? Bool }
        guard let number = value as? NSNumber else { return nil }
        #if canImport(Darwin)
        guard CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        #else
        guard String(cString: number.objCType) == "c" else { return nil }
        #endif
        return number.boolValue
    }
}
