import Foundation
import os
import WidgetKit
import HearthKit

/// The App Group copy of the brain-mode verdict (`CpBrainVerdict`) that the app, the widget
/// extension and the Live Activity intents all read. Refreshed on app foreground, on Settings open
/// and on every ChargePoint fetch; it never changes the iPhone's path by itself.
enum CpBrainModeCache {
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "CpBrainMode")
    private static let folder = "Library/Application Support/CPBrain"

    static var store: CpBrainModeStore? {
        guard let container = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: HaConfigStore.appGroup) else { return nil }
        return CpBrainModeStore(storage: CpBrainModeFileStorage(directory: container.appendingPathComponent(folder)))
    }

    /// The App Group's brain session: the verdict, the brain view, and the phone store the Auto
    /// stand-down pauses. Every verdict update goes through it, so its effects always run.
    static var session: CpBrainSession? {
        guard let store else { return nil }
        return CpBrainSession(modes: store, views: CpBrainViewCache.store,
                              phoneStore: { try CpSessionStore.repository().store },
                              log: { logger.notice("\($0, privacy: .public)") },
                              reloadWidgets: {
                                  WidgetCenter.shared.reloadTimelines(ofKind: HomeWidgetKind.chargePoint.widgetKitKind)
                              },
                              syncLiveActivity: { Task { await CpLiveActivityController.syncFromStore() } },
                              markLiveActivityStale: { Task { await CpLiveActivityController.markStaleOnLeavingBrainMode() } })
    }

    /// Home Assistant's calls for this account's client.
    static func calls(_ client: HaClient) -> CpBrainCalls {
        CpBrainCalls(probe: { await client.brainProbe() }, configJson: { try await client.configJson() },
                     snapshotJson: { try await client.brainSnapshotJson() })
    }

    /// The verdict for the signed-in Home Assistant account; nil (not brain mode) when there is
    /// none, it belongs to another account, or Home Assistant is not set up.
    static func current() -> CpBrainVerdict? {
        guard let context = HaConfigStore.context(), context.config != nil else { return nil }
        return store?.current(scope: context.scope)
    }

    /// True only while a cached verdict says Hearth Brain owns ChargePoint for this home.
    static var runsChargePoint: Bool { current()?.runsChargePoint ?? false }

    /// Probes Home Assistant and records the result. Concurrent callers in one process share one probe.
    @discardableResult
    static func refresh() async -> CpBrainVerdict? {
        await CpBrainModeRefreshGate.shared.run {
            guard let context = HaConfigStore.context(), let config = context.config, let session else { return nil }
            let verdict = await session.refresh(scope: context.scope, now: Date(), calls: calls(HaClient(config)))
            logger.info("brain mode \(verdict?.mode.rawValue ?? "unknown", privacy: .public)")
            return verdict
        }
    }
}

/// Coalesces overlapping refreshes (foreground and Settings open can land together).
private actor CpBrainModeRefreshGate {
    static let shared = CpBrainModeRefreshGate()
    private var inFlight: Task<CpBrainVerdict?, Never>?

    func run(_ work: @escaping @Sendable () async -> CpBrainVerdict?) async -> CpBrainVerdict? {
        if let inFlight { return await inFlight.value }
        let task = Task { await work() }
        inFlight = task
        let verdict = await task.value
        inFlight = nil
        return verdict
    }
}
