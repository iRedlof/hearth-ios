import Foundation
import Hummingbird
import HummingbirdTesting
import Testing
@testable import BrainCore

// The HTTP API under test: a `RuntimeHarness` (stub ChargePoint, manual clock, temp files)
// behind `BrainAPI`, driven through Hummingbird's in-process router test client.

/// A fake shared secret (the real one is 32 random bytes from /data/secret, hex).
let apiSecret = String(repeating: "ab", count: 32)

struct APIHarness {
    let runtime: RuntimeHarness
    let commands: CommandQueue
    let api: BrainAPI
    let logs: LogCapture

    static func make(saved: CpCredentials? = StubAccount.credentials, commandCapacity: Int = 8,
                     stub: StubChargePoint = StubChargePoint(),
                     keptFiles: KeptFileOps? = nil) async throws -> APIHarness {
        let runtime = try await RuntimeHarness.make(saved: saved, stub: stub, keptFiles: keptFiles)
        await runtime.secrets.add(credentials: [apiSecret])
        return over(runtime, commandCapacity: commandCapacity)
    }

    /// A second API (a fresh command queue, as after a restart of the API layer) over `runtime`.
    static func over(_ runtime: RuntimeHarness, commandCapacity: Int = 8) -> APIHarness {
        let logs = LogCapture()
        let commands = CommandQueue(capacity: commandCapacity)
        let api = BrainAPI(
            runtime: runtime.runtime, store: runtime.store, secret: apiSecret, commands: commands,
            log: BrainLog(secrets: runtime.secrets, clock: runtime.clock, sink: logs.sink), timeZone: losAngeles)
        return APIHarness(runtime: runtime, commands: commands, api: api, logs: logs)
    }

    /// Runs `body` against the API's router (no socket).
    func test<T: Sendable>(_ body: @Sendable (any TestClientProtocol) async throws -> T) async throws -> T {
        try await Application(responder: api.responder()).test(.router) { client in try await body(client) }
    }

    /// Every log line, the runtime's and the API's.
    var allLogs: [String] { runtime.logs.lines + logs.lines }

    func cleanup() { runtime.cleanup() }
}

/// `Authorization: Bearer <apiSecret>`, plus a JSON content type.
func authorized(_ secret: String = apiSecret) -> HTTPFields {
    var fields = HTTPFields()
    fields[.authorization] = "Bearer \(secret)"
    fields[.contentType] = "application/json"
    return fields
}

/// A `signIn` command body.
func signInBody(_ id: String, source: String = "dashboard") -> ByteBuffer {
    jsonBody(["command": "signIn", "source": source, "requestId": id])
}

func jsonBody(_ object: [String: Any]) -> ByteBuffer {
    // `try!`: test fixtures are always valid JSON objects.
    ByteBuffer(bytes: try! JSONSerialization.data(withJSONObject: object))
}

extension TestResponse {
    var text: String { String(buffer: body) }

    func jsonObject() throws -> [String: Any] {
        let value = try JSONSerialization.jsonObject(with: Data(text.utf8))
        return try #require(value as? [String: Any])
    }
}

/// Appends a whole request (received, then finished with `outcome`, or left in flight when nil).
func appendRequest(_ store: EventStore, id: UUID = UUID(), at: Date, outcome: String?, note: String = "",
                   command: String = "signIn", source: String = "dashboard") async throws {
    try await store.append(.requestReceived(id: id, source: source, command: command), at: at)
    try await store.append(.requestStep(id: id, label: "Received from Dashboard", detail: nil, tone: "plain"), at: at)
    guard let outcome else { return }
    try await store.append(.requestFinished(id: id, outcome: outcome, note: note), at: at + 2)
}

// MARK: - brainTypes.ts, field for field

/// ISO-8601 with an explicit numeric offset (`2026-12-08T09:00:00-08:00`), as the API promises.
var isoWithOffset: Regex<Substring> { #/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}[+-]\d{2}:\d{2}$/# }

func dashboardDecoder() -> JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .custom { decoder in
        let text = try decoder.singleValueContainer().decode(String.self)
        guard text.wholeMatch(of: isoWithOffset) != nil, let date = try? Date(text, strategy: .iso8601) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "not ISO-8601 with an offset: \(text)"))
        }
        return date
    }
    return decoder
}

