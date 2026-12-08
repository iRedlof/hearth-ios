import Foundation

// The API's wire shapes. `SnapshotJSON` is ha-dashboard's `BrainSnapshot`
// (src/pages/brain/brainTypes.ts) key for key, plus `health`, `watchOnly` and `clockSynced`, and
// nothing else (carry-forward item 5). Every optional is written as an explicit `null`, never
// left out, and every date is ISO-8601 with the HA time zone's offset
// (`2026-12-08T09:00:00-08:00`), set on the encoder by `BrainJSON.encoder(timeZone:)`.

/// The JSON encoder every API reply uses.
enum BrainJSON {
    static func encoder(timeZone: TimeZone) -> JSONEncoder {
        let style = Date.ISO8601FormatStyle(timeZoneSeparator: .colon, timeZone: timeZone)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(style.format(date))
        }
        return encoder
    }
}

/// `BrainSnapshot`, from the runtime's `BrainSnapshotDTO`.
struct SnapshotJSON: Encodable {
    let dto: BrainSnapshotDTO

    private enum CodingKeys: String, CodingKey {
        case now, spot, sessionStart, watchOnlySince, runDevice, totals, signIn, calls, requests
        case health, watchOnly, clockSynced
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
        try c.encode(row.id, forKey: .id)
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

/// `POST /v1/command`'s 202.
struct AcceptedJSON: Encodable {
    let requestId: UUID
}

/// Every refusal with a body: `{"error": "..."}`. The text never carries anything the caller sent.
struct ErrorJSON: Encodable {
    let error: String
}
