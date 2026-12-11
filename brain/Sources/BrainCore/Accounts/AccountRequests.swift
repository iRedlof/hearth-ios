import Foundation
import HearthCore

// The 0.3 request bodies (spec §6; plan Tasks 3, 4 and 7). `Tests/Fixtures/wire-0.3/request-*.json`
// holds one exact body for each. Unlike the replies, an optional a body does not change is left
// out, never `null`: in `PATCH /v1/accounts/{id}` and `PUT …/settings`, absent means "unchanged".
// These DTOs fix the shapes; the routes keep today's rule-naming 400s (`APIInput`) on top.

/// `POST /v1/phone/link`: link this install (`X-Hearth-Install`) to an account, by picking an
/// unbound one (`{accountId}`) or creating one (`{create:{nickname}}`), never both.
public struct PhoneLinkRequest: Codable, Sendable, Equatable {
    public enum Choice: Sendable, Equatable {
        case pick(AccountId)
        case create(nickname: String)
    }

    public let choice: Choice
    public let deviceModel: String
    public let appVersion: String

    public init(choice: Choice, deviceModel: String, appVersion: String) {
        self.choice = choice
        self.deviceModel = deviceModel
        self.appVersion = appVersion
    }

    private enum CodingKeys: String, CodingKey { case accountId, create, deviceModel, appVersion }
    private struct Create: Codable { let nickname: String }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let accountId = try c.decodeIfPresent(AccountId.self, forKey: .accountId)
        let create = try c.decodeIfPresent(Create.self, forKey: .create)
        switch (accountId, create) {
        case let (id?, nil): choice = .pick(id)
        case let (nil, create?): choice = .create(nickname: create.nickname)
        default:
            throw DecodingError.dataCorruptedError(forKey: .accountId, in: c,
                                                   debugDescription: "name exactly one of accountId and create")
        }
        deviceModel = try c.decode(String.self, forKey: .deviceModel)
        appVersion = try c.decode(String.self, forKey: .appVersion)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch choice {
        case let .pick(id): try c.encode(id, forKey: .accountId)
        case let .create(nickname): try c.encode(Create(nickname: nickname), forKey: .create)
        }
        try c.encode(deviceModel, forKey: .deviceModel)
        try c.encode(appVersion, forKey: .appVersion)
    }
}

/// `POST /v1/accounts`.
public struct AccountCreateRequest: Codable, Sendable, Equatable {
    /// A nickname's accepted length, here and in `PATCH` and `create:{nickname}`.
    public static let nicknameLength = 1...40

    public let nickname: String

    public init(nickname: String) { self.nickname = nickname }
}

/// `PATCH /v1/accounts/{id}`: a key left out is unchanged.
public struct AccountPatchRequest: Codable, Sendable, Equatable {
    public let nickname: String?
    public let paused: Bool?

    public init(nickname: String?, paused: Bool?) {
        self.nickname = nickname
        self.paused = paused
    }
}

