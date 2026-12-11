import Foundation

/// Why gate.json, or the legacy signin.json it is seeded from, could not be used. Carries the
/// path and a reason only, never the contents.
public enum GateBookError: Error, Equatable, Sendable {
    case damaged(path: String, reason: String)
    /// Written by a newer brain: never overwritten by this one.
    case newer(path: String, version: Int)
}

/// A relayed hold from the other instance, and when this instance first saw it (its one try per
/// account is counted from then).
struct RelayedHold: Codable, Sendable, Equatable {
    let hold: IpHold
    let since: Date
}

/// What gate.json holds: the breaker's step and hold, the tries used in it, the relayed hold and
/// the brain-wide sign-in history. JSONEncoder's default dates, as signin.json.
struct GateBookState: Codable, Sendable, Equatable {
    static let currentVersion = 1

    var version = GateBookState.currentVersion
    var breaker = DataDomeBreaker()
    var tries = HoldTries()
    var relayed: RelayedHold?
    var signIns = GateSignIns()
    /// Every password sign-in is held until then (lane 1 too): the sign-in history was lost, so
    /// the cap is assumed full for one window (0.2's rule for a damaged signin.json).
    var signInHold: Date?

    /// `own` (gate.json) with a migration seed found beside it: the later hold with its length,
    /// the higher run of blocks, both sign-in histories, the later sign-in hold. Acts and the
    /// relayed hold are the gate's own.
    static func merged(_ own: GateBookState, _ seed: GateBookState) -> GateBookState {
        var next = own
        next.version = currentVersion
        next.breaker = DataDomeBreaker.merged(own.breaker, seed.breaker)
        next.signIns = GateSignIns.union(own.signIns, seed.signIns)
        next.signInHold = [own.signInHold, seed.signInHold].compactMap { $0 }.max()
        return next
    }
}

/// The gate's durable state (`/data/gate.json`, 0600, atomic), so a restart can reset neither the
/// DataDome breaker nor the brain-wide sign-in count. `ChargePointGate` writes it on every change.
public struct GateBook: Sendable, Equatable {
    public static let fileName = "gate.json"

    /// Where the gate keeps it; nil keeps it in memory only (tests, stubs).
    public let url: URL?
    var state: GateBookState

    /// An empty book, kept at `url` once the gate first changes it.
    public init(url: URL? = nil) {
        self.init(url: url, state: GateBookState())
    }

    init(url: URL?, state: GateBookState) {
        self.url = url
        self.state = state
    }

    /// The book at `url`; an empty one when there is no file yet. A damaged or newer file throws:
    /// it is never replaced by an empty book, since that would reset the breaker.
    ///
    /// The 0.3 migration's seed (`{"legacy": IpHistory}`, plan Task 1) is carried over at `now`
    /// (`LegacyIpHistory`), alone or beside the gate's own format. Beside it, the two are merged:
    /// the hold that ends later with its length, the higher run of blocks, both sign-in
    /// histories and the later sign-in hold. A `legacy` key that cannot be read fails safe
    /// (`failSafe`, merged the same way). Either way the book is rewritten at once without it.
    public static func load(at url: URL, now: Date) throws -> GateBook {
        let data: Data?
        do {
            data = try OwnerOnlyFile.read(url)
        } catch {
            throw GateBookError.damaged(path: url.path, reason: "unreadable")
        }
        guard let data else { return GateBook(url: url) }
        let own = try ownState(in: data, path: url.path)
        guard hasLegacyKey(data) else {
            guard let own else { throw GateBookError.damaged(path: url.path, reason: "not a gate book") }
            return GateBook(url: url, state: own)
        }
        let seeded = (try? legacyDecoder().decode(SeedProbe.self, from: data))?.legacy?.state(at: now)
            ?? failSafe(url: nil, now: now).state
        let book = GateBook(url: url, state: own.map { GateBookState.merged($0, seeded) } ?? seeded)
        try book.save(to: url)
        return book
    }

