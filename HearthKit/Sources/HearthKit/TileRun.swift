import Foundation
import os

// One tap on a Quick or Favourites tile sends at most one command (QA-41). The pattern is the
// garage's and the lock's (#222): the tap is written down first, the intent returns so the card
// draws it running, and the one call is claimed under the store's lock within the dispatch
// deadline (F-61). A script's call can end before a double tap's second tap arrives, so "is one
// running?" is not enough: every tile is drawn with a single-use token (F-64), and a tap from a
// drawing already used sends nothing. The tile can also be redrawn between the two taps, so a script
// refuses a second start for `tileScriptRepeatAfter`.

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
    /// When each widget and size first drew that a script's run ended: `tileScriptRepeatAfter` counts from there.
    var endDrawn: [String: Date]?
    /// The widgets and sizes that drew this switch waiting ("Turning on…"), and when each first drew the opposite key in that
    /// place: it takes no tap for `widgetDoubleTapWindow` (QA-535).
    var waitDrawn: [String]?
    var newKeyDrawn: [String: Date]?
    /// When the drawing this copy was read for first showed that key; never stored.
    var newKeySince: Date?
    /// Until when the drawing this copy was read for keeps its script resting; never stored.
    var restsUntil: Date?

    private enum CodingKeys: String, CodingKey { case id, opID, turnOn, startedAt, sentAt, ending, endedAt, endDrawn, waitDrawn, newKeyDrawn }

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

/// How soon after its last accepted tap a script may start again: a double tap whose tile was redrawn
/// between the two still runs it once. "Running…" stays up that long. A switch shows its state at once, and
/// takes the next tap after `lightsDoubleTapLimit` (`TileRun.isDoubleTap`), or later where a key took a wait's
/// place (`TileRun.newKeyDrawn`).
public let tileScriptRepeatAfter: TimeInterval = 3
/// How soon after its last run ended a script may start again (QA-270): when Home Assistant answers late, the
/// tile is redrawn under a finger already on its way, and a second run could undo the first (a garage pulse).
/// The widget reads every tile again before it draws the end, so a drawing that first shows it also rests
/// `tileScriptRepeatAfter`, counted once per widget and size: later drawings don't start it again.
public let tileScriptRestAfterEnd: TimeInterval = 1
/// How long after a script's end a drawing may be the first to show it: well past several reads that time out.
let tileScriptEndIsNewsFor: TimeInterval = 120

public enum TileRunPhase: String, Sendable, Equatable {
    case idle, running, notSent, unconfirmed
}

extension TileRun {
    /// What the tile says at `now`, from a record read at `readAt` (nil: just now). A wall clock moved
    /// back past the tap ends it at once.
    public func phase(now: Date, readAt: Date? = nil) -> TileRunPhase {
        let lasting = lastingPhase(now: now, readAt: readAt)
        guard lasting == .notSent || lasting == .unconfirmed else { return lasting }
        return now < ended.addingTimeInterval(tileRunEndingShownFor) ? lasting : .idle
    }

    /// When it ended: as recorded, or at its bound.
    var ended: Date { endedAt ?? startedAt.addingTimeInterval(ending == nil ? tileRunBound : 0) }

    /// `phase`, with an ending that doesn't pass: its time stands still while a notice covers its tile.
    func lastingPhase(now: Date, readAt: Date? = nil) -> TileRunPhase {
        let since = now.timeIntervalSince(endedAt ?? startedAt)
        guard since >= -widgetDispatchSkewTolerance else { return .idle }
        switch ending {
        case .done?: return isScript && (ranRecently(now) || rests(now)) ? .running : .idle
        case .notSent?: return .notSent
        case .unconfirmed?: return .unconfirmed
        case nil:
            // Read after the send deadline and never claimed: it was not sent. An entry drawn ahead comes
            // from a record read while it still could be claimed, and nothing runs when iOS shows it, so
            // that one can't say so.
            if sentAt == nil, (readAt ?? now).timeIntervalSince(startedAt) > widgetDispatchHardCap { return .notSent }
            return since < tileRunBound ? .running : .unconfirmed
        }
    }

    /// Whether `now` is too soon after its tap for its script to start again.
    func startedRecently(_ now: Date) -> Bool {
        let age = now.timeIntervalSince(startedAt)
        return age >= -widgetDispatchSkewTolerance && age < tileScriptRepeatAfter
    }

