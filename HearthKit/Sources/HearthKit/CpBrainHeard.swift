import Foundation

/// When Hearth last heard from Hearth Brain: the brain's own `now` on the newest snapshot Hearth
/// read, for one Home Assistant account. Kept apart from the brain-mode verdict, so a later probe
/// that fails (unreachable, not allowed, signed out) never forgets it.
public struct CpBrainHeard: Codable, Sendable, Equatable {
    public static let currentVersion = 1

    public let version: Int
    public let scope: String
    public let at: Date

    public init(scope: String, at: Date) {
        version = Self.currentVersion
        self.scope = scope; self.at = at
    }
}

/// Pure newer-wins rule for the record.
public enum CpBrainHeardRule {
    /// The record after hearing from the brain at `at`; nil when the stored one stays (it is this
    /// account's and as new or newer). Another account's record is replaced.
    public static func next(stored: CpBrainHeard?, heard at: Date, scope: String) -> CpBrainHeard? {
        guard at.timeIntervalSinceReferenceDate.isFinite else { return nil }
        if let stored, stored.scope == scope, stored.at >= at { return nil }
        return CpBrainHeard(scope: scope, at: at)
    }

    /// This account's last-heard time; nil when none is stored or it is another account's.
    public static func lastHeard(_ stored: CpBrainHeard?, scope: String) -> Date? {
        guard let stored, stored.scope == scope else { return nil }
        return stored.at
    }
}

/// The App Group copy of `CpBrainHeard`, shared by the app and its extensions.
public struct CpBrainHeardStore: Sendable {
    private let storage: any CpBrainModeStorage

    public init(storage: any CpBrainModeStorage) { self.storage = storage }

    public func lastHeard(scope: String) -> Date? {
        CpBrainHeardRule.lastHeard(Self.decode(try? storage.read()), scope: scope)
    }

    /// Records hearing from the brain at `at` (the snapshot's own time) and returns the
    /// last-heard time now in force.
    @discardableResult
    public func record(heard at: Date, scope: String) throws -> Date? {
        var result: Date?
        try storage.update { data in
            let stored = Self.decode(data)
            guard let next = CpBrainHeardRule.next(stored: stored, heard: at, scope: scope) else {
                result = CpBrainHeardRule.lastHeard(stored, scope: scope)
                return nil
            }
            result = next.at
            return try JSONEncoder().encode(next)
        }
        return result
    }

    private static func decode(_ data: Data?) -> CpBrainHeard? {
        guard let data, let heard = try? JSONDecoder().decode(CpBrainHeard.self, from: data),
              heard.version == CpBrainHeard.currentVersion,
              heard.at.timeIntervalSinceReferenceDate.isFinite else { return nil }
        return heard
    }
}
