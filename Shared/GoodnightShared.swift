import Foundation
import HearthKit

/// Goodnight's one notification and its shared record, for the app and the widgets.
enum GoodnightShared {
    static let alert = GoodnightAlert(
        show: { await HouseNotify.replace(id: GoodnightAlert.id, title: $0.title, body: $0.body, after: $1) },
        remove: { HouseNotify.remove(id: GoodnightAlert.id) }, tellsDisarm: { await disarmSuperseded() })

    /// A Disarm from the card has a notification and a record of its own until a Goodnight tells it (QA-224).
    static let disarmAlert = GoodnightAlert(
        show: {
            guard disarmHasItsOwn else { return }      // switched off since it began
            await HouseNotify.replace(id: GoodnightAlert.disarmID, title: $0.title, body: $0.body, after: $1)
        },
        remove: { HouseNotify.remove(id: GoodnightAlert.disarmID) })

    /// The garages Goodnight closes have a notification of their own until they are read shut (QA-302). As Goodnight's,
    /// it comes with Safety alerts off too.
    static let garageAlert = GoodnightGarageAlert(
        show: { await HouseNotify.replace(id: GoodnightGarageAlert.id, title: $0.title, body: $0.body, after: $1) },
        remove: { HouseNotify.remove(id: GoodnightGarageAlert.id) })

    /// Whether it has: as the card's other alerts, only with Safety alerts on.
    private static var disarmHasItsOwn: Bool { HouseFeaturesStore.safetyEnabled }

    static var store: GoodnightRunStore? { record("Goodnight") }
    static var disarmStore: GoodnightRunStore? { record("Disarm") }

    private static func record(_ folder: String) -> GoodnightRunStore? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: HaConfigStore.appGroup)
            .map { GoodnightRunStore(directory: $0.appendingPathComponent("Library/Application Support/\(folder)")) }
    }

    /// The person's newer command to a device. Throws when the shared record can't be read.
    static func commanded(_ entityID: String, since: Date) throws -> PersonCommand? {
        guard let store = HaConfigStore.store else { throw HaError("Shared storage is unavailable") }
        return try store.personCommand(entityID, since: since)
    }

    /// Any reading of the alarm settles a Goodnight still waiting to hear that it armed.
    static func settle(_ context: HaStoreSnapshot) async {
        guard let config = context.config else { return }
        let reading = context.readings[config.entityId]
        if let store { await alert.settle(by: reading, home: config.baseUrl, store: store) }
        if let disarmStore { await disarmAlert.settle(by: reading, home: config.baseUrl, store: disarmStore) }
        await settleGarages(context.readings, config)
    }

    private static func settleGarages(_ known: [String: HaStateReading], _ config: HaConfig) async {
        guard let store else { return }
        var readings = known
        let client = HaClient(config)
        for id in store.garagesToRead(besides: known) {
            // Not read now, it stays as it is until the next time.
            let asked = Date.now        // what a slow answer says is as old as this
            if let json = try? await client.stateJson(id) { readings[id] = HaStateReading(entityID: id, json: json, checkedAt: asked) }
        }
        await garageAlert.settle(by: readings, home: config.baseUrl, store: store)
    }

    /// The person's own command to a garage has its own answer and notice.
    static func garageSuperseded(_ entityID: String, home: String) async {
        if let store { await garageAlert.superseded(entityID, home: home, store: store) }
    }

    /// The card's Disarm, with what it does about an Arm of Hearth's own.
    static func disarm(_ commands: HaStateStore, entityID: String, home: String) -> CardDisarm {
        CardDisarm(store: commands, alert: alert, runs: store, home: home,
                   alone: disarmStore.map { .init(entityID: entityID, alert: disarmAlert, runs: $0) }, safetyAlerts: disarmHasItsOwn)
    }

    /// The card's own Arm began: one Arm never has two notices.
    static func superseded() async {
        if let store { await alert.superseded(store: store) }
        await disarmSuperseded()
    }

    /// A newer Arm of Hearth's own, the card's or Goodnight's: an earlier Disarm is nobody's question any more.
    static func disarmSuperseded() async {
        if let disarmStore { await disarmAlert.superseded(store: disarmStore) }
    }

    /// When the Alarm widget should read again to settle it. nil: nothing waits, or its time has passed.
    static func readAt(now: Date = .now) -> Date? {
        ([store, disarmStore].compactMap { (try? $0?.check())?.readAt }.filter { $0 > now } + [store?.garagesReadAt(after: now)].compactMap { $0 }).min()
    }
}
