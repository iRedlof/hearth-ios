import Foundation
#if canImport(os)
import os
#endif

/// What Goodnight's runs share across Hearth's processes: which run is going, the alarm still to be
/// confirmed, and how those ended. A file with a lock held only for each short change: a lock held for
/// a whole run would get a paused Hearth ended by iOS.
public struct GoodnightRunStore: Sendable {
    /// How an Arm was confirmed, counted without saying which home or panel. `shownThenArmed` are the
    /// notices that proved needless.
    public enum Ending: String, Codable, Sendable, CaseIterable {
        case confirmedInRun, removedByRead, notArmedByRead, shown, shownThenArmed, shownThenNotArmed
    }

    /// A run that hasn't been heard of for this long was ended or paused by iOS; another may start.
    /// Longer than any one request (10 s) with its retry.
    static let silentAfter: TimeInterval = 30

    struct Run: Codable {
        let id: UUID
        var heardAt: Date
        /// The person armed or disarmed from the card meanwhile: this run's Arm is no longer the last word.
        var superseded = false
        /// The person's Disarm meanwhile, which came after this run's Arm or stopped it.
        var disarm: GoodnightDisarm?
        /// What its notice says and when it is due, for a replaced run that wrote over it. nil: not up yet.
        var open: [String]?
        var dueAt: Date?
    }
    struct Left: Codable, Equatable {
        let notice: GoodnightNotice
        let at: Date
    }
    struct Stored: Codable {
        var run: Run?
        var check: GoodnightArmCheck?
        /// What the last run's notification says it didn't do, but for the alarm.
        var untold: String?
        var untoldAt: Date?
        var endings: [String: Int] = [:]
        /// The notice last left for good, with nothing waiting to change it: for a run or a check that wrote over it late.
        var left: Left?
        /// The garages still to be read shut (`GoodnightGarageCheck`).
        var garages: GoodnightGarageCheck?
    }

    private let directory: URL

    /// - Parameter directory: Hearth's shared folder.
    public init(directory: URL) { self.directory = directory }

    /// The new run, with the check it takes over. nil: another run is going.
    func begin(now: Date) throws -> (id: UUID, check: GoodnightArmCheck?)? {
        try change { stored in
            if let run = stored.run, abs(now.timeIntervalSince(run.heardAt)) <= Self.silentAfter { return nil }
            let id = UUID()
            let check = stored.check.map { Self.countShown($0, &stored, now: now) }
            stored.run = Run(id: id, heardAt: now)
            stored.check = nil
            return (id, check)
        }
    }

    /// Notes that run `id` is still going. false: another run has taken over, so it may send nothing.
    func heard(_ id: UUID, now: Date) throws -> Bool {
        try change { stored in
            guard stored.run?.id == id else { return false }
            stored.run?.heardAt = now
            return true
        }
    }

    /// Run `id` is about to put its notice up. false: another run has taken over, and the notice is that one's.
    func shows(_ id: UUID, open: [String], dueAt: Date, now: Date) throws -> Bool {
        try change { stored in
            guard stored.run?.id == id else { return false }
            stored.run?.heardAt = now
            stored.run?.open = open
            stored.run?.dueAt = dueAt
            return true
        }
    }

    /// What the one notification should be.
    enum Up: Equatable {
        /// The run's that is going.
        case run(open: [String], dueAt: Date)
        /// That run has only just begun, and is about to put its own up.
        case begun
        /// A check's, due then.
        case waits(GoodnightNotice, at: Date)
        case left(Left)
        case nothing
    }
    func up(now: Date) throws -> Up { try change { Self.up($0, now: now) } }

    /// The same with the lock still held while `body` runs, so nothing changes the record in between (QA-443). `body` only asks iOS
    /// to take a notice away: iOS may end a Hearth it pauses with the lock. A record that can't be read throws, also where it would
    /// start over elsewhere: it says nothing about the notice.
    func whileUp<T>(now: Date, _ body: (Up) -> T) throws -> T { try change(known: true) { body(Self.up($0, now: now)) } }

    /// Runs `body` under the lock if nothing of the record's is still to come, so nothing newer has put its notice up (QA-478).
    func ifNoneIsDue(now: Date, _ body: () -> Void) throws {
        try whileUp(now: now) { up in
            switch up {
            case .left, .nothing: body()
            case .waits(_, let at): if at <= now { body() }
            case .run, .begun: break
            }
        }
    }

