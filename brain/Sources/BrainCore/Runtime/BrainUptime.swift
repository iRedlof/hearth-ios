import Foundation

/// When the brain was last known to run, as `uptime.json` keeps it.
struct BrainLastUp: Codable, Sendable, Equatable {
    static let currentVersion = 1

    let at: Date
    /// It stopped when asked to (the Supervisor's SIGTERM); false: it was running, and was cut off.
    let clean: Bool

    init(at: Date, clean: Bool) {
        self.at = at
        self.clean = clean
    }

    private enum CodingKeys: String, CodingKey { case version, at, clean }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try KeptFileVersion.check(c.decode(Int.self, forKey: .version), current: Self.currentVersion)
        at = try c.decode(Date.self, forKey: .at)
        clean = try c.decode(Bool.self, forKey: .clean)
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.currentVersion, forKey: .version)
        try c.encode(at, forKey: .at)
        try c.encode(clean, forKey: .clean)
    }
}

/// The brain's own heartbeat (QA-127: it was off for 9 h 34 min and nothing said so): the time is
/// written once a minute while it runs, and once more, marked clean, when it stops as asked. The
/// next start reads it before the first beat, so an outage is known to the minute.
actor BrainUptime {
    static let fileName = "uptime.json"
    static let beatEvery: TimeInterval = 60

    /// The last beat of the process before this one; nil on a first start (or a file not readable).
    nonisolated let previous: BrainLastUp?
    private let file: URL
    private let clock: any BrainClock
    private let log: BrainLog
    private let directorySync: OwnerOnlyFile.DirectorySync
    /// No stop is written for a process that never beat (its clock was never known to be right).
    private var beaten = false
    private var failureLogged = false

    init(directory: URL, clock: any BrainClock, log: BrainLog,
         directorySync: @escaping OwnerOnlyFile.DirectorySync = OwnerOnlyFile.systemDirectorySync) {
        file = directory.appendingPathComponent(Self.fileName)
        self.clock = clock
        self.log = log
        self.directorySync = directorySync
        // `try?`: a damaged file only means the outage before this start is not known.
        previous = (try? OwnerOnlyFile.read(file)).flatMap { $0 }
            .flatMap { try? JSONDecoder().decode(BrainLastUp.self, from: $0) }
    }

    /// One beat a minute until cancelled, from the first one on: an account's boot makes that
    /// (`AccountRuntime.noteDowntime`), once the clock is known to be right.
    func run() async {
        while !Task.isCancelled {
            // Throws only on cancellation.
            do { try await clock.sleep(until: clock.now() + Self.beatEvery) } catch { return }
            if beaten { await beat() }
        }
    }

    func beat() async {
        beaten = true
        await write(BrainLastUp(at: clock.now(), clean: false))
    }

    /// The brain stops as asked.
    func stop() async {
        guard beaten else { return }
        await write(BrainLastUp(at: clock.now(), clean: true))
    }

    private func write(_ up: BrainLastUp) async {
        do {
            _ = try OwnerOnlyFile.write(try JSONEncoder().encode(up), to: file, directorySync: directorySync)
            failureLogged = false
        } catch {
            guard !failureLogged else { return }
            failureLogged = true
            await log.error("\(Self.fileName) could not be saved; an outage now would not be measured: \(error)")
        }
    }
}

/// How long the brain was off before this start.
struct BrainDowntime: Sendable, Equatable {
    static let clean = "clean"
    static let unclean = "unclean"

    let ms: Int
    let stop: String

    /// Nil when there is nothing to measure from, or the clock has gone back since.
    init?(since last: BrainLastUp?, at now: Date) {
        guard let last, last.at <= now else { return nil }
        ms = Int((now.timeIntervalSince(last.at) * 1000).rounded())
        stop = last.clean ? Self.clean : Self.unclean
    }

    /// "Back after 9 h 34 min off (unclean stop)".
    var note: String { "Back after \(Self.words(ms)) off (\(stop) stop)" }

    /// Longer than a day may have (`DailyHealthBudget.brainDownMinPerDay`): an outage, not a restart.
    var isOutage: Bool { ms > DailyHealthBudget.brainDownMinPerDay * 60_000 }

    /// "42 s", "3 min", "9 h 34 min", "2 h": rounded down.
    static func words(_ ms: Int) -> String {
        let seconds = ms / 1000
        if seconds < 60 { return "\(seconds) s" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }
}
