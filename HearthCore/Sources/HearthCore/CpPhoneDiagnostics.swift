import Foundation

// Phone → brain diagnostics (brain 0.3.26): the phone keeps a small record of what its app, widgets
// and Live Activity did (intent runs, timeline reloads, Live Activity lifecycle, brain reads, app
// lifecycle, caught errors) and uploads it to `POST /api/hearth_brain/{instance}/phone/diagnostics`
// (the brain's `/v1/phone/diagnostics`), where it lands in the account's event journal as kind
// `phone`. Both sides use this file: the phone to record and encode, the brain to decode and
// validate. Every entry is compact and carries no secret: fixed words, numbers, times and short
// text scrubbed by `CpPhoneDiagnosticText` (never an email, token, host, URL, address or name).

/// The limits both sides keep.
public enum CpPhoneDiagnosticPolicy {
    /// Entries in one upload, and its largest body.
    public static let maxEntriesPerRequest = 200
    public static let maxBytesPerRequest = 64 * 1024
    /// The phone uploads at most this much a day; the brain takes a little more per phone.
    public static let maxBytesPerDay = 1024 * 1024
    /// An entry older than this, or this far in the future, is not taken.
    public static let maxAge: TimeInterval = 15 * 86_400
    public static let maxAhead: TimeInterval = 86_400
    public static let maxNameLength = 40
    public static let maxWordLength = 24
    public static let maxMessageLength = 160
    /// The longest duration kept (an hour); a longer one is left out.
    public static let maxMs = 3_600_000
    /// What the brain calls a slow intent run (its daily self-check's P1).
    public static let slowIntentMs = 10_000
}

/// One thing the phone saw. Fields that do not apply are nil (left out of the JSON).
public struct CpPhoneDiagnostic: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        /// A widget or Live Activity intent ran (`name`: the intent, `outcome`, `code`, `ms`,
        /// `tapAt`, `ringAt`).
        case intent
        /// A WidgetKit timeline was drawn (`reason`: push, intent, foreground, timeline; `state`:
        /// the card's state kind, e.g. `inLine #3`).
        case reload
        /// Live Activity lifecycle (`name`: start, end, replace, stale, tokenRegistered,
        /// tokenChanged; `hasToken`: that a token exists, never the token).
        case liveActivity
        /// A read from the brain (`name`: the route, `http`, `ms`, `code`, `message`).
        case read
        /// App lifecycle (`name`: launch, foreground, backgroundRefresh; `version`).
        case app
        /// A caught error (`code`: its type, `message`).
        case error
    }

    /// When it happened, by the phone's clock.
    public var t: Date
    public var kind: Kind
    public var name: String
    /// Where: app, widget or liveActivity.
    public var surface: String?
    /// done, failed, timedOut or cancelled.
    public var outcome: String?
    /// A failure's reason code, or an error's type.
    public var code: String?
    public var message: String?
    public var ms: Int?
    /// When the intent was tapped, and when its ring was first drawn (when known).
    public var tapAt: Date?
    public var ringAt: Date?
    public var reason: String?
    public var state: String?
    public var http: Int?
    /// The app's version and build, `1.4.2 (123)`.
    public var version: String?
    public var hasToken: Bool?
    /// The entry's own id on this install (its ring's order, increasing): the brain writes an entry
    /// it already has from this phone only once, so a batch sent twice is never two lines.
    public var seq: Int?
    /// The ring `seq` counts in (a random UUID, new whenever the phone's ring starts over): a ring
    /// that starts over reuses seqs, and its entries must never be taken for a re-send.
    public var epoch: String?

    public init(t: Date, kind: Kind, name: String, surface: String? = nil, outcome: String? = nil,
                code: String? = nil, message: String? = nil, ms: Int? = nil, tapAt: Date? = nil,
                ringAt: Date? = nil, reason: String? = nil, state: String? = nil, http: Int? = nil,
                version: String? = nil, hasToken: Bool? = nil, seq: Int? = nil, epoch: String? = nil) {
        self.t = t; self.kind = kind; self.name = name; self.surface = surface; self.outcome = outcome
        self.code = code; self.message = message; self.ms = ms; self.tapAt = tapAt; self.ringAt = ringAt
        self.reason = reason; self.state = state; self.http = http; self.version = version
        self.hasToken = hasToken; self.seq = seq; self.epoch = epoch
    }

    /// The entry as it may be kept and sent: every text field scrubbed and bounded (empty ones left
    /// out), numbers out of range left out; nil when its time is out of range or it has no name.
    public func validated(now: Date) -> CpPhoneDiagnostic? {
        guard t >= now - CpPhoneDiagnosticPolicy.maxAge, t <= now + CpPhoneDiagnosticPolicy.maxAhead else { return nil }
        func text(_ value: String?, _ limit: Int) -> String? {
            guard let value else { return nil }
            let clean = CpPhoneDiagnosticText.scrub(value, limit: limit)
            return clean.isEmpty ? nil : clean
        }
        func time(_ value: Date?) -> Date? {
            value.flatMap { $0 >= t - 3600 && $0 <= t + 3600 ? $0 : nil }
        }
        let word = CpPhoneDiagnosticPolicy.maxWordLength
        guard let name = text(name, CpPhoneDiagnosticPolicy.maxNameLength) else { return nil }
        return CpPhoneDiagnostic(
            t: t, kind: kind, name: name, surface: text(surface, word), outcome: text(outcome, word),
            code: text(code, CpPhoneDiagnosticPolicy.maxNameLength),
            message: text(message, CpPhoneDiagnosticPolicy.maxMessageLength),
            ms: ms.flatMap { (0...CpPhoneDiagnosticPolicy.maxMs).contains($0) ? $0 : nil },
            tapAt: time(tapAt), ringAt: time(ringAt), reason: text(reason, word), state: text(state, word),
            http: http.flatMap { (100...599).contains($0) ? $0 : nil }, version: text(version, word),
            hasToken: hasToken, seq: seq.flatMap { $0 >= 0 ? $0 : nil },
            epoch: epoch.flatMap { UUID(uuidString: $0) }?.uuidString.lowercased())
    }
}