    private static func up(_ stored: Stored, now: Date) -> Up {
        if let run = stored.run {
            if let open = run.open, let dueAt = run.dueAt { return .run(open: open, dueAt: dueAt) }
            return .begun
        }
        if let check = stored.check {
            // A failed Disarm that was told: due whatever `now` is, which may be from before that if iOS took long with a notice
            // (QA-421). One only counted as shown (`countShown`) keeps its time, or it would alert again.
            var at = check.noticeAt
            if check.shown, case .on? = check.disarm { at = min(at, now) }
            return .waits(check.told(now).notice(), at: at)
        }
        // Not news any more after that, as a door.
        if let left = stored.left, now.timeIntervalSince(left.at) <= GoodnightArmCheck.tellsFor { return .left(left) }
        return .nothing
    }

    /// `check` is over: `notice` stays, or else what nobody was told, but for what isn't news any more.
    private static func over(_ check: GoodnightArmCheck, _ stored: inout Stored, notice: GoodnightNotice? = nil, now: Date) {
        stored.check = nil
        stored.left = (notice ?? check.told(now).untold.map { GoodnightNotice(title: GoodnightNotice.didntFinish, body: $0) }).map { Left(notice: $0, at: now) }
    }

    /// Whether a run is going, and the alarm still to be confirmed.
    func current() throws -> (running: Bool, check: GoodnightArmCheck?) { try change { ($0.run != nil, $0.check) } }

    /// The person's Disarm since run `id` began, if any.
    func disarm(during id: UUID) throws -> GoodnightDisarm? { try change { $0.run?.id == id ? $0.run?.disarm : nil } }

    enum End: Equatable {
        /// The check that now waits; nil: none.
        case waits(GoodnightArmCheck?)
        /// The check given no longer applies.
        case dropped
        /// Another run has taken over: the notification is that one's.
        case replaced
        /// The card's Disarm after this run's Arm failed: told now, and kept until the alarm is read off.
        case stillOn(GoodnightArmCheck)
    }

    /// Ends run `id` and keeps `check`, or `arm` if the person's Disarm of this run's Arm is still going.
    /// `seenOn`: the run's own last reading of it on. After a confirmed Disarm, the Arm arrived later still.
    /// `untold`: what else it didn't do, when nobody saw its answer. `left`: the notice it put up, with no `check`.
    func end(_ id: UUID, check: GoodnightArmCheck?, arm: GoodnightArmCheck? = nil, seenOn: GoodnightArm.SeenOn? = nil,
             untold: String? = nil, left: GoodnightNotice? = nil, confirmed: Bool, now: Date) throws -> End {
        try change { stored in
            guard let run = stored.run, run.id == id else { return .replaced }
            stored.run = nil
            stored.untold = untold
            stored.untoldAt = now
            if confirmed { Self.count(.confirmedInRun, &stored) }
            if let check { Self.over(check, &stored, now: now) } else {
                stored.check = nil
                stored.left = left.map { Left(notice: $0, at: now) }
            }
            if run.superseded { return .dropped }
            guard let disarm = run.disarm else { stored.check = check; return .waits(check) }
            guard let arm = check ?? arm else { return .dropped }      // no Arm went: nothing to undo
            func stillOn(_ disarm: GoodnightDisarm) -> End {
                let told = arm.stillOn(disarm, now: now)
                stored.check = told
                return .stillOn(told)
            }
            switch disarm {
            case .on: return stillOn(disarm)
            case .off(let at):
                guard let seenOn, seenOn.at > at else { return .dropped }
                return stillOn(.on(seenOn.state, before: nil, at: seenOn.at))
            case .asked, .sent:
                stored.check = arm.disarming(disarm, now: now)
                return .waits(stored.check)
            }
        }
    }

    /// The person's Disarm began. The waiting check, and whether it goes on: it now waits for "disarmed". One
    /// from long ago ends, as the card's answer is enough.
    func disarmBegan(now: Date) throws -> (check: GoodnightArmCheck, waits: Bool)? {
        try change { stored in
            stored.run?.superseded = false
            stored.run?.disarm = .asked
            guard let check = stored.check.map({ Self.countShown($0, &stored, now: now) }) else { return nil }
            guard now.timeIntervalSince(check.sentAt) <= GoodnightArmCheck.tellsFor else { Self.over(check, &stored, now: now); return (check, false) }
            var waiting = check
            waiting.disarm = nil
            waiting = waiting.disarming(.asked, now: now)
            stored.check = waiting
            return (waiting, true)
        }
    }