    /// Whether `now` is too soon after its tap, or after its end, for its script to start again. One iOS
    /// stopped once sent ended at its bound.
    func ranRecently(_ now: Date) -> Bool {
        guard !startedRecently(now) else { return true }
        guard let end = endedAt ?? (ending == nil && sentAt != nil ? startedAt.addingTimeInterval(tileRunBound) : nil) else { return false }
        let age = now.timeIntervalSince(end)
        return age >= -widgetDispatchSkewTolerance && age < tileScriptRestAfterEnd
    }

    /// Whether the drawing this was read for still rests at `now`. One read before the run ended turns to "Not
    /// confirmed" at the bound, by an entry drawn ahead: its key was "Running…" until then, so it rests as well.
    func rests(_ now: Date) -> Bool {
        if isScript, ending == nil {
            let past = now.timeIntervalSince(startedAt) - tileRunBound
            return past >= 0 && past < tileScriptRepeatAfter
        }
        guard let left = restsUntil?.timeIntervalSince(now) else { return false }
        return left > 0 && left <= tileScriptRepeatAfter + widgetDispatchSkewTolerance
    }

    /// Whether a drawing made at `now` may be the first to show that this script's run ended.
    func endIsNews(_ now: Date) -> Bool {
        guard isScript, ending == .done || ending == .unconfirmed, let endedAt else { return false }
        let age = now.timeIntervalSince(endedAt)
        return age >= -widgetDispatchSkewTolerance && age < tileScriptEndIsNewsFor
    }

    /// Whether its first drawings still matter at `now`: one may yet be the first, or still rests.
    func endDrawnCounts(_ now: Date) -> Bool {
        endIsNews(now) || (endDrawn ?? [:]).values.contains { now < $0.addingTimeInterval(tileScriptRepeatAfter) }
    }

    /// Whether a tap at `now` on a switch's own key is the second half of a double tap: when Home Assistant answers at once, the
    /// tile asks for the opposite by then (QA-535). A clock set back never makes it one.
    func isDoubleTap(_ now: Date) -> Bool {
        !isScript && (0..<lightsDoubleTapLimit).contains(now.timeIntervalSince(startedAt))
    }

    /// Whether the drawing made at `now`, for which this was read, is the first with the key that takes a wait's place.
    public func showsNewKey(from now: Date) -> Bool { newKeySince == now }

    /// A switch's wait is over so long that no drawing can be the first to show what came of it.
    func waitIsOld(_ now: Date) -> Bool { now.timeIntervalSince(ended) >= tileScriptEndIsNewsFor }

    /// Whether a new tap at `now` may not start: a call may be in flight, or its script just ran or may have.
    func holds(_ now: Date) -> Bool {
        phase(now: now) == .running || (isScript && ending != .notSent && ranRecently(now))
    }

    /// When the tile next reads differently with nothing new read: each is a timeline entry, so a
    /// run ended with its process never stays "Running…".
    public func redrawDates(after now: Date) -> [Date] {
        let dates: [Date]
        switch ending {
        case .done?:
            let rested = max(startedAt.addingTimeInterval(tileScriptRepeatAfter), (endedAt ?? startedAt).addingTimeInterval(tileScriptRestAfterEnd))
            dates = isScript ? [max(rested, restsUntil ?? rested)] : []
        case .notSent?, .unconfirmed?:
            dates = [(endedAt ?? startedAt).addingTimeInterval(tileRunEndingShownFor)] + (restsUntil.map { [$0] } ?? [])
        case nil:
            let bound = startedAt.addingTimeInterval(tileRunBound)
            dates = [bound, bound.addingTimeInterval(tileRunEndingShownFor)]
                + (isScript ? [bound.addingTimeInterval(tileScriptRepeatAfter)] : [])
        }
        return dates.filter { $0 > now }
    }
}

/// What a drawn tile's tap carries: the run it was drawn after and what it showed.
public struct TileTapToken: Equatable, Sendable {
    let opID: String
    let phase: TileRunPhase
    /// When this key first took a waiting tile's place, on a switch (QA-535); nil: it took none.
    let newSince: Date?

    /// "" for a tile no tap was ever recorded on.
    public var encoded: String { opID.isEmpty ? "" : ([opID, phase.rawValue] + (newSince.map { ["\($0.timeIntervalSinceReferenceDate)"] } ?? [])).joined(separator: "|") }

    init(run: TileRun?, phase: TileRunPhase) {
        opID = run?.opID ?? ""; self.phase = run == nil ? .idle : phase
        newSince = phase == .idle ? run?.newKeySince : nil
    }

