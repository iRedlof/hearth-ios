import Foundation
import HearthCore

// The settings and watch-only bodies, validated as `APIInput.settingsChange` and
// `APIInput.command` validate them today (see the header of AccountRequests.swift).

/// `PUT …/settings` (per account and phone): any of today's `location`, `acceptMode`, `alerts` and
/// `excludedChargers` (0.3.6: a list of the location's charger ids, `APIInput.validExcluded`).
/// `location` is three-way: left out (unchanged), `null` (clear) or exactly `{"id"}` of an
/// offered site (`LocationPolicy.isID`). `alerts` names at least one known alert, each a JSON
/// boolean. A body naming `watchOnly` is refused first: watch-only changes only by its commands.
public struct SettingsRequest: Codable, Sendable, Equatable, WireBody {
    public enum Location: Sendable, Equatable {
        case clear
        case offered(id: String)
    }

    public let location: Location?
    public let acceptMode: CpAcceptMode?
    /// Alert name (`AlertsChange.names`) → on.
    public let alerts: [String: Bool]?
    /// The whole excluded list (empty clears it); nil leaves it as it is.
    public let excludedChargers: [Int64]?
    /// "Avoid shared chargers" (0.3.9, a JSON boolean); nil leaves it as it is.
    public let avoidShared: Bool?
    /// The whole list of shared chargers switched back on (0.3.9, `APIInput.validIncluded`).
    public let includeShared: [Int64]?
    /// "Full speed only" (0.3.9, a JSON boolean); nil leaves it as it is.
    public let fullSpeedOnly: Bool?

    public init(location: Location?, acceptMode: CpAcceptMode?, alerts: [String: Bool]?,
                excludedChargers: [Int64]? = nil, avoidShared: Bool? = nil, includeShared: [Int64]? = nil,
                fullSpeedOnly: Bool? = nil) {
        self.location = location
        self.acceptMode = acceptMode
        self.alerts = alerts
        self.excludedChargers = excludedChargers
        self.avoidShared = avoidShared
        self.includeShared = includeShared
        self.fullSpeedOnly = fullSpeedOnly
    }

    private enum CodingKeys: String, CodingKey {
        case location, acceptMode, alerts, excludedChargers, avoidShared, includeShared, fullSpeedOnly
    }
    private enum LocationKeys: String, CodingKey { case id }

    public init(from decoder: any Decoder) throws {
        let named = Set(try decoder.container(keyedBy: WireAnyKey.self).allKeys.map(\.stringValue))
        guard !named.contains("watchOnly") else {
            throw WireBodyRefusal(APIInput.watchOnlyRefusal, note: APIInput.watchOnlyNote)
        }
        guard named.isSubset(of: APIInput.settingKeys) else { throw WireBodyRefusal("Unknown setting") }
        guard !named.isEmpty else { throw WireBodyRefusal(APIInput.nothingToChange) }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        location = try c.contains(.location) ? Self.location(c) : nil
        if c.contains(.acceptMode) {
            guard let mode = c.lenient(String.self, .acceptMode).flatMap(CpAcceptMode.init(rawValue:)) else {
                throw WireBodyRefusal(APIInput.acceptModeRule)
            }
            acceptMode = mode
        } else {
            acceptMode = nil
        }
        alerts = try c.contains(.alerts) ? Self.alerts(c) : nil
        if c.contains(.excludedChargers) {
            guard let ids = c.lenient([Int64].self, .excludedChargers), APIInput.validExcluded(ids) else {
                throw WireBodyRefusal(APIInput.excludedChargersRule)
            }
            excludedChargers = ids
        } else {
            excludedChargers = nil
        }
        avoidShared = try Self.flag(c, .avoidShared, rule: APIInput.avoidSharedRule)
        if c.contains(.fullSpeedOnly), !FullSpeedPolicy.fullSpeedEnabled {
            throw WireBodyRefusal(APIInput.unsupportedSetting, note: APIInput.unsupportedSettingNote)
        }
        fullSpeedOnly = try Self.flag(c, .fullSpeedOnly, rule: APIInput.fullSpeedOnlyRule)
        if c.contains(.includeShared) {
            guard let ids = c.lenient([Int64].self, .includeShared), APIInput.validIncluded(ids) else {
                throw WireBodyRefusal(APIInput.includeSharedRule)
            }
            includeShared = ids
        } else {
            includeShared = nil
        }
    }

    /// A JSON boolean when the key is named; nil when it is not.
    private static func flag(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys, rule: String) throws -> Bool? {
        guard c.contains(key) else { return nil }
        guard let on = c.lenient(Bool.self, key) else { throw WireBodyRefusal(rule) }
        return on
    }

    /// `null`, or exactly `{"id": "loc-…"}`.
    private static func location(_ c: KeyedDecodingContainer<CodingKeys>) throws -> Location {
        if c.isNull(.location) { return .clear }
        // `try?`: anything but an object is the location rule.
        guard let object = try? c.nestedContainer(keyedBy: WireAnyKey.self, forKey: .location),
              object.allKeys.map(\.stringValue) == [LocationKeys.id.stringValue],
              let id = object.lenient(String.self, WireAnyKey(stringValue: LocationKeys.id.stringValue)),
              LocationPolicy.isID(id) else { throw WireBodyRefusal(APIInput.locationRule) }
        return .offered(id: id)
    }

