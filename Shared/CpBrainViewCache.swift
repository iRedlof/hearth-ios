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

    /// The signed-in Home Assistant account's last brain answer; nil when there is none.
    static func current() -> CpBrainViewRecord? {
        guard let context = HaConfigStore.context(), context.config != nil else { return nil }
        return store?.current(scope: context.scope)
    }

    /// Reads ChargePoint from Hearth Brain and brings the verdict in line with the answer. Nil when
    /// that answer took Hearth out of brain mode (the integration is gone), so the caller runs
    /// today's path. It never touches ChargePoint itself.
    static func read() async -> CpBrainReadResult? {
        guard let context = HaConfigStore.context(), let config = context.config else { return nil }
        let client = HaClient(config)
        let checkedAt = Date()
        let result = await CpBrainRead.read(scope: context.scope, store: store,
                                            snapshotJson: { try await client.brainSnapshotJson() })
        let verdict = await updateVerdict(result.probe, scope: context.scope, now: checkedAt)
        // Only an explicit "off" (no integration) leaves brain mode; nothing else falls back.
        if let verdict, !verdict.runsChargePoint {
            leaveBrainMode()
            return nil
        }
        logger.info("brain read \(result.failure ?? "ok", privacy: .public)")
        return result
    }

    /// Forgets the brain's answer once Hearth leaves brain mode, so stale brain data never shows.
    static func leaveBrainMode() {
        do { try store?.clear() } catch {
            logger.error("brain view not cleared: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The read's answer is the probe: no second call, except an unreachable brain, whose
    /// verdict needs `/api/config`'s components (ruling S3), through the full refresh.
    private static func updateVerdict(_ probe: HaBrainProbe, scope: String, now: Date) async -> CpBrainVerdict? {
        if CpBrainModeRule.needsComponents(probe) { return await CpBrainModeCache.refresh() }
        guard let verdicts = CpBrainModeCache.store else { return CpBrainModeCache.current() }
        do {
            return try verdicts.apply(probe: probe, configJson: nil, scope: scope, now: now)
        } catch {
            logger.error("brain verdict not saved: \(error.localizedDescription, privacy: .public)")
            return CpBrainModeRule.verdict(probe: probe, configJson: nil, cached: verdicts.current(scope: scope),
                                           scope: scope, now: now)
        }
    }
}