/// An upload's body: `{"entries":[CpPhoneDiagnostic]}`, times in seconds since 1970.
public enum CpPhoneDiagnosticBatch {
    private struct Body: Encodable {
        let entries: [CpPhoneDiagnostic]
    }

    /// Decodes each entry on its own: one the decoder cannot read (a wrong type, an unknown kind)
    /// is nil, and the others are kept. Unknown fields are dropped.
    private struct Lossy: Decodable {
        let entries: [Entry]

        struct Entry: Decodable {
            let value: CpPhoneDiagnostic?
            init(from decoder: any Decoder) throws {
                value = try? CpPhoneDiagnostic(from: decoder)
            }
        }
    }

    public static func encode(_ entries: [CpPhoneDiagnostic]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .secondsSince1970
        return try encoder.encode(Body(entries: entries))
    }

    /// The body's entries in order, nil for each one that cannot be read; throws when the body is
    /// not `{"entries":[…]}`.
    public static func decode(_ data: Data) throws -> [CpPhoneDiagnostic?] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(Lossy.self, from: data).entries.map(\.value)
    }

    /// The oldest entries that fit one upload: at most `maxEntriesPerRequest`, and an encoded body
    /// of at most `limit` bytes.
    public static func first(of entries: [CpPhoneDiagnostic],
                             limit: Int = CpPhoneDiagnosticPolicy.maxBytesPerRequest) -> [CpPhoneDiagnostic] {
        var count = min(entries.count, CpPhoneDiagnosticPolicy.maxEntriesPerRequest)
        while count > 0 {
            let batch = Array(entries.prefix(count))
            if let body = try? encode(batch), body.count <= limit { return batch }
            count = count * 3 / 4
        }
        return []
    }
}
