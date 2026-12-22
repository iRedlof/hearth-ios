import Foundation
import HearthCore

/// An outage an account has not been told of yet (`outage.json` in its folder, QA-127): written for
/// every account before the brain's new heartbeat, so a crash right after a start loses none, and
/// removed once the owner's alert was accepted by Apple or none is needed.
struct AccountOutage: Codable, Sendable, Equatable {
    static let fileName = "outage.json"
    static let currentVersion = 1
    /// An alert not accepted within this long is given up: a day later it says nothing useful.
    static let lifetime: TimeInterval = 86_400
    /// The wait after each send not accepted (the last one repeats).
    static let retryAfter: [TimeInterval] = [300, 900, 3600]

    /// What the account had at stake as the brain went off, from what was saved then.
    enum Stake: String, Codable, Sendable {
        case inLine, held, charging
        /// A run whose state was not known, or with nothing to lose (finished, overstayed, a fault).
        case run
        case nothing
    }

    /// The last outage: when it began and ended (the start that found it), and how the brain stopped.
    let since: Date
    let until: Date
    let stop: String
    let stake: Stake
    /// All the time off the owner has not been told of (an earlier outage may still be untold).
    let untoldMs: Int

    var down: BrainDowntime { BrainDowntime(ms: BrainDowntime.ms(from: since, to: until), stop: stop) }

    /// The owner's alert, in the approved words (coordinator, 2026-12-22); nil: nothing to tell.
    var alert: CpAlertContent? {
        let offline = "Hearth was offline \(BrainDowntime.words(untoldMs))"
        let body: String
        switch stake {
        case .inLine: body = offline + "; your place in line may be gone"
        case .held: body = offline + "; your charger may no longer be held"
        case .charging: body = offline + "; check your car's charging"
        case .run: body = offline
        case .nothing: return nil
        }
        return CpAlertContent(title: "Hearth is back", body: body, id: "hearth.offline")
    }

    func lapsed(at now: Date) -> Bool { now.timeIntervalSince(until) >= Self.lifetime }

    /// This outage after `earlier`, still untold: one alert for both. The same outage measured again
    /// (a crash before the new heartbeat) takes its place, never counted twice.
    func following(_ earlier: AccountOutage?) -> AccountOutage {
        guard let earlier, !earlier.lapsed(at: until) else { return self }
        let before = earlier.untoldMs - (earlier.since == since ? earlier.down.ms : 0)
        let vague = stake == .nothing || stake == .run
        return AccountOutage(since: since, until: until, stop: stop,
                             stake: vague && earlier.stake != .nothing ? earlier.stake : stake, untoldMs: untoldMs + before)
    }

    init(since: Date, until: Date, stop: String, stake: Stake, untoldMs: Int? = nil) {
        self.since = since
        self.until = until
        self.stop = stop
        self.stake = stake
        self.untoldMs = untoldMs ?? BrainDowntime.ms(from: since, to: until)
    }

    private enum CodingKeys: String, CodingKey { case version, since, until, stop, stake, untoldMs }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try KeptFileVersion.check(c.decode(Int.self, forKey: .version), current: Self.currentVersion)
        since = try c.decode(Date.self, forKey: .since)
        until = try c.decode(Date.self, forKey: .until)
        stop = try c.decode(String.self, forKey: .stop)
        stake = try c.decode(Stake.self, forKey: .stake)
        untoldMs = try c.decode(Int.self, forKey: .untoldMs)
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.currentVersion, forKey: .version)
        try c.encode(since, forKey: .since)
        try c.encode(until, forKey: .until)
        try c.encode(stop, forKey: .stop)
        try c.encode(stake, forKey: .stake)
        try c.encode(untoldMs, forKey: .untoldMs)
    }
}

extension AccountOutage.Stake {
    /// ChargePoint's waitlist state, as a run or a `state` line keeps it. `hasRun`: a run was going, so
    /// an unknown state is still worth "Hearth is back".
    init(phase: String?, hasRun: Bool) {
        switch phase {
        case "WAITING", "PENDING", "PASS": self = .inLine
        case "ACCEPT_PENDING", "PENDING_PLUG_IN", "DIB_PENDING_PLUG_IN": self = .held
        case "CHARGING": self = .charging
        default: self = hasRun ? .run : .nothing
        }
    }
}

/// One account's outage file, and what its other files say it had at stake. Nothing here needs the
/// account to have booted: the first account to boot saves every account's outage.
struct OutageKeeper: Sendable {
    let file: URL
    let run: URL
    let journal: EventJournal
    let directorySync: OwnerOnlyFile.DirectorySync

    /// Saves the outage `since`...`until`. Throws when it is not on disk.
    func keep(since: Date, until: Date, stop: String) async throws {
        try save(await outage(since: since, until: until, stop: stop))
    }

    func outage(since: Date, until: Date, stop: String) async -> AccountOutage {
        AccountOutage(since: since, until: until, stop: stop, stake: await stake(at: since)).following(load())
    }

    func save(_ outage: AccountOutage) throws {
        do {
            _ = try OwnerOnlyFile.write(try JSONEncoder().encode(outage), to: file, directorySync: directorySync)
        } catch BrainFileError.notFlushed {
            // On disk; only the flush after it failed.
        }
    }

    /// `try?`: a damaged file only means an earlier outage goes untold; the next one replaces it.
    func load() -> AccountOutage? {
        (try? OwnerOnlyFile.read(file)).flatMap { $0 }.flatMap { try? JSONDecoder().decode(AccountOutage.self, from: $0) }
    }

    func clear() throws {
        do {
            _ = try OwnerOnlyFile.remove(file, directorySync: directorySync)
        } catch BrainFileError.notFlushed {
            // Gone; only the flush after it failed.
        }
    }

    /// The run's own state, else (no run) the last `state` line before the brain went off.
    private func stake(at time: Date) async -> AccountOutage.Stake {
        if let record = RuntimeFiles.loadKept(RunRecord.self, from: run, what: "a run file").value {
            return .init(phase: record.track.phase, hasRun: true)
        }
        guard let last = await lastState(before: time) else { return .nothing }
        // A live session whose waitlist entry is gone is charging all the same.
        if last.charging == true, last.to == "NOT_QUEUED" { return .charging }
        return .init(phase: last.to, hasRun: false)
    }

    private func lastState(before time: Date) async -> JournalEntry? {
        var day = time
        for _ in 0..<JournalPolicy.retentionDays {
            if let last = await journal.entries(onDayOf: day).last(where: { $0.kind == .state }) { return last }
            day -= 86_400
        }
        return nil
    }
}
