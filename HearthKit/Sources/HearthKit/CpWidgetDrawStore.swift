import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

// F-96: what the ChargePoint widget's next draw needs to say why it was drawn, and whether it
// closed a confirm step: the last reload hint (`CpWidgetReloadHint`, left beside every reload the
// phone asks for), the reload its last timeline asked for, and the last run it closed. Kept in one
// small file in the App Group under its own `flock`, read and written in one locked step, so the
// app (which leaves hints) and the widget extension (which draws) never race a read-modify-write.

/// The draw memory.
public struct CpWidgetDrawMemory: Codable, Equatable, Sendable {
    public var hint: CpWidgetReloadHint?
    public var scheduledNext: Date?
    /// The tap of the last confirm run a draw closed: a run's step is closed once.
    public var closedRun: Date?

    public init(hint: CpWidgetReloadHint? = nil, scheduledNext: Date? = nil, closedRun: Date? = nil) {
        self.hint = hint; self.scheduledNext = scheduledNext; self.closedRun = closedRun
    }
}

/// What a draw was: its reason (`CpPhoneDiagnosticWords.reloadReason`), and whether it closed the
/// confirm run it was asked about.
public struct CpWidgetDraw: Equatable, Sendable {
    public let reason: String
    public let closes: Bool

    public init(reason: String, closes: Bool) { self.reason = reason; self.closes = closes }
}

/// The draw at `now`: a fresh hint names it and is spent; a hint dated after the draw is neither
/// used nor spent (it is for the draw it asks for); a stale one is dropped. With none, `push` only
/// for a draw well before the timeline's own reload, else `timeline` (never `push` for nothing
/// known). `closing`: the tap of the run whose step this draw no longer shows loading; it closes
/// the run once.
public func cpWidgetDraw(_ memory: CpWidgetDrawMemory, now: Date, nextReload: Date,
                         closing run: Date?) -> (memory: CpWidgetDrawMemory, draw: CpWidgetDraw) {
    var next = memory
    var usable: CpWidgetReloadHint?
    if let hint = memory.hint {
        if hint.at > now.addingTimeInterval(1) {
            usable = nil                     // dated after the draw: kept for its own draw
        } else {
            usable = hint
            next.hint = nil                  // spent, fresh or stale
        }
    }
    let reason = CpPhoneDiagnosticWords.reloadReason(hint: usable, scheduledNext: memory.scheduledNext, now: now)
    next.scheduledNext = nextReload
    var closes = false
    if let run, run != memory.closedRun {
        closes = true
        next.closedRun = run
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

    /// Leaves `hint` for the next draw (the last one left wins). False when it could not be kept.
    @discardableResult
    public func leave(_ hint: CpWidgetReloadHint) -> Bool {
        locked { memory in
            memory.hint = hint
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
