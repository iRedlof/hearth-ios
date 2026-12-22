import Foundation
import WidgetKit
import os
import HearthKit

/// A tap on a Quick or Favourites tile (`TileRun`), run as the garage's and the lock's steps are
/// (`LockStepRuntime`): recorded, handed to its own task, and the intent returns so its free reload
/// draws "Running…". The step then ends on the tile with one reload.
enum TileRunRuntime {
    static let quickKind = "com.rohit.hearth.quick"
    static let favouritesKind = "com.rohit.hearth.favourites"
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "TileRun")

    static func store(kind: String, scope: String) -> TileRunStore? {
        guard let container = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: HaConfigStore.appGroup) else { return nil }
        return TileRunStore(storage: CpBrainModeFileStorage(
            directory: container.appendingPathComponent("Library/Application Support/TileRuns"),
            name: TileRunStore.recordName, maximumBytes: TileRunStore.maximumBytes), kind: kind, scope: scope)
    }

    /// The taps a widget draws; none when they can't be read (its next tap then only redraws it).
    static func runs(kind: String) -> [String: TileRun] {
        guard let scope = HaConfigStore.context()?.scope, let store = store(kind: kind, scope: scope) else { return [:] }
        do { return try store.runs() } catch {
            logger.error("tile runs not read: \(error.localizedDescription, privacy: .public)")
            return [:]
        }
    }

    /// `chosen`: the ids this widget may command. A tap that returns here without a run is answered
    /// by the redraw that follows every intent: signed out draws the set-up card, an entity no longer
    /// chosen has no tile, and a used drawing shows the run it lost to.
    static func perform(kind: String, id: String, turnOn: Bool, shown: String,
                        chosen: @escaping @Sendable (HaConfig) -> [String]) throws {
        let clock = WidgetDispatchClock()
        guard let context = HaConfigStore.context(), let config = context.config, chosen(config).contains(id),
              let store = store(kind: kind, scope: context.scope) else {
            logger.notice("tile tap not started: signed out, or no longer chosen")
            return
        }
        let scope = context.scope
        let awake = CpProcessAwake(reason: "Tile command")
        let begun: TileRun?
        do {
            begun = try widgetStepPerform(begin: { () throws -> TileRun? in
                let tap = try store.tap(id: id, turnOn: turnOn, shown: shown, now: clock.tap)
                if tap.run == nil { logger.notice("tile tap sends nothing: \(String(describing: tap.decision), privacy: .public)") }
                return tap.run
            }, step: { run in
                let isCurrent: @Sendable () -> Bool = {
                    guard let now = HaConfigStore.context(), now.scope == scope, haSameConnection(now.config, config),
                          let current = now.config else { return false }
                    return chosen(current).contains(id)
                }
                await step(run, store: store, client: HaClient(config), isCurrent: isCurrent, clock: clock)
                WidgetCenter.shared.reloadTimelines(ofKind: kind)
                awake.end()
            }, handedOff: { task in awake.onExpiry { task.cancel() } })
        } catch {
            awake.end()
            throw error
        }
        if begun == nil { awake.end() }
    }

    private static func step(_ run: TileRun, store: TileRunStore, client: HaClient,
                             isCurrent: @escaping @Sendable () -> Bool, clock: WidgetDispatchClock) async {
        let ending = await runTileStep(isCurrent: isCurrent, available: {
            try favouriteFromState(await client.stateJson(run.id), id: run.id).available
        }, claimDispatch: { preflight in
            clock.claimed(try store.claimDispatch(run, preflightEnded: preflight, monotonicAge: clock.monotonicAge,
                                                  now: .now), preflight: preflight, id: run.opID)
        }, inTime: { clock.inTime(id: run.opID) }, send: { mayLeave in
            try await client.callService(domain: String(run.id.prefix { $0 != "." }),
                                         service: run.turnOn ? "turn_on" : "turn_off", entityId: run.id,
                                         isAuthorized: mayLeave)
        })
        logger.notice("tile command \(ending.rawValue, privacy: .public)")
        do { try store.finish(run, ending, now: .now) } catch {
            // Its bound ends it on the tile instead (`tileRunBound`).
            logger.error("tile run not finished: \(error.localizedDescription, privacy: .public)")
        }
    }
}
