import Foundation

/// The offer the owner was shown, as the brain's snapshot names it (`target`), sent back with
/// accept, snooze, rejoin, still and done so the brain acts only while ChargePoint still shows it.
/// It is copied exactly: every part keeps whether the snapshot gave a value, wrote `null`
/// (ChargePoint names none) or left the key out (not checked).
public struct HaBrainTarget: Sendable, Equatable, Codable {
    /// One part of the target, in the snapshot's three states.
    public enum Part<Value: Sendable & Equatable>: Sendable, Equatable {
        /// The key was left out: the brain does not check it.
        case unchecked
        /// `null`: ChargePoint names none, and must still name none.
        case null
        case value(Value)
    }

    /// At most this many station ids are taken, as the brain allows.
    public static let maxStations = 50
    /// The longest waitlist phase word the brain takes (`[A-Z][A-Z_]{0,39}`).
    static let maxPhaseLength = 40

    public let phase: String
    public let stationIds: Part<[Int64]>
    public let deviceId: Part<Int64>
    public let port: Part<Int>
    public let startMs: Part<Int64>

    public init(phase: String, stationIds: Part<[Int64]> = .unchecked, deviceId: Part<Int64> = .unchecked,
                port: Part<Int> = .unchecked, startMs: Part<Int64> = .unchecked) {
        self.phase = phase; self.stationIds = stationIds; self.deviceId = deviceId
        self.port = port; self.startMs = startMs
    }

    /// The wire object for a command body (`JSONSerialization`): `NSNull` for null, no key for
    /// unchecked.
    public var jsonObject: [String: Any] {
        var object: [String: Any] = ["phase": phase]
        Self.put(stationIds, "stationIds", into: &object)
        Self.put(deviceId, "deviceId", into: &object)
        Self.put(port, "port", into: &object)
        Self.put(startMs, "startMs", into: &object)
        return object
    }

    private static func put<Value>(_ part: Part<Value>, _ key: String, into object: inout [String: Any]) {
        switch part {
        case .unchecked: break
        case .null: object[key] = NSNull()
        case .value(let value): object[key] = value
        }
    }

    // MARK: Codable, in the snapshot's own shape

    private enum Keys: String, CodingKey, CaseIterable { case phase, stationIds, deviceId, port, startMs }

    private struct AnyKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    /// Reads only a target the brain itself would take: a capitals-and-underscores phase, at most
    /// `maxStations` positive whole station ids, and positive whole numbers or null for the rest.
    /// Any other key, or any other value, is not a target.
    public init(from decoder: any Decoder) throws {
        let known = Set(Keys.allCases.map(\.rawValue))
        let all = try decoder.container(keyedBy: AnyKey.self)
        guard all.allKeys.allSatisfy({ known.contains($0.stringValue) }) else { throw Self.invalid(decoder) }
        let c = try decoder.container(keyedBy: Keys.self)
        let phase = try c.decode(String.self, forKey: .phase)
        guard Self.isPhase(phase) else { throw Self.invalid(decoder) }
        let stationIds = try Self.part(c, .stationIds, [Int64].self)
        if case .value(let ids) = stationIds, ids.count > Self.maxStations || ids.contains(where: { $0 <= 0 }) {
            throw Self.invalid(decoder)
        }
        let deviceId = try Self.part(c, .deviceId, Int64.self)
        let port = try Self.part(c, .port, Int.self)
        let startMs = try Self.part(c, .startMs, Int64.self)
        for case .value(let number) in [deviceId, port.map(Int64.init), startMs] where number <= 0 {
            throw Self.invalid(decoder)
        }
        self.init(phase: phase, stationIds: stationIds, deviceId: deviceId, port: port, startMs: startMs)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(phase, forKey: .phase)
        try Self.encode(stationIds, .stationIds, in: &c)
        try Self.encode(deviceId, .deviceId, in: &c)
        try Self.encode(port, .port, in: &c)
        try Self.encode(startMs, .startMs, in: &c)
    }

    static func isPhase(_ text: String) -> Bool {
        guard let first = text.unicodeScalars.first, ("A"..."Z").contains(first),
              text.unicodeScalars.count <= maxPhaseLength else { return false }
        return text.unicodeScalars.allSatisfy { ("A"..."Z").contains($0) || $0 == "_" }
    }

    private static func part<Value: Decodable>(_ c: KeyedDecodingContainer<Keys>, _ key: Keys,
                                               _ type: Value.Type) throws -> Part<Value> {
        guard c.contains(key) else { return .unchecked }
        if try c.decodeNil(forKey: key) { return .null }
        return .value(try c.decode(Value.self, forKey: key))
    }

    private static func encode<Value: Encodable>(_ part: Part<Value>, _ key: Keys,
                                                 in c: inout KeyedEncodingContainer<Keys>) throws {
        switch part {
        case .unchecked: break
        case .null: try c.encodeNil(forKey: key)
        case .value(let value): try c.encode(value, forKey: key)
        }
    }

    private static func invalid(_ decoder: any Decoder) -> DecodingError {
        .dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "not a Hearth Brain target"))
    }
}

extension HaBrainTarget.Part {
    func map<Other>(_ transform: (Value) -> Other) -> HaBrainTarget.Part<Other> {
        switch self {
        case .unchecked: .unchecked
        case .null: .null
        case .value(let value): .value(transform(value))
        }
    }
}


/// The session Stop names: the snapshot's top-level `stopTarget` (brain 0.2.4), present only while
/// a stoppable session exists. Read leniently, apart from the strict offer `target`: anything
/// other than an object with a positive whole `sessionId` is no stop target, and Stop stays off.
/// It goes out exactly as the snapshot wrote it (`jsonObject`), every key kept.
public struct HaBrainStopTarget: Sendable, Equatable, Codable {
    public let sessionId: Int64
    /// The object as the snapshot wrote it, re-encoded with sorted keys.
    let json: String

    /// The `stopTarget` of a snapshot body; nil when it is absent, null or unreadable.
    public init?(snapshot: Data) {
        guard let body = (try? JSONSerialization.jsonObject(with: snapshot)) as? [String: Any],
              let object = body["stopTarget"] as? [String: Any] else { return nil }
        self.init(object: object)
    }

    init?(object: [String: Any]) {
        guard let number = object["sessionId"] as? NSNumber, !number.isJSONBoolean,
              number.int64Value > 0, Double(number.int64Value) == number.doubleValue,
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return nil }
        sessionId = number.int64Value
        json = String(decoding: data, as: UTF8.self)
    }

    /// What `POST /api/hearth_brain/command` takes as Stop's `target`.
    public var jsonObject: [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? ["sessionId": sessionId]
    }

    private enum Keys: String, CodingKey { case sessionId, json }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        let json = try container.decode(String.self, forKey: .json)
        guard let object = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
              let value = Self(object: object),
              value.sessionId == (try container.decode(Int64.self, forKey: .sessionId)) else {
            throw DecodingError.dataCorruptedError(forKey: .json, in: container, debugDescription: "not a stop target")
        }
        self = value
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        try container.encode(sessionId, forKey: .sessionId)
        try container.encode(json, forKey: .json)
    }
}
