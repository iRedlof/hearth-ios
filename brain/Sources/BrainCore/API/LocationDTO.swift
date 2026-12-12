import Foundation
import HearthCore

// The wire shapes of `GET /v1/locations`, `GET /v1/location/stations` and `PUT /v1/settings`.

/// One offered site: `{id, name, address, chargers, deviceIds, bounds}`. `name` and `address`
/// are what the snapshot's `location` shows for it once saved.
struct OfferedLocationJSON: Encodable {
    let offer: OfferedLocation

    private enum CodingKeys: String, CodingKey { case id, name, address, chargers, deviceIds, bounds }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(offer.id, forKey: .id)
        try c.encode(offer.location.title, forKey: .name)
        try c.encode(offer.location.fullAddress, forKey: .address)
        try c.encode(offer.location.deviceIds.count, forKey: .chargers)
        try c.encode(offer.location.deviceIds, forKey: .deviceIds)
        try c.encode(offer.location.bounds, forKey: .bounds)
    }
}

/// `GET /v1/locations`: `{"locations": [...]}`, the biggest site first.
struct LocationsJSON: Encodable {
    let locations: [OfferedLocationJSON]
}

/// `PUT /v1/settings`'s reply: the settings now in force. `location` is an explicit null when
/// none is saved; `watchOnly` is shown, never changed by this route.
struct SettingsJSON: Encodable {
    let settings: BrainSettings
    /// F-44: `fullSpeedOnly` is left out while the feature is disabled.
    var fullSpeedEnabled = FullSpeedPolicy.fullSpeedEnabled

    private enum CodingKeys: String, CodingKey {
        case watchOnly, location, acceptMode, alerts, excludedChargers, avoidShared, includeShared, fullSpeedOnly
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(settings.watchOnly, forKey: .watchOnly)
        try c.encodeExplicitly(settings.location.map { OfferedLocationJSON(offer: OfferedLocation(location: $0)) },
                               forKey: .location)
        try c.encode(settings.acceptMode.rawValue, forKey: .acceptMode)
        try c.encode(settings.alerts, forKey: .alerts)
        try c.encode(settings.excludedChargers, forKey: .excludedChargers)
        try c.encode(settings.avoidShared, forKey: .avoidShared)
        try c.encode(settings.includeShared, forKey: .includeShared)
        if fullSpeedEnabled { try c.encode(settings.fullSpeedOnly, forKey: .fullSpeedOnly) }
    }
}

/// `GET /v1/location/stations`: `{location{id, name}, checkedAt, stations: [{deviceId, name, level,
/// ports, portPowerKw, maxPowerKw, twoPort, excluded}] | null}`, from the last map read for the
/// saved site (null until one). Never an address or a coordinate. From 0.3.9 each station also has
/// `shared` (`{source, measuredAt?, kw?}` or null), `autoExcluded` and `includedShared`, and the
/// reply `sharedCheckedAt` (null before any station detail answered) and `sharedRead` (how many
/// of the site's chargers it answered for).
struct LocationStationsJSON: Encodable {
    let view: LocationStations

    private enum CodingKeys: String, CodingKey { case location, checkedAt, stations, sharedCheckedAt, sharedRead }
    private struct Site: Encodable { let id: String; let name: String }

    private struct Station: Encodable {
        let station: LocationStations.Station
        private enum CodingKeys: String, CodingKey {
            case deviceId, name, level, ports, portPowerKw, maxPowerKw, twoPort, excluded
            case shared, autoExcluded, includedShared
        }
        func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(station.deviceId, forKey: .deviceId)
            try c.encode(station.name, forKey: .name)
            try c.encode(station.level, forKey: .level)
            try c.encode(station.ports, forKey: .ports)
            try c.encode(station.portPowerKw, forKey: .portPowerKw)
            try c.encodeExplicitly(station.maxPowerKw, forKey: .maxPowerKw)
            try c.encode(station.twoPort, forKey: .twoPort)
            try c.encode(station.excluded, forKey: .excluded)
            try c.encodeExplicitly(station.shared.map(SharedPowerJSON.init), forKey: .shared)
            try c.encode(station.autoExcluded, forKey: .autoExcluded)
            try c.encode(station.includedShared, forKey: .includedShared)
        }
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Site(id: OfferedLocation(location: view.location).id, name: view.location.title),
                     forKey: .location)
        try c.encodeExplicitly(view.checkedAt, forKey: .checkedAt)
        try c.encodeExplicitly(view.stations?.map(Station.init), forKey: .stations)
        try c.encodeExplicitly(view.sharedCheckedAt, forKey: .sharedCheckedAt)
        try c.encode(view.sharedRead, forKey: .sharedRead)
    }
}

/// One charger's shared status: `{source: "flag"|"measured"|"reduced", measuredAt, kw}`, with
/// `measuredAt` and `kw` explicit nulls when not known.
struct SharedPowerJSON: Encodable {
    let shared: SharedPower

    private enum CodingKeys: String, CodingKey { case source, measuredAt, kw }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(shared.source.rawValue, forKey: .source)
        try c.encodeExplicitly(shared.measuredAt, forKey: .measuredAt)
        try c.encodeExplicitly(shared.kw, forKey: .kw)
    }
}