    /// The gate's own state in `data`; nil when the file has no `version` (a seed alone).
    private static func ownState(in data: Data, path: String) throws -> GateBookState? {
        guard let probe = try? JSONDecoder().decode(VersionProbe.self, from: data) else {
            throw GateBookError.damaged(path: path, reason: "not a gate book")
        }
        guard let version = probe.version else { return nil }
        guard version <= GateBookState.currentVersion else { throw GateBookError.newer(path: path, version: version) }
        do {
            return try JSONDecoder().decode(GateBookState.self, from: data)
        } catch {
            throw GateBookError.damaged(path: path, reason: "not a gate book")
        }
    }

    /// Whether the file carries a non-null `legacy` key (the migration's seed).
    private static func hasLegacyKey(_ data: Data) -> Bool {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let legacy = object["legacy"] else { return false }
        return !(legacy is NSNull)
    }

    /// A book for when gate.json is damaged and the brain must still start: the IP is held at the
    /// top step from `now`, so it fails safe (each account keeps one act per step).
    public static func failSafe(url: URL?, now: Date) -> GateBook {
        let top = GatePolicy.ladder
        var state = GateBookState()
        state.breaker = DataDomeBreaker(blocks: top.count, until: now + top[top.count - 1], length: top[top.count - 1])
        return GateBook(url: url, state: state)
    }

    /// Writes the book to `url` (0600, atomic).
    public func save(to url: URL) throws {
        try Self.write(state, to: url)
    }

    static func write(_ state: GateBookState, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try OwnerOnlyFile.write(try encoder.encode(state), to: url)
    }

    /// The gate's own format carries `version`.
    private struct VersionProbe: Decodable {
        let version: Int?
    }

    /// The migration's seed, alone or beside the gate's own format.
    private struct SeedProbe: Decodable {
        let legacy: LegacyIpHistory?
    }

    /// Reads both date forms gate.json can hold: the gate's own (seconds since 2001) and the
    /// migration seed's (`yyyy-MM-ddTHH:mm:ss±HH:MM`, `AccountStorage`).
    static func legacyDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            if let seconds = try? container.decode(Double.self) { return Date(timeIntervalSinceReferenceDate: seconds) }
            let text = try container.decode(String.self)
            guard let date = try? Date.ISO8601FormatStyle().parse(text) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "not an ISO 8601 date")
            }
            return date
        }
        return decoder
    }
}

/// The 0.3 migration's seed (`Migration03.IpHistory`, plan Task 1), read from gate.json's
/// `legacy` key: the IP-level part of 0.2.15's signin.json.
struct LegacyIpHistory: Decodable, Sendable, Equatable {
    let dataDomeBlocks: Int
    let holdUntil: Date?
    let holdLength: TimeInterval?
    /// The owner's one "Sign in now" for that hold was used. Not carried: it belonged to the one
    /// 0.2 account, and each 0.3 account gets its own act per hold step.
    let overrideUsed: Bool?
    let signInsAt: [Date]
    /// 0.2's sign-in hold after an earlier damaged state file.
    let historyHoldUntil: Date?
    /// signin.json was missing or damaged: the history is unknown.
    let historyLost: Bool

    /// The gate's state at `now`: the block run and hold become the breaker, the sign-in starts
    /// the brain-wide history. Lost history holds every sign-in for one cap window, as 0.2 did.
    func state(at now: Date) -> GateBookState {
        var state = GateBookState()
        let ladder = GatePolicy.ladder
        let blocks = min(max(0, dataDomeBlocks), ladder.count)
        let length = holdLength ?? ladder[max(blocks, 1) - 1]
        state.breaker = DataDomeBreaker(blocks: blocks, until: holdUntil, length: length)
        state.breaker.normalize(at: now)
        state.signIns = GateSignIns(stamps: signInsAt.map { GateSignInStamp(account: nil, raw: $0, clamped: $0) })
        let lostHold: Date? = historyLost ? now + GatePolicy.signInWindow : nil
        state.signInHold = [historyHoldUntil, lostHold].compactMap { $0 }.max()
        return state
    }
}
