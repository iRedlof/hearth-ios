import Foundation
import os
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

    /// The verdict for the signed-in Home Assistant account; nil (not brain mode) when there is
    /// none, it belongs to another account, or Home Assistant is not set up.
    static func current() -> CpBrainVerdict? {
        guard let context = HaConfigStore.context(), context.config != nil else { return nil }
        return store?.current(scope: context.scope)
    }

    /// True only while a cached verdict says Hearth Brain owns ChargePoint for this home.
    static var runsChargePoint: Bool { current()?.runsChargePoint ?? false }

    /// Settings' brain status from the cached verdict alone (no network); nil outside brain mode.
    /// A brain that answered the last probe was last heard from then.
    static func status() -> CpBrainStatus? {
        guard let context = HaConfigStore.context(), let config = context.config else { return nil }
        let verdict = store?.current(scope: context.scope)
        let heard = verdict.flatMap { $0.mode == .on && !$0.haSignInNeeded ? $0.checkedAt : nil }
        return CpBrainStatus(verdict: verdict, signIn: .unread, lastSync: heard, haBaseUrl: config.baseUrl)
    }

    /// The same, after one snapshot read for the brain's own ChargePoint sign-in. Only a brain
    /// that answered is asked; a failed read keeps the cached status.
    static func readStatus() async -> CpBrainStatus? {
        guard let cached = status(), cached.verdict.mode == .on, !cached.verdict.haSignInNeeded,
              let config = HaConfigStore.context()?.config else { return status() }
        do {
            let json = try await HaClient(config).brainSnapshotJson()
            return CpBrainStatus(verdict: cached.verdict, signIn: CpBrainSnapshotRead(json: json).signIn,
                                 lastSync: Date(), haBaseUrl: config.baseUrl)
        } catch {
            logger.error("brain snapshot read failed: \(error.localizedDescription, privacy: .private)")
            return cached
        }
    }

    /// Probes Home Assistant and records the result. Concurrent callers in one process share one probe.
    @discardableResult
    static func refresh() async -> CpBrainVerdict? {
        await CpBrainModeRefreshGate.shared.run {
            guard let context = HaConfigStore.context(), let config = context.config, let store else { return nil }
            let client = HaClient(config)
            let verdict = await CpBrainModeRefresh.run(store: store, scope: context.scope, now: Date(),
                probe: { await client.brainProbe() }, configJson: { try await client.configJson() })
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