    init?(_ encoded: String) {
        if encoded.isEmpty { opID = ""; phase = .idle; newSince = nil; return }
        let parts = encoded.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard (2...3).contains(parts.count), !parts[0].isEmpty, let phase = TileRunPhase(rawValue: parts[1]) else { return nil }
        let since = parts.count == 3 ? TimeInterval(parts[2]) : nil
        guard parts.count == 2 || since != nil else { return nil }
        opID = parts[0]; self.phase = phase; newSince = since.map(Date.init(timeIntervalSinceReferenceDate:))
    }
}

/// What a tap may do.
public enum TileTapDecision: Equatable, Sendable {
    /// Its one command may go.
    case start
    /// "No answer · Check again": read the switch again, send nothing.
    case recheck
    /// Drawn before the last tap or its end (a double tap, a stale card), or a key that only just took a waiting
    /// tile's place: send nothing, redraw.
    case used
}

public func tileTapDecision(shown: String, last: TileRun?, now: Date) -> TileTapDecision {
    guard let token = TileTapToken(shown), token.opID == last?.opID ?? "" else { return .used }
    guard let last else { return .start }
    guard !widgetKeyIsNew(since: token.newSince, tapped: now) else { return .used }
    // "Try again" and "Check again" are no second half: each says what became of the first tap.
    if token.phase == .idle, last.isDoubleTap(now) { return .used }
    guard !last.holds(now) else { return .used }
    let phase = last.phase(now: now)
    // A failed or unanswered switch that then read as asked for is drawn plain: its tap is a new one.
    let settled = token.phase == .idle && (phase == .unconfirmed || phase == .notSent) && !last.isScript
    // "Not confirmed" drawn ahead for a script now known not to have run.
    let known = token.phase == .unconfirmed && phase == .notSent && last.isScript
    // An ending a notice covered is shown for its full time afterwards (`PanelTileCard`): its key still works, once.
    let covered = token.phase != .idle && token.phase == last.lastingPhase(now: now)
    guard token.phase == phase || settled || known || covered else { return .used }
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
    /// What VoiceOver says after the tile's name in place of its reading; nil: the reading.
    public let spoken: String?
    public let token: String
    /// What its tap must ask for: "Try again" repeats the failed tap; nil: the tile's own.
    public let turnOn: Bool?

    static let untouched = TileRunLook(readings: [], spoken: nil, token: "", turnOn: nil)
}

private enum TileRunCopy {
    static let running = ["Running…", "Running"]
    static let turningOn = "Turning on…"
    static let turningOff = "Turning off…"
    static let didntRun = ["Didn't run · Try again", "Didn't run · Retry", "Didn't run"]
    static let notSent = ["Not sent · Try again", "Not sent · Retry", "Not sent"]
    static let notConfirmed = "Not confirmed"
    static let noAnswer = ["No answer · Check again", "No answer · Check", PanelCopy.noAnswer]
    static let isRunning = ", running"
    static let mayHaveRun = " may have run; not confirmed."
}

/// `on`: the switch as just read (nil for a script). Copy: F-64 (scripts), F-65 (switches).
func tileRunLook(_ run: TileRun?, on: Bool?, now: Date, readAt: Date? = nil) -> TileRunLook {
    guard let run else { return .untouched }
    return tileRunLook(run, phase: run.phase(now: now, readAt: readAt), on: on, now: now)
}

/// How `run` ended, however long ago; nil: it didn't fail, or its switch is as asked for.
func tileRunKept(_ run: TileRun?, on: Bool?, now: Date, readAt: Date? = nil) -> PanelKeptMessage? {
    guard let run else { return nil }
    let phase = run.lastingPhase(now: now, readAt: readAt)
    guard phase == .notSent || phase == .unconfirmed else { return nil }
    let look = tileRunLook(run, phase: phase, on: on, now: now)
    return look.readings.isEmpty ? nil : PanelKeptMessage(look: look, ended: run.ended)
}

private func tileRunLook(_ run: TileRun, phase: TileRunPhase, on: Bool?, now: Date) -> TileRunLook {
    var phase = phase
    if phase == .unconfirmed || phase == .notSent, !run.isScript, on == run.turnOn { phase = .idle }
    // A resting key says what it says; its tap is one made while the script ran.
    let token = TileTapToken(run: run, phase: phase != .notSent && run.rests(now) ? .running : phase).encoded
    let readings: [String] = switch phase {
    case .idle: []
    case .running: run.isScript ? TileRunCopy.running : [run.turnOn ? TileRunCopy.turningOn : TileRunCopy.turningOff]
    case .notSent: run.isScript ? TileRunCopy.didntRun : TileRunCopy.notSent
    case .unconfirmed: run.isScript ? [TileRunCopy.notConfirmed] : TileRunCopy.noAnswer
    }
    let spoken: String? = switch phase {
    case .running where run.isScript: TileRunCopy.isRunning
    case .unconfirmed where run.isScript: TileRunCopy.mayHaveRun
    default: nil
    }
    return TileRunLook(readings: readings, spoken: spoken, token: token, turnOn: phase == .notSent ? run.turnOn : nil)
}