    /// The Disarm came after `arm`, with that run over and nothing watching any more: a new check. nil: a run
    /// (its end tells it, or the notice it left if iOS ended it) or a check is there already. `alone`: in place of the
    /// check the Disarm has of its own, if nobody has taken that away. `hasOwn`: there is such a check, which then tells it if this
    /// run's notification still says what a door didn't do: that one stays and doesn't alert again (QA-443).
    func disarmFollows(_ arm: HearthArm, home: String, alone: Bool = false, hasOwn: Bool = false, now: Date) throws -> GoodnightArmCheck? {
        try change { stored in
            guard stored.run == nil, (stored.check != nil) == alone else { return nil }
            if hasOwn, stored.untold != nil, let at = stored.untoldAt, now.timeIntervalSince(at) <= GoodnightArmCheck.tellsFor { return nil }
            stored.check = GoodnightArmCheck(GoodnightArm(entityID: arm.entityID, target: arm.target, sentAt: arm.sentAt), home: home,
                                             untold: stored.untold, now: now).disarming(.asked, now: now)
            stored.check?.untoldAt = stored.untoldAt
            return stored.check
        }
    }

    /// The person's Disarm of `entityID`, in place of the one before.
    func disarmAlone(_ entityID: String, home: String, now: Date) throws -> GoodnightArmCheck {
        try change { stored in
            let check = GoodnightArmCheck(disarmOf: entityID, home: home, now: now)
            stored.check = check
            return check
        }
    }

    /// The Disarm's request ended.
    func disarmSent(before: String?, now: Date) throws {
        try change { stored in
            if stored.run?.disarm == .asked { stored.run?.disarm = .sent(now, before: before) }
            if stored.check?.disarm == .asked { stored.check?.disarm = .sent(now, before: before) }
        }
    }

    /// How the Disarm ended, for the run that is going. A waiting check stays as it is until its notification can change too:
    /// if iOS ends Hearth in between, a later reading still finds it to take that away.
    func disarmRead(_ end: GoodnightDisarm) throws {
        try change { stored in if stored.run?.disarm != nil { stored.run?.disarm = end } }
    }

    /// A run is going that gave a sign of life.
    func isGoing(now: Date) throws -> Bool {
        try change { stored in stored.run.map { abs(now.timeIntervalSince($0.heardAt)) <= Self.silentAfter } ?? false }
    }

    /// How the Disarm ended; nil: nothing readable says. `running`: that Goodnight's end tells it, unless iOS ended it
    /// (`silentAfter`). `check`: the one that ended with it.
    func disarmEnded(_ end: GoodnightDisarm?, now: Date) throws -> (running: Bool, check: GoodnightArmCheck?, waits: Bool) {
        try change { stored in
            // Told already by the Goodnight that ended meanwhile, or by a newer reading.
            if case .on(_, _, let told)? = stored.check?.disarm {
                switch end {
                case .on(_, _, let at)? where told >= at: return (false, nil, true)
                case .off(let at)? where told > at: return (false, nil, true)
                default: break
                }
            }
            var kept = stored.check?.disarm == nil ? nil : stored.check
            if let end {
                if stored.run?.disarm != nil { stored.run?.disarm = end }
                if case .on(_, _, let at) = end {
                    kept = kept?.stillOn(end, now: at)
                    if kept != nil { stored.check = kept }
                } else if let kept { Self.over(kept, &stored, now: now) }
            } else { Self.neverSent(&stored, now: now) }
            let running = stored.run.map { $0.disarm != nil && abs(now.timeIntervalSince($0.heardAt)) <= Self.silentAfter } ?? false
            return (running, kept, end == nil && kept != nil)
        }
    }

    /// What the Disarm's own check says from now on, still at its time. nil: it was taken away.
    func disarmWaits(_ end: GoodnightDisarm?, now: Date) throws -> GoodnightArmCheck? {
        try change { stored in
            guard stored.check?.disarm != nil else { return nil }
            if let end { stored.check?.disarm = end } else { Self.neverSent(&stored, now: now) }
            return stored.check
        }
    }

