import Foundation
import WidgetKit
import HearthKit

/// What a Quick or Favourites timeline draws over its tiles, kept so tiles that come back take no tap at first
/// (`TileCoverRecord`).
enum TileCoverRuntime {
    static func draw(_ panel: TilePanel, kind: String, family: WidgetFamily, now: Date) -> TileCoverRecord {
        guard let container = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: HaConfigStore.appGroup) else { return .unknown(drawing: panel, at: now) }
        return TileCoverStore(storage: CpBrainModeFileStorage(
            directory: container.appendingPathComponent("Library/Application Support/TileRuns"),
            name: TileCoverStore.recordName)).draw(panel, slot: "\(kind)|\(family)", now: now)
    }
}
