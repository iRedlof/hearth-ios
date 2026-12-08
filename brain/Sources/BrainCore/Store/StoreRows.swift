import Foundation

// What the event store answers. Field names mirror ha-dashboard's `src/pages/brain/brainTypes.ts`
// exactly (`BrainRequest`, `RequestStep`, `RequestTotals`, `SignInStats`, `SessionSpan`,
// `SignInMark`, `CallStats`), so the API (Task 6) can encode them as they are.

/// One line in a request's timeline (`RequestStep`).
public struct RequestStepRow: Sendable, Codable, Equatable {
    public let at: Date
    public let label: String
    public let detail: String?
    /// `plain | ok | warn | fail`.
    public let tone: String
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
    /// Milliseconds from received to finished; nil while in flight and for a dropped request.
    public let durationMs: Int?
    public let note: String
    public let steps: [RequestStepRow]
}

/// Requests received on one local day, by how they ended (`RequestTotals`). A request counts on
/// the day it was received, even when it finishes after midnight.
public struct RequestTotals: Sendable, Codable, Equatable {
    public let requests: Int
    public let finished: Int
    public let failed: Int
    public let dropped: Int
}

/// One sign-in session (`SessionSpan`). `end` is nil while the session is alive.
public struct SessionSpanRow: Sendable, Codable, Equatable {
    public let start: Date
    public let end: Date?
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
    /// The latest successful sign-in on or before that day; nil when there has never been one.
    public let lastSignIn: Date?
    /// Sessions alive at any moment of that day, oldest first.
    public let sessions: [SessionSpanRow]
    /// That day's sign-in attempts, oldest first.
    public let marks: [SignInMarkRow]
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
