import Foundation
import os

/// The last name Home Assistant gave each entity of a Favourites or Quick actions card, per account (#304): a
/// read that fails keeps it, on screen and for the tiles' places. A name made from the entity id is only for
/// one never read.
public struct TileNameStore: Sendable {
    public static let recordName = "tile-names"
    public static let maximumBytes = 64 * 1024
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "TileNames")
    private let storage: any CpBrainModeStorage
    private let scope: String
    /// Whether this account is still signed in; asked under the record's lock, so a read that was on its way at
    /// sign-out never writes the names again (`HaConfigStore.clear`).
    private let isCurrent: @Sendable () -> Bool

    public init(storage: any CpBrainModeStorage, scope: String, isCurrent: @escaping @Sendable () -> Bool) {
        self.storage = storage; self.scope = scope; self.isCurrent = isCurrent
    }

    /// This account's names by entity id.
    public func names() -> [String: String] {
        do { return Self.decode(try storage.read())[scope] ?? [:] } catch {
            Self.logger.error("tile names not read: \(error.localizedDescription, privacy: .public)")
            return [:]
        }
    }

    /// Keeps the names just read, and forgets those of entities not in `chosen` and of other accounts.
    func keep(_ read: [String: String], chosen: Set<String>) {
        do {
            try storage.update { data in
                guard isCurrent() else { return nil }
                let before = Self.decode(data)
                let mine = (before[scope] ?? [:]).merging(read) { _, new in new }.filter { chosen.contains($0.key) }
                return before == [scope: mine] ? nil : try JSONEncoder().encode([scope: mine])
            }
        } catch {
            Self.logger.error("tile names not kept: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// An unreadable record is no record: the next good read writes it again.
    private static func decode(_ data: Data?) -> [String: [String: String]] {
        guard let data else { return [:] }
        do { return try JSONDecoder().decode([String: [String: String]].self, from: data) } catch {
            logger.error("unreadable tile names: \(error.localizedDescription, privacy: .public)")
            return [:]
        }
    }
}

/// The names in `replies` that Home Assistant gave itself.
func tileNamesRead(_ replies: [String: Result<String, HaError>]) -> [String: String] {
    replies.compactMapValues { reply in
        guard case .success(let json) = reply else { return nil }
        return friendlyName(ofStateJson: json)
    }
}
