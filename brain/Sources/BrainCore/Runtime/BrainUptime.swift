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
/// next start reads it, and the last ChargePoint call in every account's journal: the newer one is when
/// the brain last ran, so heartbeats that could not be written (or an older brain in between, which writes none)
/// are no outage. Every account's outage is saved before the first new beat.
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
    /// The accounts there were before this start, and the last call in each one's journal then.
    private var accounts: [OutageKeeper] = []
    private var lastLines: [Date] = []
    private var beginning: Task<BrainOff?, Never>?
    private var failureLogged = false
    /// Test seam: awaited just before the time off is measured.
    private var measuring: (@Sendable () async -> Void)?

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

    /// An account from before this start, before anything runs.
    func watch(_ account: OutageKeeper) async {
        accounts.append(account)
        if let last = await lastCall(account.journal) { lastLines.append(last) }
    }

    /// The last ChargePoint call after the last beat. Only a call counts as a sign of life: none leaves
    /// before `begin`, while a start that was cut off before it may have written other lines (a phone's
    /// request, its own boot), which must not shorten the outage (#310's second review). Nor does a public
    /// map call: a location search needs no clock and no sign-in, so such a start may have made one (QA-203).
    private func lastCall(_ journal: EventJournal) async -> Date? {
        guard let previous else { return nil }
        var before: String?
        while true {
            let page = await journal.newest(before: before, limit: JournalPolicy.viewLimit.upperBound)
            for line in page {
                if line.t <= previous.at { return nil }
                if line.kind == .cpCall, line.call != CpCallKind.publicMap { return line.t }
            }
            guard let last = page.last, last.id != before else { return nil }
            before = last.id
        }
    }

    /// The first account to boot, with the clock right: measures the time off, saves an outage for
    /// every account, then beats. Every other account waits for that and gets the same answer.
    func begin(at now: Date) async -> BrainOff? {
        if let beginning { return await beginning.value }
        let task = Task { await self.measure(at: now) }
        beginning = task
        return await task.value
    }

    func beforeMeasuring(_ hook: @escaping @Sendable () async -> Void) { measuring = hook }

    private func measure(at now: Date) async -> BrainOff? {
        await measuring?()
        let off = BrainOff(heartbeat: previous, lastLines: lastLines, at: now)
        if let off, off.down.isOutage {
            for account in accounts {
                do {
                    try await account.keep(since: off.since, until: off.until, stop: off.down.stop)
                } catch {
                    await log.error("\(AccountOutage.fileName) could not be saved; a crash now would lose the outage: \(error)")
                }
            }
        }
        await beat()
        return off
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

/// When the brain was off before this start.
struct BrainOff: Sendable, Equatable {
    let since: Date
    let until: Date
    let down: BrainDowntime

    /// From the newer of the heartbeat and the journals' last calls (`lastLines`), none of them later
    /// than `now` (the clock went back). Nil without a heartbeat: a line only ever shortens the time
    /// off, since a restored backup has the journals and no heartbeat.
    init?(heartbeat: BrainLastUp?, lastLines: [Date], at now: Date) {
        guard let beat = heartbeat, beat.at <= now else { return nil }
        let since = max(beat.at, lastLines.filter { $0 <= now }.max() ?? beat.at)
        self.since = since
        until = now
        // Lines well after the last beat: heartbeats were not written, so how it stopped is not known.
        let known = since.timeIntervalSince(beat.at) <= 2 * BrainUptime.beatEvery
        let stop = !known ? BrainDowntime.unknown : beat.clean ? BrainDowntime.clean : BrainDowntime.unclean
        down = BrainDowntime(ms: BrainDowntime.ms(from: since, to: now), stop: stop)
    }
}

/// How long the brain was off, and how it stopped.
struct BrainDowntime: Sendable, Equatable {
    static let clean = "clean"
    static let unclean = "unclean"
    static let unknown = "unknown"

    let ms: Int
    let stop: String

    static func ms(from start: Date, to end: Date) -> Int { Int((end.timeIntervalSince(start) * 1000).rounded()) }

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
