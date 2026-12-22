import Foundation
import HearthCore

/// An outage an account has not been told of yet (`outage.json` in its folder, QA-127): written for
/// every account before the brain's new heartbeat, so a crash right after a start loses none, and
/// removed once the owner's alert was accepted by Apple or none is needed.
struct AccountOutage: Codable, Sendable, Equatable {
    static let fileName = "outage.json"
    /// A `downtime` line's outcome when the alert was not sent after all.
    static let cancelled = "alertCancelled"
    static let currentVersion = 1
    /// An alert not accepted within this long is given up: old outage news helps nobody.
    static let lifetime: TimeInterval = 2 * 3600
    /// The wait after each send not accepted (the last one repeats).
    static let retryAfter: [TimeInterval] = [300, 900, 3600]
    /// A run that reads the place as gone says so itself after a second reading, soon: this alert waits for
    /// that one at most `ownAlertWithin`, looking again every `ownAlertCheck`, and `ownAlertAnswer` for
    /// Apple's answer to it.
    static let ownAlertWithin: TimeInterval = 300, ownAlertCheck: TimeInterval = 60, ownAlertAnswer: TimeInterval = 120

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
    /// When the run going then had started; nil: no run.
    let runStartedAt: Date?
    /// The plug-in deadline of a hold nothing was sent for: until then an empty line may be a car plugged in
    /// whose session ChargePoint doesn't show yet, as a run takes it (`cpTrackOut`). Nil: no such hold.
    let heldUntil: Date?

    var down: BrainDowntime { BrainDowntime(ms: BrainDowntime.ms(from: since, to: until), stop: stop) }

    /// What to do about the owner's alert at `now`, asked at every send (#310's second review): what was at
    /// stake may be gone only while no reading since says otherwise. `lines`: ChargePoint's states and the
    /// Leaves sent since the outage, oldest first. `run`: the run going now.
    func telling(since lines: [JournalEntry], run: RunRecord?, now: Date) -> Telling {
        if stake == .nothing { return .nothing }
        if let run, run.startedAt != runStartedAt { return .cancel("a new run has started") }
        if lines.leftAt != nil { return .cancel("the owner left the line") }
        let readings = lines.filter { $0.kind == .state }
        // Before the run's end is looked at: the reading that shows the loss is what ends the run.
        if let last = readings.last, lostWhileOff(readings) {
            return wait(since: last.t, gone: last.to == "NOT_QUEUED", run: run, now: now).map(Telling.wait) ?? .tell(alert(claim: true))
        }
        if run?.startedAt != runStartedAt { return .cancel("the run has ended") }
        guard let read = readings.last else { return .tell(alert(claim: true)) }
        // A live session whose waitlist entry is gone is charging all the same.
        if read.charging == true, read.to == "NOT_QUEUED" { return .tell(alert(claim: false)) }
        switch read.to {
        case "NOT_QUEUED": return .cancel(stake == .charging ? "the charge has ended" : "no longer in line")
        case "PENDING_PLUG_OUT", "OVER_STAYED": return .cancel("the charge has ended")
        default: return .tell(alert(claim: false))
        }
    }

    /// When to look again at a loss that is not certain yet, or that the run is about to tell (#328's review).
    private func wait(since read: Date, gone: Bool, run: RunRecord?, now: Date) -> Date? {
        guard gone else { return nil }
        if let heldUntil, now < heldUntil, heldUntil < until + Self.lifetime { return heldUntil }
        guard let run, run.run.armed || run.track.phase == "ACCEPT_PENDING",
              now < max(read, heldUntil ?? read) + Self.ownAlertWithin else { return nil }
        return now + Self.ownAlertCheck
    }

    /// The first reading after the outage already shows the place (or the hold) gone, and none since shows
    /// it back: lost while the brain was off. Gone only at a later reading, the owner left (QA-203).
    private func lostWhileOff(_ readings: [JournalEntry]) -> Bool {
        guard let last = readings.last, readings.allSatisfy({ $0.charging != true }) else { return false }
        let out = readings.allSatisfy { $0.to == "NOT_QUEUED" }
        switch stake {
        case .inLine: return out
        // Back in line is a hold lost too; out of line after that is a leave.
        case .held: return out || last.to != "NOT_QUEUED" && readings.allSatisfy {
            $0.to == "NOT_QUEUED" || Stake(phase: $0.to, hasRun: false) == .inLine
        }
        case .charging, .run, .nothing: return false
        }
    }

    enum Telling: Equatable {
        case tell(CpAlertContent)
        /// Not yet: ask again then.
        case wait(Date)
        /// Something was at stake, and the news is old: why.
        case cancel(String)
        case nothing
    }