/// `POST …/credentials` (legacy, per account and phone): today's `{email, password}`. It never
/// prints either value, so an interpolation or `dump` cannot log them.
public struct CredentialsRequest: Codable, Sendable, Equatable, CustomStringConvertible,
    CustomDebugStringConvertible, CustomReflectable {
    public let email: String
    public let password: String

    public init(email: String, password: String) {
        self.email = email
        self.password = password
    }

    public var description: String { "CredentialsRequest([redacted])" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

/// `PUT …/settings` (per account and phone): any of today's `location`, `acceptMode` and `alerts`.
/// `location` is three-way: left out (unchanged), `null` (clear) or `{"id"}` of an offered site.
/// A body naming `watchOnly`, or any other key, does not decode: watch-only changes only by its
/// commands.
public struct SettingsRequest: Codable, Sendable, Equatable {
    public enum Location: Sendable, Equatable {
        case clear
        case offered(id: String)
    }

    public let location: Location?
    public let acceptMode: CpAcceptMode?
    /// Alert name → on. Names from `AlertsChange.names`.
    public let alerts: [String: Bool]?

    public init(location: Location?, acceptMode: CpAcceptMode?, alerts: [String: Bool]?) {
        self.location = location
        self.acceptMode = acceptMode
        self.alerts = alerts
    }

    private enum CodingKeys: String, CodingKey, CaseIterable { case location, acceptMode, alerts }
    private struct LocationId: Codable { let id: String }
    private struct AnyKey: CodingKey {
        let stringValue: String
        init(stringValue: String) { self.stringValue = stringValue }
        var intValue: Int? { nil }
        init?(intValue: Int) { nil }
    }

    public init(from decoder: any Decoder) throws {
        let named = try decoder.container(keyedBy: AnyKey.self).allKeys.map(\.stringValue)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let known = Set(CodingKeys.allCases.map(\.stringValue))
        guard !named.isEmpty, Set(named).isSubset(of: known) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "name location, acceptMode or alerts only"))
        }
        if !c.contains(.location) {
            location = nil
        } else if try c.decodeNil(forKey: .location) {
            location = .clear
        } else {
            location = .offered(id: try c.decode(LocationId.self, forKey: .location).id)
        }
        acceptMode = try c.decodeIfPresent(String.self, forKey: .acceptMode).map {
            guard let mode = CpAcceptMode(rawValue: $0) else {
                throw DecodingError.dataCorruptedError(forKey: .acceptMode, in: c,
                                                       debugDescription: "rightAway or lastTwoMinutes")
            }
            return mode
        }
        alerts = try c.decodeIfPresent([String: Bool].self, forKey: .alerts)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch location {
        case nil: break
        case .clear: try c.encodeNil(forKey: .location)
        case let .offered(id): try c.encode(LocationId(id: id), forKey: .location)
        }
        try c.encodeIfPresent(acceptMode?.rawValue, forKey: .acceptMode)
        try c.encodeIfPresent(alerts, forKey: .alerts)
    }
}

/// `POST /v1/phone/command` turning watch-only off (ruling M7): today's command body plus
/// `"confirmed": true`. Anything else (`false`, a string, left out, another command or source)
/// does not decode. Ids are written in lowercase, as every request id on the wire.
public struct PhoneWatchOnlyOffRequest: Codable, Sendable, Equatable {
    public let requestId: UUID
    /// The sending phone, as today's iPhone command names it; left out when nil.
    public let deviceId: UUID?

    public init(requestId: UUID, deviceId: UUID? = nil) {
        self.requestId = requestId
        self.deviceId = deviceId
    }

    private enum CodingKeys: String, CodingKey { case command, source, requestId, deviceId, confirmed }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard try c.decode(String.self, forKey: .command) == BrainCommandKind.watchOnlyOff.rawValue,
              try c.decode(String.self, forKey: .source) == BrainRequestSource.iphone.rawValue,
              try c.decode(Bool.self, forKey: .confirmed) else {
            throw DecodingError.dataCorruptedError(forKey: .confirmed, in: c,
                                                   debugDescription: "watchOnlyOff from iphone with confirmed true")
        }
        requestId = try Self.uuid(c, .requestId)
        deviceId = c.contains(.deviceId) ? try Self.uuid(c, .deviceId) : nil
    }

    private static func uuid(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) throws -> UUID {
        guard let id = UUID(uuidString: try c.decode(String.self, forKey: key)) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: c, debugDescription: "a UUID")
        }
        return id
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(BrainCommandKind.watchOnlyOff.rawValue, forKey: .command)
        try c.encode(BrainRequestSource.iphone.rawValue, forKey: .source)
        try c.encode(requestId.uuidString.lowercased(), forKey: .requestId)
        try c.encodeIfPresent(deviceId?.uuidString.lowercased(), forKey: .deviceId)
        try c.encode(true, forKey: .confirmed)
    }
}
