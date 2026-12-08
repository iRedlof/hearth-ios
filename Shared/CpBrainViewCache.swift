import Foundation
import os
import HearthKit

/// The App Group copy of Hearth Brain's last answer (`CpBrainViewRecord`), beside the brain-mode
/// verdict. The app and the widget extension both fetch and write it (newer wins by the brain's
/// `now`); the Live Activity and the widget's timeline read it.
enum CpBrainViewCache {
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "CpBrainView")
    private static let folder = "Library/Application Support/CPBrain"

    static var store: CpBrainViewStore? {
        guard let container = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: HaConfigStore.appGroup) else { return nil }
        return CpBrainViewStore(storage: CpBrainModeFileStorage(directory: container.appendingPathComponent(folder),
            name: CpBrainViewStore.recordName, maximumBytes: CpBrainViewStore.maximumBytes))
    }

    /// The signed-in Home Assistant account's last brain answer from this brain-mode stint; nil
    /// when there is none or Hearth is not in brain mode.
    static func current() -> CpBrainViewRecord? {
        guard let context = HaConfigStore.context(), context.config != nil,
              let verdict = CpBrainModeCache.current(), verdict.runsChargePoint else { return nil }
        return store?.current(scope: context.scope, since: verdict.enteredAt)
    }

    /// Reads ChargePoint from Hearth Brain and brings the verdict in line with the answer. Nil when
    /// that answer took Hearth out of brain mode (the integration is gone, confirmed by the
    /// components), so the caller runs today's path. It never touches ChargePoint itself.
    static func read() async -> CpBrainReadResult? {
        guard let context = HaConfigStore.context(), let config = context.config else { return nil }
        let client = HaClient(config)
        let checkedAt = Date()
        let since = CpBrainModeCache.current()?.enteredAt
        let result = await CpBrainRead.read(scope: context.scope, store: store, since: since,
                                            snapshotJson: { try await client.brainSnapshotJson() })
        let verdict = await updateVerdict(result.probe, now: checkedAt)
        // Only an explicit "off" leaves brain mode (its effects clear the view); nothing else falls back.
        if let verdict, !verdict.runsChargePoint { return nil }
        logger.info("brain read \(result.failure ?? "ok", privacy: .public)")
        return result
    }

    /// The read's answer is the probe: no second call, except where the components decide (a 503,
    /// and a 404 inside brain mode: rulings S3 and S5), through the full refresh.
    private static func updateVerdict(_ probe: HaBrainProbe, now: Date) async -> CpBrainVerdict? {
        if CpBrainModeRule.needsComponents(probe, cached: CpBrainModeCache.current()) {
            return await CpBrainModeCache.refresh()
        }
        return CpBrainModeCache.apply(probe: probe, now: now)
    }
}
