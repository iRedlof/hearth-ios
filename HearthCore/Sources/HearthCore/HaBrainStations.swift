import Foundation

// Excluded chargers (brain 0.3.6): the saved site's chargers as the brain last read them from the
// public map (`GET …/phone/location/stations`; the brain makes no ChargePoint call for it). The
// owner switches some off; the whole excluded list goes back in a settings change
// (`CpBrainSettingsPatch.excludedChargers`).

/// Why a charger counts as shared (brain 0.3.9, `stations[].shared`).
public struct CpBrainShared: Sendable, Equatable {
    public enum Source: String, Sendable, Equatable {
        /// ChargePoint's station detail says `sharedPower`.
        case flag
        /// One of this account's sessions ran at about half power on it (`measuredAt`, `kw`).
        case measured
        /// ChargePoint's station detail says `reducedPower`: treated as shared.
        case reduced
    }

    public let source: Source
    /// When a session measured it (`measured` only).
    public let measuredAt: Date?
    /// About what each port gets with both in use; for `measured`, what the session ran at.
    public let kw: Double?

    public init(source: Source, measuredAt: Date? = nil, kw: Double? = nil) {
        self.source = source; self.measuredAt = measuredAt; self.kw = kw
    }

    /// From `{source, measuredAt?, kw?}`; nil for anything else (the badge is then not drawn).
    init?(_ value: Any?) {
        guard let object = value as? [String: Any], let raw = object["source"] as? String,
              let source = Source(rawValue: raw) else { return nil }
        let at = (object["measuredAt"] as? String).flatMap { try? Date.ISO8601FormatStyle().parse($0) }
        let kw = (object["kw"] as? NSNumber).flatMap { !$0.isJSONBoolean && $0.doubleValue.isFinite ? $0.doubleValue : nil }
        self.init(source: source, measuredAt: at, kw: kw)
    }
}

/// One charger of the saved site.
public struct CpBrainStation: Sendable, Equatable, Identifiable {
    /// ChargePoint's device id: what the excluded list names.
    public let deviceId: Int64
    /// ChargePoint's own name, e.g. "SEA41 - 27 P3".
    public let name: String
    /// The garage level, e.g. "P3".
    public let level: String
    public let ports: Int
    /// The charger's best port power in kW; nil where the map names none.
    public let maxPowerKw: Double?
    /// A two-port unit: two offers may share one pedestal's power.
    public let twoPort: Bool
    /// In the account's saved excluded list.
    public let excluded: Bool
    /// Shared power (brain 0.3.9): nil when not shared, not read yet, or from an older brain.
    public let shared: CpBrainShared?
    /// Left out by "Avoid shared chargers" (shared, not switched back on, not in the manual list).
    public let autoExcluded: Bool
    /// Shared and switched back on by the owner (`settings.includeShared`).
    public let includedShared: Bool

    public var id: Int64 { deviceId }

    public init(deviceId: Int64, name: String, level: String, ports: Int, maxPowerKw: Double?, twoPort: Bool,
                excluded: Bool, shared: CpBrainShared? = nil, autoExcluded: Bool = false,
                includedShared: Bool = false) {
        self.deviceId = deviceId; self.name = name; self.level = level; self.ports = ports
        self.maxPowerKw = maxPowerKw; self.twoPort = twoPort; self.excluded = excluded
        self.shared = shared; self.autoExcluded = autoExcluded; self.includedShared = includedShared
    }

    init?(_ object: [String: Any]) {
        guard let id = Self.whole(object["deviceId"]), id > 0, let name = object["name"] as? String,
              let level = object["level"] as? String, let ports = Self.whole(object["ports"]), ports >= 0,
              let twoPort = Self.bool(object["twoPort"]), let excluded = Self.bool(object["excluded"]) else { return nil }
        let power: Double?
        switch object["maxPowerKw"] {
        case is NSNull: power = nil
        case let number as NSNumber where !number.isJSONBoolean && number.doubleValue.isFinite: power = number.doubleValue
        default: return nil
        }
        self.init(deviceId: id, name: name, level: level, ports: Int(ports), maxPowerKw: power, twoPort: twoPort,
                  excluded: excluded, shared: CpBrainShared(object["shared"]),
                  autoExcluded: Self.bool(object["autoExcluded"]) ?? false,
                  includedShared: Self.bool(object["includedShared"]) ?? false)
    }

    private static func whole(_ value: Any?) -> Int64? {
        guard let number = value as? NSNumber, !number.isJSONBoolean else { return nil }
        let double = number.doubleValue
        guard double.rounded() == double, abs(double) < 9e15 else { return nil }
        return number.int64Value
    }

    private static func bool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, number.isJSONBoolean else { return nil }
        return number.boolValue
    }
}

/// `GET …/location/stations`: the saved site, when its chargers were read, and the chargers
/// (`stations` and `checkedAt` nil until the brain's first map read of the site).
public struct CpBrainLocationStations: Sendable, Equatable {
    public let locationName: String
    public let checkedAt: Date?
    public let stations: [CpBrainStation]?
    /// When ChargePoint's station detail last answered for one of the site's chargers (brain
    /// 0.3.9); nil before any, or from an older brain.
    public let sharedCheckedAt: Date?

    public init(locationName: String, checkedAt: Date?, stations: [CpBrainStation]?, sharedCheckedAt: Date? = nil) {
        self.locationName = locationName; self.checkedAt = checkedAt; self.stations = stations
        self.sharedCheckedAt = sharedCheckedAt
    }

    /// Read whole or not at all: a list missing a charger it could not read would, once saved, drop
    /// that charger from the excluded list.
    public init?(json: Data) {
        guard let object = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any],
              let site = object["location"] as? [String: Any], let name = site["name"] as? String else { return nil }
        let checkedAt: Date?
        switch object["checkedAt"] {
        case is NSNull, nil: checkedAt = nil
        case let text as String:
            guard let date = try? Date.ISO8601FormatStyle().parse(text) else { return nil }
            checkedAt = date
        default: return nil
        }
        let stations: [CpBrainStation]?
        switch object["stations"] {
        case is NSNull: stations = nil
        case let list as [Any]:
            let read = list.compactMap { ($0 as? [String: Any]).flatMap(CpBrainStation.init) }
            guard read.count == list.count else { return nil }
            stations = read
        default: return nil
        }
        let sharedAt = (object["sharedCheckedAt"] as? String).flatMap { try? Date.ISO8601FormatStyle().parse($0) }
        self.init(locationName: name, checkedAt: checkedAt, stations: stations, sharedCheckedAt: sharedAt)
    }
}

extension HaClient {
    /// The saved site's chargers for this install's account, from the brain's last map read (no
    /// ChargePoint call). No query: the brain resolves the account from the install alone.
    public func brainLocationStations(_ instance: HaBrainInstance, install: String) async throws -> CpBrainLocationStations {
        let (data, code) = try await accountSend("GET", .stations, body: nil, instance: instance, install: install)
        guard (200..<300).contains(code) else { throw Self.accountFailure(code, data) }
        guard let read = CpBrainLocationStations(json: data) else { throw HaError(HaBrainText.brainError, code: code) }
        HaContactStore.recordContact(Date())
        return read
    }
}
