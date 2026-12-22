import Foundation
import os

// One tap on a Quick or Favourites tile sends at most one command (QA-41). The pattern is the
// garage's and the lock's (#222): the tap is written down first, the intent returns so the card
// draws it running, and the one call is claimed under the store's lock within the dispatch
// deadline (F-61). A script's call can end before a double tap's second tap arrives, so "is one
// running?" is not enough: every tile is drawn with a single-use token (F-64), and a tap from a
// drawing already used sends nothing.

/// The last tap on one tile: what it asked for, whether its call went out, and how it ended.
public struct TileRun: Codable, Equatable, Sendable {
    public enum Ending: String, Codable, Sendable {
        /// Home Assistant took the command.
        case done
        /// Known not run: expired, unavailable, unreadable, or refused by Home Assistant.
        case notSent
        /// It went out and no answer came back: it may have run.
        case unconfirmed
    }

    public let id: String
    public let opID: String
    public let turnOn: Bool
    public let startedAt: Date
    public var sentAt: Date?
    public var ending: Ending?
    public var endedAt: Date?

    public init(id: String, opID: String, turnOn: Bool, startedAt: Date, sentAt: Date? = nil,
                ending: Ending? = nil, endedAt: Date? = nil) {
        self.id = id; self.opID = opID; self.turnOn = turnOn; self.startedAt = startedAt
        self.sentAt = sentAt; self.ending = ending; self.endedAt = endedAt
    }

    var isScript: Bool { id.hasPrefix("script.") }
}

/// A run nothing ended (iOS took the process) stops reading as running this long after its tap: the
/// 15 s send deadline plus the call's 10 s timeout, so it reads "Running…" only while a call can be
/// in flight.
public let tileRunBound: TimeInterval = widgetDispatchHardCap + 10
/// How soon after a tap a widget drawing it running reads again, in case the run's own reload never came.
public let tileRunReadBackAfter: TimeInterval = 5
/// How long a failed run stays on its tile, as a failed ChargePoint command does on its card.
public let tileRunEndingShownFor: TimeInterval = CpBrainCommandFeedback.failureShownFor

public enum TileRunPhase: String, Sendable, Equatable {
    case idle, running, notSent, unconfirmed
}

extension TileRun {
    /// What the tile says at `now`. A wall clock moved back past the tap ends it at once.
    public func phase(now: Date) -> TileRunPhase {
        let since = now.timeIntervalSince(endedAt ?? startedAt)
        guard since >= -widgetDispatchSkewTolerance else { return .idle }
        switch ending {
        case .done?: return .idle
        case .notSent?: return since < tileRunEndingShownFor ? .notSent : .idle
        case .unconfirmed?: return since < tileRunEndingShownFor ? .unconfirmed : .idle
        case nil:
            if since < tileRunBound { return .running }
            // Its entry is drawn ahead, from a record read before the call: it can't say "didn't run".
            return since < tileRunBound + tileRunEndingShownFor ? .unconfirmed : .idle
        }
    }

    /// When the tile next reads differently with nothing new read: each is a timeline entry, so a
    /// run ended with its process never stays "Running…".
    public func redrawDates(after now: Date) -> [Date] {
        let dates: [Date]
        switch ending {
        case .done?: dates = []
        case .notSent?, .unconfirmed?: dates = [(endedAt ?? startedAt).addingTimeInterval(tileRunEndingShownFor)]
        case nil:
            let bound = startedAt.addingTimeInterval(tileRunBound)
            dates = [bound, bound.addingTimeInterval(tileRunEndingShownFor)]
        }
        return dates.filter { $0 > now }
    }
}

/// What a drawn tile's tap carries: the run it was drawn after and what it showed.
public struct TileTapToken: Equatable, Sendable {
    let opID: String
    let phase: TileRunPhase

    /// "" for a tile no tap was ever recorded on.
    public var encoded: String { opID.isEmpty ? "" : "\(opID)|\(phase.rawValue)" }

    init(run: TileRun?, phase: TileRunPhase) { opID = run?.opID ?? ""; self.phase = run == nil ? .idle : phase }

    init?(_ encoded: String) {
        if encoded.isEmpty { opID = ""; phase = .idle; return }
        let parts = encoded.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, !parts[0].isEmpty, let phase = TileRunPhase(rawValue: parts[1]) else { return nil }
        opID = parts[0]; self.phase = phase
    }
}

