import Foundation
import WidgetKit
import HearthKit

/// The App Group records behind the Quick and Favourites cards' places (#304): each entity's last good name, and
/// what each widget size drew lately.
enum TileCardRuntime {
    private static func storage(_ name: String, maximumBytes: Int) -> CpBrainModeFileStorage? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: HaConfigStore.appGroup).map {
            CpBrainModeFileStorage(directory: $0.appendingPathComponent("Library/Application Support/TileRuns"), name: name,
                                   maximumBytes: maximumBytes)
        }
    }

    static func names() -> TileNameStore? {
        guard let scope = HaConfigStore.context()?.scope,
              let storage = storage(TileNameStore.recordName, maximumBytes: TileNameStore.maximumBytes) else { return nil }
        return TileNameStore(storage: storage, scope: scope)
    }

    static func draw(_ panel: TilePanel, kind: String, family: WidgetFamily, now: Date) -> TileCardHistory {
        guard let storage = storage(TileCardHistoryStore.recordName, maximumBytes: TileCardHistoryStore.maximumBytes) else {
            return .unknown(drawing: panel, at: now)
        }
        return TileCardHistoryStore(storage: storage).draw(panel, slot: "\(kind)|\(family)", now: now)
    }
}
