import Foundation
import WidgetKit
import os
import HearthKit

/// The App Group records behind the Quick and Favourites cards' places (#304): each entity's last good name, and
/// what each widget size drew lately.
enum TileCardRuntime {
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "TileCard")

    private static func storage(_ name: String, maximumBytes: Int) -> CpBrainModeFileStorage? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: HaConfigStore.appGroup).map {
            CpBrainModeFileStorage(directory: $0.appendingPathComponent("Library/Application Support/TileRuns"), name: name,
                                   maximumBytes: maximumBytes)
        }
    }

    /// The names of account `scope`: the one the entities are read with.
    static func names(scope: String? = HaConfigStore.context()?.scope) -> TileNameStore? {
        guard let scope, let storage = storage(TileNameStore.recordName, maximumBytes: TileNameStore.maximumBytes) else { return nil }
        return TileNameStore(storage: storage, scope: scope) { HaConfigStore.context()?.scope == scope }
    }

    /// `scope`: the account, taken before `panel` was read.
    static func draw(_ panel: TilePanel, kind: String, family: WidgetFamily, scope: String, now: Date) -> TileCardHistory {
        guard let storage = storage(TileCardHistoryStore.recordName, maximumBytes: TileCardHistoryStore.maximumBytes) else {
            return .unknown(drawing: panel, at: now)
        }
        return TileCardHistoryStore(storage: storage).draw(panel, slot: "\(kind)|\(family)", now: now) {
            HaConfigStore.context()?.scope == scope
        }
    }

    /// Signed out, or another account: its device names leave this phone at once. Called once the new scope is
    /// saved, so nothing read for the old account is written after this.
    static func clear() {
        for (name, bytes) in [(TileNameStore.recordName, TileNameStore.maximumBytes),
                              (TileCardHistoryStore.recordName, TileCardHistoryStore.maximumBytes)] {
            do { try storage(name, maximumBytes: bytes)?.remove() } catch {
                logger.error("\(name, privacy: .public) not cleared: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