/// What a tap may do.
public enum TileTapDecision: Equatable, Sendable {
    /// Its one command may go.
    case start
    /// "No answer · Check again": read the switch again, send nothing.
    case recheck
    /// Drawn before the last tap or its end (a double tap, a stale card): send nothing, redraw.
    case used
}

public func tileTapDecision(shown: String, last: TileRun?, now: Date) -> TileTapDecision {
    guard let token = TileTapToken(shown), token.opID == last?.opID ?? "" else { return .used }
    guard let last else { return .start }
    let phase = last.phase(now: now)
    // An unanswered switch that then read as asked for is drawn plain: its tap is a new one.
    let settled = token.phase == .idle && phase == .unconfirmed && !last.isScript
    guard token.phase == phase || settled else { return .used }
    switch token.phase {
    case .running: return .used
    case .idle, .notSent: return .start
    case .unconfirmed: return last.isScript ? .start : .recheck
    }
}

/// How a tile draws its last tap.
public struct TileRunLook: Equatable, Sendable {
    /// Its state line, most complete first; empty: the tile's own reading.
    public let readings: [String]
    /// What VoiceOver says in place of the tile's name and reading; nil: those.
    public let spoken: String?
    public let token: String

    static let untouched = TileRunLook(readings: [], spoken: nil, token: "")
}

private enum TileRunCopy {
    static let running = ["Running…", "Running"]
    static let turningOn = "Turning on…"
    static let turningOff = "Turning off…"
    static let didntRun = ["Didn't run · Try again", "Didn't run · Retry", "Didn't run"]
    static let notSent = ["Not sent · Try again", "Not sent · Retry", "Not sent"]
    static let notConfirmed = "Not confirmed"
    static let noAnswer = ["No answer · Check again", "No answer · Check", "No answer"]
    static func isRunning(_ name: String) -> String { "\(name), running" }
    static func mayHaveRun(_ name: String) -> String { "\(name) may have run; not confirmed." }
}

/// `on`: the switch as just read (nil for a script). Copy: F-64 (scripts), F-65 (switches).
func tileRunLook(_ run: TileRun?, name: String, on: Bool?, now: Date) -> TileRunLook {
    guard let run else { return .untouched }
    var phase = run.phase(now: now)
    if phase == .unconfirmed, !run.isScript, on == run.turnOn { phase = .idle }
    let token = TileTapToken(run: run, phase: phase).encoded
    let readings: [String] = switch phase {
    case .idle: []
    case .running: run.isScript ? TileRunCopy.running : [run.turnOn ? TileRunCopy.turningOn : TileRunCopy.turningOff]
    case .notSent: run.isScript ? TileRunCopy.didntRun : TileRunCopy.notSent
    case .unconfirmed: run.isScript ? [TileRunCopy.notConfirmed] : TileRunCopy.noAnswer
    }
    let spoken: String? = switch phase {
    case .running where run.isScript: TileRunCopy.isRunning(name)
    case .unconfirmed where run.isScript: TileRunCopy.mayHaveRun(name)
    default: nil
    }
    return TileRunLook(readings: readings, spoken: spoken, token: token)
}

/// When a widget showing `runs` must redraw, soonest first.
public func tileRunRedrawDates(_ runs: [String: TileRun], after now: Date) -> [Date] {
    Array(Set(runs.values.flatMap { $0.redrawDates(after: now) })).sorted()
}

/// When a widget showing `runs` should next read, at `normal` at the latest.
public func tileRunNextRead(_ runs: [String: TileRun], now: Date, normal: Date) -> Date {
    runs.values.contains { $0.phase(now: now) == .running } ? min(normal, now.addingTimeInterval(tileRunReadBackAfter)) : normal
}