    /// The approved words (coordinator, 2026-12-22); without `claim`, only how long it was.
    private func alert(claim: Bool) -> CpAlertContent {
        let offline = "Hearth was offline \(BrainDowntime.words(down.ms))"
        let body: String
        switch claim ? stake : .run {
        case .inLine: body = offline + "; your place in line may be gone"
        case .held: body = offline + "; your charger may no longer be held"
        case .charging: body = offline + "; check your car's charging"
        case .run, .nothing: body = offline
        }
        return CpAlertContent(title: "Hearth is back", body: body, id: "hearth.offline")
    }

    func lapsed(at now: Date) -> Bool { now.timeIntervalSince(until) >= Self.lifetime }

    init(since: Date, until: Date, stop: String, stake: Stake, runStartedAt: Date? = nil,
         heldUntil: Date? = nil) {
        self.since = since
        self.until = until
        self.stop = stop
        self.stake = stake
        self.runStartedAt = runStartedAt
        self.heldUntil = heldUntil
    }

    private enum CodingKeys: String, CodingKey { case version, since, until, stop, stake, runStartedAt, heldUntil }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try KeptFileVersion.check(c.decode(Int.self, forKey: .version), current: Self.currentVersion)
        since = try c.decode(Date.self, forKey: .since)
        until = try c.decode(Date.self, forKey: .until)
        stop = try c.decode(String.self, forKey: .stop)
        stake = try c.decode(Stake.self, forKey: .stake)
        runStartedAt = try c.decodeIfPresent(Date.self, forKey: .runStartedAt)
        heldUntil = try c.decodeIfPresent(Date.self, forKey: .heldUntil)
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.currentVersion, forKey: .version)
        try c.encode(since, forKey: .since)
        try c.encode(until, forKey: .until)
        try c.encode(stop, forKey: .stop)
        try c.encode(stake, forKey: .stake)
        try c.encodeIfPresent(runStartedAt, forKey: .runStartedAt)
        try c.encodeIfPresent(heldUntil, forKey: .heldUntil)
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
        let (last, left) = await lastState(before: since)
        // The run's own state, else (no run) the last `state` line before the brain went off. Nothing is at
        // stake once a Leave was sent (#328's review): by the run's track, or by the journal alone when the
        // Leave ended the run and the brain went off before it read the line again.
        if let record = RuntimeFiles.loadKept(RunRecord.self, from: run, what: "a run file").value {
            let track = record.track
            // A Leave from before this run is the last one's.
            let gone = left.map { $0 >= record.startedAt } == true || track.lastAct == CP_ACT_LEAVE
            let held = CP_HELD.contains(track.phase) && track.lastAct.isEmpty ? track.phaseUntil : nil
            return AccountOutage(since: since, until: until, stop: stop,
                                 stake: gone ? .nothing : .init(phase: track.phase, hasRun: true),
                                 runStartedAt: record.startedAt, heldUntil: held.map(AccountRuntime.date(ms:)))
        }
        var stake = AccountOutage.Stake.nothing
        if let last, left == nil {
            // A live session whose waitlist entry is gone is charging all the same.
            stake = last.charging == true && last.to == "NOT_QUEUED" ? .charging : .init(phase: last.to, hasRun: false)
        }
        return AccountOutage(since: since, until: until, stop: stop, stake: stake,
                             heldUntil: CP_HELD.contains(last?.to ?? "") ? last?.deadline : nil)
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

    /// The `state` lines and the Leaves sent since the outage, oldest first: every start logs its first reading.
    func lines(since outage: AccountOutage, now: Date) async -> [JournalEntry] {
        // Never more than `lifetime` apart: one day's lines, or two (the same one twice changes no answer).
        let lines = await journal.entries(onDayOf: outage.until) + journal.entries(onDayOf: now)
        return lines.filter { ($0.kind == .state || $0.isLeaveSent) && $0.t >= outage.until }
    }

    /// The last `state` line, and when a Leave was sent after it (nil: none was).
    private func lastState(before time: Date) async -> (state: JournalEntry?, left: Date?) {
        var day = time, left: Date?
        for _ in 0..<JournalPolicy.retentionDays {
            let lines = await journal.entries(onDayOf: day)
            left = left ?? lines.leftAt
            if let last = lines.last(where: { $0.kind == .state }) { return (last, left) }
            day -= 86_400
        }
        return (nil, left)
    }
}

private extension JournalEntry {
    /// A Leave that reached ChargePoint, or may have. A refused one, or one never sent, changed nothing.
    var isLeaveSent: Bool {
        kind == .requestDone && command == BrainCommandKind.leave.rawValue
            && (outcome == RequestOutcome.finished("").wire || note == ActionNotes.uncertain)
    }
}

private extension [JournalEntry] {
    /// When the last Leave was sent, if no reading since shows a place: the empty line is the owner's doing.
    var leftAt: Date? {
        guard let leave = lastIndex(where: \.isLeaveSent),
              self[leave...].allSatisfy({ $0.kind != .state || $0.to == "NOT_QUEUED" }) else { return nil }
        return self[leave].t
    }
}
