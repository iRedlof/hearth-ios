import Foundation

// What the event store answers. Field names mirror ha-dashboard's `src/pages/brain/brainTypes.ts`
// exactly (`BrainRequest`, `RequestStep`, `RequestTotals`, `SignInStats`, `SessionSpan`,
// `SignInMark`, `CallStats`), so the API (Task 6) can encode them as they are. A missing optional
// is encoded as an explicit `null` (the dashboard tests `=== null`), never left out: the rows
// with optionals write their own `encode(to:)`.

/// One line in a request's timeline (`RequestStep`).
public struct RequestStepRow: Sendable, Codable, Equatable {
    public let at: Date
    public let label: String
    public let detail: String?
    /// `plain | ok | warn | fail`.
    public let tone: String

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(at, forKey: .at)
        try c.encode(label, forKey: .label)
        try c.encodeExplicitly(detail, forKey: .detail)
        try c.encode(tone, forKey: .tone)
    }
}

/// One request and its timeline (`BrainRequest`).
public struct RequestRow: Sendable, Codable, Equatable {
    public let id: UUID
    public let at: Date
    /// `iphone | dashboard | auto`.
    public let source: String
    public let command: String
    /// Plain-words command name, e.g. "Sign in now".
    public let title: String
    /// `finished | failed | dropped` once over; `received | started` while in flight.
    public let outcome: String
    /// Milliseconds from received to finished (never negative); null while in flight and for a
    /// dropped request.
    public let durationMs: Int?
    public let note: String
    public let steps: [RequestStepRow]

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(at, forKey: .at)
        try c.encode(source, forKey: .source)
        try c.encode(command, forKey: .command)
        try c.encode(title, forKey: .title)
        try c.encode(outcome, forKey: .outcome)
        try c.encodeExplicitly(durationMs, forKey: .durationMs)
        try c.encode(note, forKey: .note)
        try c.encode(steps, forKey: .steps)
    }
}

/// Requests received on one local day, by how they ended (`RequestTotals`). A request counts on
/// the day it was received, even when it finishes after midnight.
public struct RequestTotals: Sendable, Codable, Equatable {
    public let requests: Int
    public let finished: Int
    public let failed: Int
    public let dropped: Int
}

/// One sign-in session (`SessionSpan`). `end` is null while the session is alive.
public struct SessionSpanRow: Sendable, Codable, Equatable {
    public let start: Date
    public let end: Date?
    /// Why it ended (`endReason` on the wire: plain words); nil while alive, or when the store
    /// did not keep it (a session that ended before the reason was recorded).
    public let endReason: SessionEndReason?

    public init(start: Date, end: Date?, endReason: SessionEndReason? = nil) {
        self.start = start; self.end = end; self.endReason = endReason
    }

    private enum CodingKeys: String, CodingKey { case start, end, endReason }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        start = try c.decode(Date.self, forKey: .start)
        end = try c.decodeIfPresent(Date.self, forKey: .end)
        endReason = try c.decodeIfPresent(String.self, forKey: .endReason)
            .flatMap { text in SessionEndReason.allCases.first { $0.text == text } }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(start, forKey: .start)
        try c.encodeExplicitly(end, forKey: .end)
        try c.encodeExplicitly(endReason?.text, forKey: .endReason)
    }
}

/// One password sign-in attempt (`SignInMark`).
public struct SignInMarkRow: Sendable, Codable, Equatable {
    public let at: Date
    public let ok: Bool
}

/// The sign-in card for one local day (`SignInStats`).
public struct SignInStatsRow: Sendable, Codable, Equatable {
    /// Every password sign-in attempt that day, failed ones included.
    public let loginsToday: Int
    public let failedLoginsToday: Int
    public let logoutsToday: Int
    /// The longest session that ended that day, in whole minutes (0 when none ended).
    public let longestEndedMin: Int
    /// The median of the sessions that ended that day, in whole minutes (0 when none ended).
    public let typicalMin: Int
    /// The latest successful sign-in on or before that day; null when there has never been one.
    /// Kept across pruning.
    public let lastSignIn: Date?
    /// Sessions alive at any moment of that day, oldest first.
    public let sessions: [SessionSpanRow]
    /// That day's sign-in attempts, oldest first.
    public let marks: [SignInMarkRow]

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(loginsToday, forKey: .loginsToday)
        try c.encode(failedLoginsToday, forKey: .failedLoginsToday)
        try c.encode(logoutsToday, forKey: .logoutsToday)
        try c.encode(longestEndedMin, forKey: .longestEndedMin)
        try c.encode(typicalMin, forKey: .typicalMin)
        try c.encodeExplicitly(lastSignIn, forKey: .lastSignIn)
        try c.encode(sessions, forKey: .sessions)
        try c.encode(marks, forKey: .marks)
    }
}

/// ChargePoint calls on one local day (`CallStats`). Pushes are always 0 in phase 1.
public struct CallStatsRow: Sendable, Codable, Equatable {
    public let calls: Int
    /// Calls answered 401.
    public let refusedSignedOut: Int
    /// Calls refused by DataDome.
    public let blocked: Int
    /// Calls with no reply (transport error) or an answer other than 2xx, 3xx or 401.
    public let errors: Int
    public let pushesSent: Int
    public let pushesFailed: Int
}

extension KeyedEncodingContainer {
    /// Encodes `value`, or an explicit `null` when it is nil (synthesized `Encodable` leaves the
    /// key out instead).
    mutating func encodeExplicitly<T: Encodable>(_ value: T?, forKey key: Key) throws {
        if let value { try encode(value, forKey: key) } else { try encodeNil(forKey: key) }
    }
}
