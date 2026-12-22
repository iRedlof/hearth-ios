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

    private struct Run: Codable {
        let id: UUID
        var heardAt: Date
        /// The person armed or disarmed from the card meanwhile: this run's Arm is no longer the last word.
        var superseded = false
    }
    private struct Stored: Codable {
        var run: Run?
        var check: GoodnightArmCheck?
        var endings: [String: Int] = [:]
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

    /// Whether a run is going, and the alarm still to be confirmed.
    func current() throws -> (running: Bool, check: GoodnightArmCheck?) { try change { ($0.run != nil, $0.check) } }

    /// Ends run `id` and keeps `check`. false: the check no longer applies, so it wasn't kept.
    func end(_ id: UUID, check: GoodnightArmCheck?, confirmed: Bool) throws -> Bool {
        try change { stored in
            guard let run = stored.run, run.id == id else { return false }
            stored.run = nil
            stored.check = run.superseded ? nil : check
            if confirmed { Self.count(.confirmedInRun, &stored) }
            return !run.superseded
        }
    }

    /// A newer Arm or Disarm began: the check it ends, if one was waiting.
    func supersede(now: Date) throws -> GoodnightArmCheck? {
        try change { stored in
            stored.run?.superseded = true
            defer { stored.check = nil }
            return stored.check.map { Self.countShown($0, &stored, now: now) }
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
            let check = Self.countShown(kept, &stored, now: now)
            let settled = check.settled(by: reading, home: home, now: now)
            stored.check = settled == .waiting ? check : nil
            switch settled {
            case .waiting: return nil
            case .armed: Self.count(check.shown ? .shownThenArmed : .removedByRead, &stored)
            case .notArmed: Self.count(check.shown ? .shownThenNotArmed : .notArmedByRead, &stored)
            }
            return (check, settled)
        }
    }

    /// iOS doesn't say when it shows a notice, so one past its time counts as shown.
    private static func countShown(_ check: GoodnightArmCheck, _ stored: inout Stored, now: Date) -> GoodnightArmCheck {
        guard !check.shown, now >= check.noticeAt else { return check }
        count(.shown, &stored)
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
    /// can't be read again from Home Assistant.
    private func change<T>(_ body: (inout Stored) throws -> T) throws -> T {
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
        var stored = before.flatMap { try? JSONDecoder().decode(Stored.self, from: $0) } ?? Stored()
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