    /// The Disarm is over with no send on record: any reading from now on says how the alarm is.
    private static func neverSent(_ stored: inout Stored, now: Date) {
        if stored.run?.disarm == .asked { stored.run?.disarm = .sent(now, before: nil) }
        if stored.check?.disarm == .asked { stored.check?.disarm = .sent(now, before: nil) }
    }

    /// A newer Arm began: the check it ends, if one was waiting. `only`: nothing if another has come in its place.
    func supersede(_ only: GoodnightArmCheck? = nil, now: Date) throws -> GoodnightArmCheck? {
        try change { stored in
            if let only, stored.check?.sentAt != only.sentAt || stored.check?.entityID != only.entityID { return nil }
            stored.run?.superseded = true
            stored.run?.disarm = nil
            guard let check = stored.check.map({ Self.countShown($0, &stored, now: now) }) else { return nil }
            Self.over(check, &stored, now: now)
            return check
        }
    }

    /// The alarm still to be confirmed.
    public func check() throws -> GoodnightArmCheck? { try change { $0.check } }

    /// How often each ending happened.
    public func endings() throws -> [Ending: Int] {
        try change { stored in
            Dictionary(uniqueKeysWithValues: Ending.allCases.map { ($0, stored.endings[$0.rawValue] ?? 0) })
        }
    }

    /// Settles the check by `reading`, once. nil: nothing to do.
    func settle(by reading: HaStateReading?, home: String, now: Date) throws -> (GoodnightArmCheck, GoodnightArmCheck.Reading)? {
        try change { stored in
            guard let kept = stored.check else { return nil }
            guard now.timeIntervalSince(kept.sentAt) <= GoodnightArmCheck.keptFor else {
                _ = Self.countShown(kept, &stored, now: now)
                stored.check = nil
                return nil
            }
            var check = Self.countShown(kept, &stored, now: now)
            let settled = check.settled(by: reading, home: home, now: now)
            if case .stillOn(let state) = settled, let reading {
                check = check.stillOn(.on(state, before: check.disarm?.before, at: reading.checkedAt), now: now)
                stored.check = check
            } else if settled == .waiting { stored.check = check } else if case .notArmed(let words) = settled {
                Self.over(check, &stored, notice: check.told(now).notice(notArmed: words), now: now)
            } else { Self.over(check, &stored, now: now) }
            switch settled {
            case .waiting: return nil
            case .armed: Self.count(check.shown ? .shownThenArmed : .removedByRead, &stored)
            case .disarmed, .stillOn: break
            case .notArmed: Self.count(check.shown ? .shownThenNotArmed : .notArmedByRead, &stored)
            }
            return (check, settled)
        }
    }

    /// iOS doesn't say when it shows a notice, so one past its time counts as shown.
    private static func countShown(_ check: GoodnightArmCheck, _ stored: inout Stored, now: Date) -> GoodnightArmCheck {
        guard !check.shown, now >= check.noticeAt else { return check }
        if check.disarm == nil { count(.shown, &stored) }
        var check = check
        check.shown = true
        return check
    }

    private static func count(_ ending: Ending, _ stored: inout Stored) {
        stored.endings[ending.rawValue, default: 0] += 1
        #if canImport(os)
        Logger(subsystem: "com.rohit.hearth", category: "Goodnight").notice("alarm check: \(ending.rawValue, privacy: .public)")
        #endif
    }

    // MARK: - The file

    /// Reads, changes and writes under the lock. An unreadable file starts over: it holds nothing that
    /// can't be read again from Home Assistant. `known`: it throws instead, and stays as it is.
    func change<T>(known: Bool = false, _ body: (inout Stored) throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let descriptor = open(directory.appendingPathComponent("goodnight-run.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        while flock(descriptor, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { _ = flock(descriptor, LOCK_UN) }
        let file = directory.appendingPathComponent("goodnight-run.json")
        let before = try? Data(contentsOf: file)
        let kept = before.flatMap { try? JSONDecoder().decode(Stored.self, from: $0) }
        if known, kept == nil { throw CocoaError(.fileReadCorruptFile) }
        var stored = kept ?? Stored()
        let result = try body(&stored)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let after = try encoder.encode(stored)
        if after != before {
            #if os(iOS)
            try after.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
            try after.write(to: file, options: .atomic)
            #endif
        }
        return result
    }
}