    /// At least one known alert, each a JSON boolean.
    private static func alerts(_ c: KeyedDecodingContainer<CodingKeys>) throws -> [String: Bool] {
        let known = Set(AlertsChange.names.map(\.name))
        // `try?`: anything but an object is the alerts rule.
        guard let object = try? c.nestedContainer(keyedBy: WireAnyKey.self, forKey: .alerts),
              !object.allKeys.isEmpty else { throw WireBodyRefusal(APIInput.alertsRule) }
        var values: [String: Bool] = [:]
        for key in object.allKeys {
            guard known.contains(key.stringValue), let on = object.lenient(Bool.self, key) else {
                throw WireBodyRefusal(APIInput.alertsRule)
            }
            values[key.stringValue] = on
        }
        return values
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch location {
        case nil: break
        case .clear: try c.encodeNil(forKey: .location)
        case let .offered(id):
            var object = c.nestedContainer(keyedBy: LocationKeys.self, forKey: .location)
            try object.encode(id, forKey: .id)
        }
        try c.encodeIfPresent(acceptMode?.rawValue, forKey: .acceptMode)
        try c.encodeIfPresent(alerts, forKey: .alerts)
        try c.encodeIfPresent(excludedChargers, forKey: .excludedChargers)
        try c.encodeIfPresent(avoidShared, forKey: .avoidShared)
        try c.encodeIfPresent(includeShared, forKey: .includeShared)
        try c.encodeIfPresent(fullSpeedOnly, forKey: .fullSpeedOnly)
    }
}

/// `POST /v1/phone/command` turning watch-only off (ruling M7): today's command body plus
/// `"confirmed": true`, with today's command rules in today's order (command, source,
/// requestId, minutes, target, deviceId), then `confirmed`. Ids are written in lowercase.
///
/// The install is the `X-Hearth-Install` header, never the body. A body `deviceId` (as today's
/// iPhone sends) is optional, and the route refuses one that names another install
/// (`matches(installId:)`).
public struct PhoneWatchOnlyOffRequest: Codable, Sendable, Equatable, WireBody {
    public static let commandRule = "command must be watchOnlyOff"
    public static let sourceRule = "source must be iphone"
    public static let confirmRule = "confirmed must be true to turn watch-only off"

    public let requestId: UUID
    /// The sending phone; nil when left out or null.
    public let deviceId: UUID?
    /// Where on the phone (0.3.2); nil when left out or not one of the set (dropped, not refused).
    public let via: BrainCommandVia?

    public init(requestId: UUID, deviceId: UUID? = nil, via: BrainCommandVia? = nil) {
        self.requestId = requestId
        self.deviceId = deviceId
        self.via = via
    }

    /// Whether the body's `deviceId`, when it names one, is the header's install.
    public func matches(installId: UUID) -> Bool {
        deviceId.map { $0 == installId } ?? true
    }

    private enum CodingKeys: String, CodingKey {
        case command, source, requestId, minutes, target, deviceId, confirmed, via
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let command = c.lenient(String.self, .command) else { throw WireBodyRefusal("command is required") }
        guard command == BrainCommandKind.watchOnlyOff.rawValue else { throw WireBodyRefusal(Self.commandRule) }
        guard c.lenient(String.self, .source) == BrainRequestSource.iphone.rawValue else {
            throw WireBodyRefusal(Self.sourceRule)
        }
        guard let requestId = c.lenient(String.self, .requestId).flatMap(UUID.init(uuidString:)) else {
            throw WireBodyRefusal("requestId must be a UUID")
        }
        // As `APIInput.commandMinutes`: any `minutes`, even null, is refused off snooze.
        guard !c.contains(.minutes) else { throw WireBodyRefusal(APIInput.minutesOnlySnooze) }
        // As `APIInput.commandTarget`: a null target is none.
        guard !c.contains(.target) || c.isNull(.target) else { throw WireBodyRefusal(APIInput.targetOnlyOffers) }
        if c.contains(.deviceId), !c.isNull(.deviceId) {
            guard let device = c.lenient(String.self, .deviceId).flatMap(UUID.init(uuidString:)) else {
                throw WireBodyRefusal("deviceId must be a UUID")
            }
            deviceId = device
        } else {
            deviceId = nil
        }
        guard c.lenient(Bool.self, .confirmed) == true else { throw WireBodyRefusal(Self.confirmRule) }
        self.requestId = requestId
        via = c.lenient(String.self, .via).flatMap(BrainCommandVia.init(rawValue:))
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(BrainCommandKind.watchOnlyOff.rawValue, forKey: .command)
        try c.encode(BrainRequestSource.iphone.rawValue, forKey: .source)
        try c.encode(requestId.uuidString.lowercased(), forKey: .requestId)
        try c.encodeIfPresent(deviceId?.uuidString.lowercased(), forKey: .deviceId)
        try c.encode(true, forKey: .confirmed)
        try c.encodeIfPresent(via?.rawValue, forKey: .via)
    }
}