/// When a widget showing `runs` must redraw, soonest first.
public func tileRunRedrawDates(_ runs: [String: TileRun], after now: Date) -> [Date] {
    Array(Set(runs.values.flatMap { $0.redrawDates(after: now) })).sorted()
}

/// When each of `runs` that didn't go through ended.
public func tileRunEndings(_ runs: [String: TileRun]) -> [Date] {
    runs.values.filter { $0.ending != .done }.map(\.ended)
}

/// When a widget showing `runs` should next read, at `normal` at the latest.
public func tileRunNextRead(_ runs: [String: TileRun], now: Date, normal: Date) -> Date {
    runs.values.contains { $0.ending == nil && $0.phase(now: now) == .running } ? min(normal, now.addingTimeInterval(tileRunReadBackAfter)) : normal
}

/// What this process could not write down, so its tile still says "Not sent" (or how a sent run ended)
/// rather than nothing. Gone with the process.
public final class TileRunMemory: @unchecked Sendable {
    private let lock = NSLock()
    private var runs: [String: TileRun] = [:]
    public init() {}

    var all: [String: TileRun] { lock.withLock { runs } }
    func keep(_ run: TileRun, for key: String) {
        lock.withLock { if run.startedAt >= runs[key]?.startedAt ?? .distantPast { runs[key] = run } }
    }
    func forget(_ key: String) { lock.withLock { runs[key] = nil } }
}

