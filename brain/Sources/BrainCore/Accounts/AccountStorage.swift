import Foundation

/// The one on-disk encoding of `accounts.json` (and of the migration's `gate.json` seed), shared
/// by `AccountStore` and `Migration03` so both write identical files.
/// - Compact JSON, sorted keys, no escaped slashes, every optional key present (explicit `null`).
/// - Dates: `yyyy-MM-ddTHH:mm:ss+00:00` (`BrainJSON.format` in UTC: whole seconds, a numeric
///   offset, never `Z`). Reading accepts exactly that shape with any numeric offset, and
///   nothing else.
/// - `installId`: the lowercase UUID the phone sends as `X-Hearth-Install`; an uppercase one is
///   refused when read.
enum AccountStorage {
    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(format(date))
        }
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            guard let date = parse(text) else {
                throw DecodingError.dataCorruptedError(in: container,
                                                       debugDescription: "not yyyy-MM-ddTHH:mm:ss±HH:MM")
            }
            return date
        }
        return decoder
    }

    static func encode(_ records: [AccountRecord]) throws -> Data {
        try encoder().encode(records.map(StoredAccount.init))
    }

    static func decode(_ data: Data) throws -> [AccountRecord] {
        try decoder().decode([StoredAccount].self, from: data).map(\.record)
    }

    /// `date` truncated to the whole second the file can hold, so a record in memory equals the
    /// one read back.
    static func wholeSecond(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }

    // MARK: - Dates

    private static let utc = BrainJSON.calendar(in: TimeZone(secondsFromGMT: 0) ?? .gmt)

    static func format(_ date: Date) -> String { BrainJSON.format(date, calendar: utc) }

    /// `yyyy-MM-ddTHH:mm:ss±HH:MM` only. The value is checked by formatting it back in its own
    /// offset, so an impossible date (Feb 30, hour 24) is refused rather than rolled over.
    static func parse(_ text: String) -> Date? {
        let chars = Array(text.utf8)
        guard chars.count == 25,
              chars[4] == UInt8(ascii: "-"), chars[7] == UInt8(ascii: "-"), chars[10] == UInt8(ascii: "T"),
              chars[13] == UInt8(ascii: ":"), chars[16] == UInt8(ascii: ":"), chars[22] == UInt8(ascii: ":"),
              chars[19] == UInt8(ascii: "+") || chars[19] == UInt8(ascii: "-") else { return nil }
        func number(_ range: Range<Int>) -> Int? {
            let digits = chars[range]
            guard digits.allSatisfy({ (48...57).contains($0) }) else { return nil }
            return digits.reduce(0) { $0 * 10 + Int($1 - 48) }
        }
        guard let year = number(0..<4), let month = number(5..<7), let day = number(8..<10),
              let hour = number(11..<13), let minute = number(14..<16), let second = number(17..<19),
              let offsetHours = number(20..<22), let offsetMinutes = number(23..<25), offsetMinutes < 60 else {
            return nil
        }
        let offset = (chars[19] == UInt8(ascii: "-") ? -1 : 1) * (offsetHours * 3600 + offsetMinutes * 60)
        guard let zone = TimeZone(secondsFromGMT: offset) else { return nil }
        let calendar = BrainJSON.calendar(in: zone)
        let parts = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
        guard let date = calendar.date(from: parts), BrainJSON.format(date, calendar: calendar) == text else {
            return nil
        }
        return date
    }
}

/// `AccountRecord` as kept in `accounts.json`.
private struct StoredAccount: Codable {
    let id: AccountId
    let nickname: String
    let test: Bool
    let state: AccountState
    let bindings: [StoredBinding]
    let createdAt: Date
    let lastSeenAt: Date?

    init(_ record: AccountRecord) {
        id = record.id
        nickname = record.nickname
        test = record.test
        state = record.state
        bindings = record.bindings.map(StoredBinding.init)
        createdAt = record.createdAt
        lastSeenAt = record.lastSeenAt
    }

    var record: AccountRecord {
        AccountRecord(id: id, nickname: nickname, test: test, state: state, bindings: bindings.map(\.binding),
                      createdAt: createdAt, lastSeenAt: lastSeenAt)
    }

    private enum CodingKeys: String, CodingKey { case id, nickname, test, state, bindings, createdAt, lastSeenAt }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(nickname, forKey: .nickname)
        try c.encode(test, forKey: .test)
        try c.encode(state, forKey: .state)
        try c.encode(bindings, forKey: .bindings)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encodeExplicitly(lastSeenAt, forKey: .lastSeenAt)
    }
}

/// `InstallBinding` as kept in `accounts.json`: the install id as a lowercase UUID string.
private struct StoredBinding: Codable {
    let binding: InstallBinding

    init(_ binding: InstallBinding) { self.binding = binding }

    private enum CodingKeys: String, CodingKey { case installId, deviceModel, appVersion, haUserId, boundAt }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let text = try c.decode(String.self, forKey: .installId)
        guard text == text.lowercased(), let installId = UUID(uuidString: text) else {
            throw DecodingError.dataCorruptedError(forKey: .installId, in: c, debugDescription: "not a lowercase UUID")
        }
        binding = InstallBinding(installId: installId,
                                 deviceModel: try c.decodeIfPresent(String.self, forKey: .deviceModel),
                                 appVersion: try c.decodeIfPresent(String.self, forKey: .appVersion),
                                 haUserId: try c.decodeIfPresent(String.self, forKey: .haUserId),
                                 boundAt: try c.decode(Date.self, forKey: .boundAt))
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(binding.installId.uuidString.lowercased(), forKey: .installId)
        try c.encodeExplicitly(binding.deviceModel, forKey: .deviceModel)
        try c.encodeExplicitly(binding.appVersion, forKey: .appVersion)
        try c.encodeExplicitly(binding.haUserId, forKey: .haUserId)
        try c.encode(binding.boundAt, forKey: .boundAt)
    }
}
