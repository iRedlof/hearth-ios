import Foundation
import HearthKit

/// Goodnight's one notification and its shared record, for the app and the widgets.
enum GoodnightShared {
    static let alert = GoodnightAlert(
        show: { await HouseNotify.replace(id: GoodnightAlert.id, title: $0.title, body: $0.body, after: $1) },
        remove: { HouseNotify.remove(id: GoodnightAlert.id) })

    static var store: GoodnightRunStore? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: HaConfigStore.appGroup)
            .map { GoodnightRunStore(directory: $0.appendingPathComponent("Library/Application Support/Goodnight")) }
    }

    /// The person's newer command to a device. Throws when the shared record can't be read.
    static func commanded(_ entityID: String, since: Date) throws -> PersonCommand? {
        guard let store = HaConfigStore.store else { throw HaError("Shared storage is unavailable") }
        return try store.personCommand(entityID, since: since)
    }

    /// Any reading of the alarm settles a Goodnight still waiting to hear that it armed.
    static func settle(_ context: HaStoreSnapshot) async {
        guard let store, let config = context.config else { return }
        await alert.settle(by: context.readings[config.entityId], home: config.baseUrl, store: store)
    }

    /// The card's Disarm, with what it does about an Arm of Hearth's own.
    static func disarm(_ commands: HaStateStore, home: String) -> CardDisarm {
        CardDisarm(store: commands, alert: alert, runs: store, home: home)
    }

    /// The card's own Arm began: one Arm never has two notices.
    static func superseded() async {
        guard let store else { return }
        await alert.superseded(store: store)
    }

    /// When the Alarm widget should read again to settle it. nil: nothing waits, or its time has passed.
    static func readAt(now: Date = .now) -> Date? {
        guard let at = (try? store?.check())?.readAt, at > now else { return nil }
        return at
    }
}
