import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

// F-96: what the ChargePoint widget's next draw needs to say why it was drawn, and whether it
// closed a confirm step: the reload hints still waiting for their draws (`CpWidgetReloadHint`, one
// left beside every reload the phone asks for), the reload its last timeline asked for, and the last
// run it closed. Kept in one
// small file in the App Group under its own `flock`, read and written in one locked step, so the
// app (which leaves hints) and the widget extension (which draws) never race a read-modify-write.

/// How many reload hints wait for their draws, and how long one waits: a draw drains every hint
/// dated at or before it, so the lifetime only covers a delayed draw (the old hint freshness) and a
/// leftover can't linger into a later draw (#272 reviews).
public let CP_RELOAD_HINTS_KEPT = 8
public let CP_RELOAD_HINT_LIFETIME: TimeInterval = CpPhoneDiagnosticWords.hintFreshness

/// WidgetKit merges reload requests into one draw, so a draw is named for its most specific hint:
/// the phone's own wait, then the intent's return, then an intent's ask, then the plug refresh's
/// reloads (foreground, background refresh, the app).
private let cpReloadHintPrecedence: [CpWidgetReloadHint.Reason] =
    [.ownWait, .intentReturn, .intent, .foreground, .backgroundRefresh, .app]

/// The rank of a hint's reason (lower names the draw); an unknown reason ranks last.
private func cpReloadHintRank(_ reason: String) -> Int {
    cpReloadHintPrecedence.firstIndex { $0.rawValue == reason } ?? cpReloadHintPrecedence.count
}

/// The draw memory.
public struct CpWidgetDrawMemory: Codable, Equatable, Sendable {
    /// The reloads the phone asked for that no draw has spent yet, oldest first: two reloads leave
    /// two hints for two draws, and a later one never overwrites an earlier one's.
    public var hints: [CpWidgetReloadHint]
    public var scheduledNext: Date?
    /// The tap (whole milliseconds, `confirmRunKey`) of the last confirm run a draw closed: a run's
    /// step is closed once.
    public var closedRun: Int64?

    public init(hints: [CpWidgetReloadHint] = [], scheduledNext: Date? = nil, closedRun: Int64? = nil) {
        self.hints = hints; self.scheduledNext = scheduledNext; self.closedRun = closedRun
    }
}

/// What a draw was: its reason (`CpPhoneDiagnosticWords.reloadReason`), and whether it closed the
/// confirm run it was asked about.
public struct CpWidgetDraw: Equatable, Sendable {
    public let reason: String
    public let closes: Bool

    public init(reason: String, closes: Bool) { self.reason = reason; self.closes = closes }
}

/// `memory` with `hint` queued after the others: expired ones dropped (older than its lifetime
/// before this one), and at most `CP_RELOAD_HINTS_KEPT`, the oldest dropped first.
public func cpWidgetLeave(_ memory: CpWidgetDrawMemory, _ hint: CpWidgetReloadHint) -> CpWidgetDrawMemory {
    var next = memory
    next.hints = (memory.hints.filter { $0.at >= hint.at.addingTimeInterval(-CP_RELOAD_HINT_LIFETIME) } + [hint])
        .sorted { $0.at < $1.at }.suffix(CP_RELOAD_HINTS_KEPT).map { $0 }
    return next
}

/// The draw at `now`: hints past their lifetime are dropped; every hint dated at or before the draw
/// is spent (WidgetKit merged their reloads into it), and the most specific names it. One dated
/// after it waits for its own draw. With none, `push` only for a draw well before the timeline's own
/// reload, else `timeline` (never `push` for nothing known).
/// `closing`: the tap of the run whose step this draw no longer shows loading; it closes the run
/// once, compared in whole milliseconds.
public func cpWidgetDraw(_ memory: CpWidgetDrawMemory, now: Date, nextReload: Date,
                         closing run: Date?) -> (memory: CpWidgetDrawMemory, draw: CpWidgetDraw) {
    var next = memory
    let live = memory.hints.filter { $0.at >= now.addingTimeInterval(-CP_RELOAD_HINT_LIFETIME) }
    let spent = live.filter { $0.at <= now }
    next.hints = live.filter { $0.at > now }
    // The spent hints name their draw (they were left for it), within their lifetime.
    let reason = spent.min { cpReloadHintRank($0.reason) < cpReloadHintRank($1.reason) }?.reason
        ?? CpPhoneDiagnosticWords.reloadReason(hint: nil, scheduledNext: memory.scheduledNext, now: now)
    next.scheduledNext = nextReload
    var closes = false
    if let run {
        let key = CpPhoneDiagnosticWords.confirmRunKey(run)
        if key != memory.closedRun {
            closes = true
            next.closedRun = key
        }
    }
    return (next, CpWidgetDraw(reason: reason, closes: closes))
}

/// The draw memory's file, under its own lock.
public struct CpWidgetDrawStore: Sendable {
    public let directory: URL
    private static let name = "cp-widget-draw"

    public init(directory: URL) { self.directory = directory }

    private var file: URL { directory.appendingPathComponent(Self.name + ".json") }
    private var lockFile: URL { directory.appendingPathComponent(Self.name + ".lock") }

    /// Leaves `hint` in the queue for the draw it asks for. False when it could not be kept.
    @discardableResult
    public func leave(_ hint: CpWidgetReloadHint) -> Bool {
        locked { memory in
            memory = cpWidgetLeave(memory, hint)
            return true
        } ?? false
    }

    /// The draw at `now` (`cpWidgetDraw`), its memory updated in the same locked step. With no
    /// memory to keep, the draw still has its reason: `timeline`.
    public func draw(now: Date, nextReload: Date, closing run: Date?) -> CpWidgetDraw {
        locked { memory -> CpWidgetDraw in
            let result = cpWidgetDraw(memory, now: now, nextReload: nextReload, closing: run)
            memory = result.memory
            return result.draw
        } ?? CpWidgetDraw(reason: "timeline", closes: run != nil)
    }

    /// Runs `body` on the memory under the lock, and writes it back; nil when the lock or the file
    /// can't be had (a trace never fails its caller).
    private func locked<T>(_ body: (inout CpWidgetDrawMemory) -> T) -> T? {
        do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) } catch { return nil }
        let descriptor = open(lockFile.path, O_CREAT | O_RDWR, 0o644)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        while flock(descriptor, LOCK_EX) != 0 {
            guard errno == EINTR else { return nil }
        }
        defer { _ = flock(descriptor, LOCK_UN) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        var memory = (try? Data(contentsOf: file)).flatMap { try? decoder.decode(CpWidgetDrawMemory.self, from: $0) }
            ?? CpWidgetDrawMemory()
        let value = body(&memory)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(memory), (try? data.write(to: file, options: .atomic)) != nil else { return nil }
        return value
    }
}