/// `BrainSnapshot` in ha-dashboard's src/pages/brain/brainTypes.ts, plus `health`, `watchOnly`
/// and `clockSynced`. Fields brainTypes.ts declares non-null but the brain may not know yet are
/// optional here (carry-forward items 5 and 8): `sessionStart`, `runDevice`, `lastSignIn`,
/// and `QueueSpot.position` before the first place-in-line read.
struct DashboardSnapshot: Decodable {
    struct QueueSpot: Decodable {
        let position: Int?
        let building: String
        let chargers: Int
        let joinedAt: Date
    }

    struct Totals: Decodable {
        let today: RequestTotals
        let week: RequestTotals
    }

    struct RequestTotals: Decodable, Equatable {
        let requests: Int
        let finished: Int
        let failed: Int
        let dropped: Int
    }

    struct SessionSpan: Decodable {
        let start: Date
        let end: Date?
    }

    struct SignInMark: Decodable {
        let at: Date
        let ok: Bool
    }

    struct SignInStats: Decodable {
        let loginsToday: Int
        let failedLoginsToday: Int
        let logoutsToday: Int
        let longestEndedMin: Int
        let typicalMin: Int
        let lastSignIn: Date?
        let sessions: [SessionSpan]
        let marks: [SignInMark]
    }

    struct CallStats: Decodable {
        let calls: Int
        let refusedSignedOut: Int
        let blocked: Int
        let errors: Int
        let pushesSent: Int
        let pushesFailed: Int
    }

    struct RequestStep: Decodable {
        let at: Date
        let label: String
        let detail: String?
        let tone: String
    }

    struct BrainRequest: Decodable {
        let id: String
        let at: Date
        let source: String
        let command: String
        let title: String
        let outcome: String
        let durationMs: Int?
        let note: String
        let steps: [RequestStep]
    }

    let now: Date
    let spot: QueueSpot?
    let sessionStart: Date?
    let watchOnlySince: Date
    let runDevice: String?
    let totals: Totals
    let signIn: SignInStats
    let calls: CallStats
    let requests: [BrainRequest]
    let health: String?
    let watchOnly: Bool
    let clockSynced: Bool
    // Ruling R17: the owner-facing alert and the sign-in timing, beyond brainTypes.ts.
    let alert: String?
    let nextSignInAt: Date?
    let signInHeldUntil: Date?
    let storeProblem: String?

    /// The exact keys of each object, for the "nothing more, nothing less" checks: every
    /// brainTypes.ts key (`dashboardKeys`) plus the brain's own (`extraKeys`, ruling R17).
    static let dashboardKeys: Set<String> = ["now", "spot", "sessionStart", "watchOnlySince", "runDevice",
                                             "totals", "signIn", "calls", "requests"]
    static let extraKeys: Set<String> = ["health", "watchOnly", "clockSynced", "alert", "nextSignInAt",
                                         "signInHeldUntil", "storeProblem", "location", "acceptMode", "run",
                                         "capabilities", "phone", "target", "settings", "lastReadAt", "account", "clients", "stopTarget",
                                         "push"]
    static var keys: Set<String> { dashboardKeys.union(extraKeys) }
    /// Phase 2: the saved location (null when none) and the run (always present; `active` says).
    static let locationKeys: Set<String> = ["name", "address", "chargers", "plugs"]
    static let runKeys: Set<String> = ["active", "startedAt", "source", "state", "deadline", "auto"]
    static let spotKeys: Set<String> = ["position", "building", "chargers", "joinedAt", "state", "offer"]
    static let totalsKeys: Set<String> = ["requests", "finished", "failed", "dropped"]
    static let signInKeys: Set<String> = ["loginsToday", "failedLoginsToday", "logoutsToday", "longestEndedMin",
                                          "typicalMin", "lastSignIn", "sessions", "marks"]
    static let callKeys: Set<String> = ["calls", "refusedSignedOut", "blocked", "errors", "pushesSent",
                                        "pushesFailed"]
    static let requestKeys: Set<String> = ["id", "at", "source", "command", "title", "outcome", "durationMs",
                                           "note", "steps"]
    static let stepKeys: Set<String> = ["at", "label", "detail", "tone"]
}
