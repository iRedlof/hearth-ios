import Foundation

// The API's wire shapes. `SnapshotJSON` has every key of ha-dashboard's `BrainSnapshot`
// (src/pages/brain/brainTypes.ts), none renamed, plus `health`, `watchOnly`, `clockSynced`
// (carry-forward item 5) and `alert`, `nextSignInAt`, `signInHeldUntil`, `storeProblem` (ruling
// R17). Every optional is written as an explicit `null`, never left out; every date is ISO-8601
// with the HA time zone's numeric offset (`2026-12-08T09:00:00-08:00`, `+00:00` in UTC, never
// `Z`), set on the encoder by `BrainJSON.encoder(timeZone:)`; request ids are lowercase.

/// The JSON encoder every API reply uses.
enum BrainJSON {
    static func encoder(timeZone: TimeZone) -> JSONEncoder {
        let calendar = calendar(in: timeZone)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(format(date, calendar: calendar))
        }
        return encoder
    }

    /// `yyyy-MM-ddTHH:mm:ss±HH:MM` in `zone`, whole seconds (truncated). Built by hand because
    /// `ISO8601FormatStyle` writes `Z` for a zero offset.
    static func format(_ date: Date, calendar: Calendar) -> String {
        let zone = calendar.timeZone
        let whole = Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: whole)
        let offset = zone.secondsFromGMT(for: whole)
        let sign = offset < 0 ? "-" : "+"
        let minutes = abs(offset) / 60
        return "\(pad(c.year ?? 0, 4))-\(pad(c.month ?? 0))-\(pad(c.day ?? 0))T\(pad(c.hour ?? 0)):"
            + "\(pad(c.minute ?? 0)):\(pad(c.second ?? 0))\(sign)\(pad(minutes / 60)):\(pad(minutes % 60))"
    }

    static func calendar(in zone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    private static func pad(_ value: Int, _ width: Int = 2) -> String {
        let text = String(value)
        return String(repeating: "0", count: max(0, width - text.count)) + text
    }
}

/// `BrainSnapshot`, from the runtime's `BrainSnapshotDTO`.
struct SnapshotJSON: Encodable {
    let dto: BrainSnapshotDTO

    private enum CodingKeys: String, CodingKey {
        case now, spot, sessionStart, watchOnlySince, runDevice, totals, signIn, calls, requests
        case health, watchOnly, clockSynced, alert, nextSignInAt, signInHeldUntil, storeProblem
    }

    private struct Totals: Encodable {
        let today: RequestTotals
        let week: RequestTotals
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(dto.now, forKey: .now)
        try c.encodeExplicitly(dto.spot.map(QueueSpotJSON.init), forKey: .spot)
        try c.encodeExplicitly(dto.sessionStart, forKey: .sessionStart)
        try c.encode(dto.watchOnlySince, forKey: .watchOnlySince)
        try c.encodeExplicitly(dto.runDevice, forKey: .runDevice)
        try c.encode(Totals(today: dto.totals.today, week: dto.totals.week), forKey: .totals)
        try c.encode(dto.signIn, forKey: .signIn)
        try c.encode(dto.calls, forKey: .calls)
        try c.encode(dto.requests.map(RequestJSON.init), forKey: .requests)
        try c.encodeExplicitly(dto.health?.rawValue, forKey: .health)
        // Phase 1 is watch-only: the brain never acts, so this is always true.
        try c.encode(true, forKey: .watchOnly)
        try c.encode(dto.clockSynced, forKey: .clockSynced)
        // Owner-facing text, e.g. "Sign-in rejected — update the password" (ruling R17).
        try c.encodeExplicitly(dto.alert, forKey: .alert)
        try c.encodeExplicitly(dto.nextSignInAt, forKey: .nextSignInAt)
        try c.encodeExplicitly(dto.signInHeldUntil, forKey: .signInHeldUntil)
        try c.encodeExplicitly(dto.storeProblem, forKey: .storeProblem)
    }
}

/// `QueueSpot`. `position` is null until the first place-in-line read has answered.
struct QueueSpotJSON: Encodable {
    let spot: SeenSpot

    private enum CodingKeys: String, CodingKey {
        case position, building, chargers, joinedAt
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeExplicitly(spot.position, forKey: .position)
        try c.encode(spot.building, forKey: .building)
        try c.encode(spot.chargers, forKey: .chargers)
        // The brain cannot know when the line was joined; it is when the brain first saw it.
        try c.encode(spot.seenSince, forKey: .joinedAt)
    }
}

/// `BrainRequest`. A request still in flight (`received` or `started`) is `"running"` with a null
/// `durationMs` (ruling R16), so the dashboard never shows an outcome it has not had.
struct RequestJSON: Encodable {
    static let running = "running"

    let row: RequestRow

    private enum CodingKeys: String, CodingKey {
        case id, at, source, command, title, outcome, durationMs, note, steps
    }

    func encode(to encoder: any Encoder) throws {
        let inFlight = StoreVocabulary.inFlight.contains(row.outcome)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(row.id.uuidString.lowercased(), forKey: .id)
        try c.encode(row.at, forKey: .at)
        try c.encode(row.source, forKey: .source)
        try c.encode(row.command, forKey: .command)
        try c.encode(row.title, forKey: .title)
        try c.encode(inFlight ? Self.running : row.outcome, forKey: .outcome)
        try c.encodeExplicitly(inFlight ? nil : row.durationMs, forKey: .durationMs)
        try c.encode(row.note, forKey: .note)
        try c.encode(row.steps, forKey: .steps)
    }
}

/// `GET /v1/requests`: `{"requests": [BrainRequest]}`, newest first.
struct RequestsJSON: Encodable {
    let requests: [RequestJSON]
}

/// `GET /v1/health`.
struct HealthJSON: Encodable {
    let ok: Bool
    let version: String
}

/// `POST /v1/command`'s 202, with the id in lowercase.
struct AcceptedJSON: Encodable {
    let requestId: UUID

    private enum CodingKeys: String, CodingKey { case requestId }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(requestId.uuidString.lowercased(), forKey: .requestId)
    }
}

/// Every refusal with a body: `{"error": "..."}`. The text never carries anything the caller sent.
struct ErrorJSON: Encodable {
    let error: String
}