/// The last tap on each entity, per account, in one App Group record: Quick and Favourites share it, so
/// a script shown on both runs once. Every change is made under the storage's lock, so of two taps only
/// one can claim a drawing.
public struct TileRunStore: Sendable {
    public static let recordName = "tile-runs"
    public static let maximumBytes = 128 * 1024
    static let keepAtMost = 200
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "TileRun")

    private let storage: any CpBrainModeStorage
    private let scope: String
    private let unwritten: TileRunMemory

    public init(storage: any CpBrainModeStorage, scope: String, unwritten: TileRunMemory = TileRunMemory()) {
        self.storage = storage; self.scope = scope; self.unwritten = unwritten
    }

    private func key(_ id: String) -> String { "\(scope)|\(id)" }

    /// This account's runs by entity id.
    public func runs() -> [String: TileRun] {
        var stored: [String: TileRun] = [:]
        do { stored = Self.decode(try storage.read()) } catch {
            Self.logger.error("tile runs not read: \(error.localizedDescription, privacy: .public)")
        }
        let latest = stored.merging(unwritten.all) { Self.latest(stored: $0, unwritten: $1) }
        let mine = latest.filter { $0.key == key($0.value.id) }
        return Dictionary(mine.values.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// The runs of `ids` as a drawing made at `now` shows them: a script whose end it is the first to show rests
    /// `tileScriptRepeatAfter` from then (QA-270). `place`: the widget and size drawn; nil: a snapshot, which
    /// rests too but starts nothing. `on`: each switch as this drawing shows it, for the key that takes a wait's place.
    public func runs(of ids: [String], drawnIn place: String?, showing on: [String: Bool] = [:], at now: Date) -> [String: TileRun] {
        runs().filter { ids.contains($0.key) }.mapValues { run in
            guard run.isScript else { return switchDrawn(run, on: on[run.id], in: place, at: now) }
            guard run.endIsNews(now) || place.flatMap({ run.endDrawn?[$0] }) != nil else { return run }
            var drawn = run
            drawn.restsUntil = firstDrawn(run, in: place, at: now).addingTimeInterval(tileScriptRepeatAfter)
            return drawn
        }
    }

    /// A switch's `run` as `place` draws it: its wait is noted, and so is the first drawing where the opposite key stands there
    /// instead. Refused or unanswered, its key asks for the same again or only reads, and nothing is held.
    private func switchDrawn(_ run: TileRun, on: Bool?, in place: String?, at now: Date) -> TileRun {
        guard let place else { return run }
        let waited = run.waitDrawn?.contains(place) == true
        if run.phase(now: now) == .running {
            if !waited { note(run, at: now) { $0.waitDrawn = ($0.waitDrawn ?? []) + [place] } }
            return run
        }
        guard waited, on == run.turnOn, !run.waitIsOld(now) else { return run }
        var drawn = run
        drawn.newKeySince = run.newKeyDrawn?[place] ?? now
        if run.newKeyDrawn?[place] == nil {
            note(run, at: now) { $0.newKeyDrawn = ($0.newKeyDrawn ?? [:]).merging([place: now]) { first, _ in first } }
        }
        return drawn
    }

    /// When `place` first drew the end of `run`: now, if it hasn't yet or that can't be recorded.
    private func firstDrawn(_ run: TileRun, in place: String?, at now: Date) -> Date {
        guard let place else { return now }
        if let first = run.endDrawn?[place] { return first }
        note(run, at: now) { $0.endDrawn = ($0.endDrawn ?? [:]).merging([place: now]) { first, _ in first } }
        return now
    }

    /// Writes what a drawing of `run` showed, unless another tap came since.
    private func note(_ run: TileRun, at now: Date, _ edit: (inout TileRun) -> Void) {
        do {
            try change(run.id, now: now) { last in
                guard var last, last.opID == run.opID else { return nil }
                edit(&last)
                return last
            }
        } catch {
            Self.logger.error("tile run's first drawing not recorded: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// An unwritten tap counts only if the stored run would have let it start: else it was a double tap.
    private static func latest(stored: TileRun, unwritten: TileRun) -> TileRun {
        if unwritten.opID == stored.opID { return unwritten }
        return unwritten.startedAt >= stored.startedAt && !stored.holds(unwritten.startedAt) ? unwritten : stored
    }

    /// Decides the tap, and records it as the tile's run when it may send. One that can't be recorded
    /// sends nothing, throws, and is drawn "Not sent".
    public func tap(id: String, turnOn: Bool, shown: String, opID: String = UUID().uuidString,
                    now: Date) throws -> (decision: TileTapDecision, run: TileRun?) {
        var decision = TileTapDecision.used
        var started: TileRun?
        do {
            try change(id, now: now) { last in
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
        } catch {
            // "Check again" on a switch only reads: failing to record it is no failed send. The storage may
            // have failed before deciding, so the drawing says which key was tapped. A tile drawn as running
            // starts nothing either, and its run did leave: "Didn't run" would be untrue (QA-270).
            let phase = TileTapToken(shown)?.phase
            let checks = phase == .unconfirmed && !id.hasPrefix("script.")
            if !checks && phase != .running {
                unwritten.keep(TileRun(id: id, opID: opID, turnOn: turnOn, startedAt: now, ending: .notSent, endedAt: now),
                               for: key(id))
            }
            throw error
        }
        return (decision, started)
    }

    /// The run's one permission to send (F-61), given once: never for a run that ended, was
    /// replaced, already claimed it, or is past its deadline.
    public func claimDispatch(_ run: TileRun, preflightEnded: Date, monotonicAge: TimeInterval,
                              now: Date) throws -> WidgetDispatchClaim {
        var claim = WidgetDispatchClaim.notCurrent
        try change(run.id, now: now) { last in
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
        do {
            try change(run.id, now: now) { last in
                guard var last, last.opID == run.opID else { return nil }
                last.ending = ending
                last.endedAt = now
                return last
            }
        } catch {
            var ended = run
            ended.ending = ending
            ended.endedAt = now
            unwritten.keep(ended, for: key(run.id))
            throw error
        }
    }

    private func change(_ id: String, now: Date, _ body: (TileRun?) -> TileRun?) throws {
        var wrote = false
        try storage.update { data in
            let all = Self.decode(data), key = key(id), kept = unwritten.all[key]
            let last = all[key].map { stored in kept.map { Self.latest(stored: stored, unwritten: $0) } ?? stored } ?? kept
            guard let next = body(last) else { return nil }
            wrote = true
            let merged = all.merging([key: next]) { _, new in new }.mapValues { run in
                var kept = run
                if !run.endDrawnCounts(now) { kept.endDrawn = nil }
                if run.waitIsOld(now) { kept.waitDrawn = nil; kept.newKeyDrawn = nil }
                return kept
            }
            let newest = merged.sorted { $0.value.startedAt > $1.value.startedAt }.prefix(Self.keepAtMost)
            return try JSONEncoder().encode(Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) }))
        }
        if wrote { unwritten.forget(key(id)) }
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
        // Only Home Assistant's own 4xx says it did not run (roadmap "Delivery-unknown"), and never a 401:
        // a script can have started before it (QA-354).
        if case .refused = widgetSendFailure(error), !haAnswered401(error) { return .notSent }
        return .unconfirmed
    }
}

final class TileSendLeft: @unchecked Sendable {
    private let lock = NSLock()
    private var left = false
    var value: Bool { lock.withLock { left } }
    func set() { lock.withLock { left = true } }
}
