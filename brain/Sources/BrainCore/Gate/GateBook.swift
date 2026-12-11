import Foundation

/// Why gate.json, or the legacy signin.json it is seeded from, could not be used. Carries the
/// path and a reason only, never the contents.
public enum GateBookError: Error, Equatable, Sendable {
    case damaged(path: String, reason: String)
    /// Written by a newer brain: never overwritten by this one.
    case newer(path: String, version: Int)
    /// The legacy 0.2.x signin.json could not be read as one.
    case damagedLegacy(reason: String)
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
    /// A file holding only the 0.3 migration's seed (`{"legacy": IpHistory}`, plan Task 1) is
    /// carried over at `now` (`LegacyIpHistory`) and rewritten at once in the gate's own format.
    /// A `legacy` key beside the gate's own format is ignored.
    public static func load(at url: URL, now: Date = Date()) throws -> GateBook {
        let data: Data?
        do {
            data = try OwnerOnlyFile.read(url)
        } catch {
            throw GateBookError.damaged(path: url.path, reason: "unreadable")
        }
        guard let data else { return GateBook(url: url) }
        guard let probe = try? JSONDecoder().decode(VersionProbe.self, from: data) else {
            throw GateBookError.damaged(path: url.path, reason: "not a gate book")
        }
        if let version = probe.version {
            guard version <= GateBookState.currentVersion else {
                throw GateBookError.newer(path: url.path, version: version)
            }
            do {
                return GateBook(url: url, state: try JSONDecoder().decode(GateBookState.self, from: data))
            } catch {
                throw GateBookError.damaged(path: url.path, reason: "not a gate book")
            }
        }
        guard let legacy = (try? legacyDecoder().decode(SeedProbe.self, from: data))?.legacy else {
            throw GateBookError.damaged(path: url.path, reason: "not a gate book")
        }
        let book = GateBook(url: url, state: legacy.state(at: now))
        try book.save(to: url)
        return book
    }

    /// The book carried over from a 0.2.x single-account `signin.json` (plan Task 1, migration
    /// step 2): its sign-in starts become the brain-wide history, and its DataDome block run and
    /// hold become the IP's breaker. Nil data (no legacy file) is an empty book. Save it with
    /// `save(to:)`.
    public static func seed(legacySignIn data: Data?, at now: Date) throws -> GateBook {
        guard let data else { return GateBook() }
        let legacy: LegacySignIn
        do {
            legacy = try JSONDecoder().decode(LegacySignIn.self, from: data)
        } catch {
            throw GateBookError.damagedLegacy(reason: "not a sign-in state")
        }
        guard legacy.version == SignInState.currentVersion else {
            throw GateBookError.damagedLegacy(reason: "unknown version \(legacy.version)")
        }
        var state = GateBookState()
        let stamps = (legacy.machine.attempts ?? []).map {
            GateSignInStamp(account: nil, raw: $0.raw, clamped: $0.clamped)
        }
        state.signIns = GateSignIns(stamps: stamps)
        state.signInHold = legacy.holdUntil
        if let hold = legacy.machine.blockHold {
            state.breaker = DataDomeBreaker(blocks: min(hold.blocks, GatePolicy.ladder.count), until: hold.until,
                                            length: hold.length)
        }
        state.breaker.normalize(at: now)
        return GateBook(url: nil, state: state)
    }

    /// The URL form of `seed(legacySignIn:at:)`: reads the legacy file (missing: an empty book).
    public static func seed(legacySignInAt url: URL, at now: Date) throws -> GateBook {
        let data: Data?
        do {
            data = try OwnerOnlyFile.read(url)
        } catch {
            throw GateBookError.damagedLegacy(reason: "unreadable")
        }
        return try seed(legacySignIn: data, at: now)
    }

    /// A book for when gate.json is damaged and the brain must still start: the IP is held at the
    /// top step from `now`, so it fails safe (lanes 1–2 keep one try).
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

    /// The gate's own format carries `version`; any other key beside it (`legacy`) is ignored.
    private struct VersionProbe: Decodable {
        let version: Int?
    }

    /// Without `version`, the file is the migration's seed (`legacy`).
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

    /// The parts of a 0.2.x signin.json (`SignInState`) the gate carries over.
    private struct LegacySignIn: Decodable {
        let version: Int
        let machine: Machine
        /// 0.2's sign-in hold after an earlier damaged state file.
        let holdUntil: Date?

        struct Machine: Decodable {
            let attempts: [CapStamp]?
            let blockHold: BlockHold?
        }
    }
}

/// The 0.3 migration's seed (`Migration03.IpHistory`, plan Task 1), read from gate.json's
/// `legacy` key: the IP-level part of 0.2.15's signin.json.
struct LegacyIpHistory: Decodable, Sendable, Equatable {
    let dataDomeBlocks: Int
    let holdUntil: Date?
    let holdLength: TimeInterval?
    /// The owner's one "Sign in now" for that hold was used. Not carried: it belonged to the one
    /// 0.2 account, and each 0.3 account gets its own try per hold.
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