/// The last tap on each tile, per widget and account, in one App Group record. Every change is made
/// under the storage's lock, so of two taps only one can claim a drawing.
public struct TileRunStore: Sendable {
    public static let recordName = "tile-runs"
    public static let maximumBytes = 128 * 1024
    static let keepAtMost = 200
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "TileRun")

    private let storage: any CpBrainModeStorage
    private let kind: String
    private let scope: String

    public init(storage: any CpBrainModeStorage, kind: String, scope: String) {
        self.storage = storage; self.kind = kind; self.scope = scope
    }

    private var prefix: String { "\(kind)|\(scope)|" }

    /// This widget's runs by entity id.
    public func runs() throws -> [String: TileRun] {
        let mine = Self.decode(try storage.read()).filter { $0.key.hasPrefix(prefix) }
        return Dictionary(mine.values.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Decides the tap, and records it as the tile's run when it may send.
    public func tap(id: String, turnOn: Bool, shown: String, opID: String = UUID().uuidString,
                    now: Date) throws -> (decision: TileTapDecision, run: TileRun?) {
        var decision = TileTapDecision.used
        var started: TileRun?
        try change(id) { last in
            decision = tileTapDecision(shown: shown, last: last, now: now)
            switch decision {
            case .used: return nil
            case .recheck:
                var checked = last
                checked?.ending = .done
                checked?.endedAt = now
                return checked
            case .start:
                started = TileRun(id: id, opID: opID, turnOn: turnOn, startedAt: now)
                return started
            }
        }
        return (decision, started)
    }

    /// The run's one permission to send (F-61), given once: never for a run that ended, was
    /// replaced, already claimed it, or is past its deadline.
    public func claimDispatch(_ run: TileRun, preflightEnded: Date, monotonicAge: TimeInterval,
                              now: Date) throws -> WidgetDispatchClaim {
        var claim = WidgetDispatchClaim.notCurrent
        try change(run.id) { last in
            guard var last, last.opID == run.opID, last.ending == nil, last.sentAt == nil else { return nil }
            if let expiry = widgetDispatchExpiry(tap: last.startedAt, preflightEnded: preflightEnded, now: now,
                                                 monotonicAge: monotonicAge) {
                claim = .late(expiry)
                return nil
            }
            claim = .claimed
            last.sentAt = now
            return last
        }
        return claim
    }

    public func finish(_ run: TileRun, _ ending: TileRun.Ending, now: Date) throws {
        try change(run.id) { last in
            guard var last, last.opID == run.opID else { return nil }
            last.ending = ending
            last.endedAt = now
            return last
        }
    }

    private func change(_ id: String, _ body: (TileRun?) -> TileRun?) throws {
        try storage.update { data in
            let all = Self.decode(data)
            guard let next = body(all[prefix + id]) else { return nil }
            let merged = all.merging([prefix + id: next]) { _, new in new }
            let kept = merged.sorted { $0.value.startedAt > $1.value.startedAt }.prefix(Self.keepAtMost)
            return try JSONEncoder().encode(Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) }))
        }
    }

    /// An unreadable record is no record: a tile drawn from it then redraws before it can send.
    private static func decode(_ data: Data?) -> [String: TileRun] {
        guard let data else { return [:] }
        do { return try JSONDecoder().decode([String: TileRun].self, from: data) } catch {
            logger.error("unreadable tile runs: \(error.localizedDescription, privacy: .public)")
            return [:]
        }
    }
}

/// A begun run's step: one read, one claim, at most one call. `send` gets the check to make at the
/// request's dispatch boundary; a call stopped before it was allowed there never left. Never re-sent.
public func runTileStep(isCurrent: @escaping @Sendable () -> Bool,
                        available: @Sendable () async throws -> Bool,
                        claimDispatch: @Sendable (_ preflightEnded: Date) throws -> WidgetDispatchClaim,
                        inTime: @escaping @Sendable () -> Bool,
                        send: @Sendable (_ mayLeave: @escaping @Sendable () -> Bool) async throws -> Void,
                        now: @Sendable () -> Date = { .now }) async -> TileRun.Ending {
    let left = TileSendLeft()
    do {
        guard isCurrent(), try await available() else { return .notSent }
        let preflightEnded = now()
        guard !Task.isCancelled, isCurrent(), try claimDispatch(preflightEnded) == .claimed else { return .notSent }
        try await send {
            guard isCurrent(), inTime() else { return false }
            left.set()
            return true
        }
        return .done
    } catch {
        guard left.value else { return .notSent }
        // Only Home Assistant's own 4xx says it did not run (roadmap "Delivery-unknown").
        if case .refused = widgetSendFailure(error) { return .notSent }
        return .unconfirmed
    }
}

private final class TileSendLeft: @unchecked Sendable {
    private let lock = NSLock()
    private var left = false
    var value: Bool { lock.withLock { left } }
    func set() { lock.withLock { left = true } }
}
