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

    /// Probes Home Assistant and records the result. Concurrent callers in one process share one probe.
    @discardableResult
    static func refresh() async -> CpBrainVerdict? {
        await CpBrainModeRefreshGate.shared.run {
            guard let context = HaConfigStore.context(), let config = context.config, let store else { return nil }
            let client = HaClient(config)
            let verdict = await CpBrainModeRefresh.run(store: store, scope: context.scope, now: Date(),
                probe: { await client.brainProbe() }, configJson: { try await client.configJson() },
                effects: applyEffects)
            logger.info("brain mode \(verdict?.mode.rawValue ?? "unknown", privacy: .public)")
            return verdict
        }
    }

    /// Applies what a brain snapshot read said (no second call); nil without Home Assistant.
    static func apply(probe: HaBrainProbe, now: Date) -> CpBrainVerdict? {
        guard let context = HaConfigStore.context(), context.config != nil, let store else { return nil }
        return CpBrainModeRefresh.apply(store: store, probe: probe, configJson: nil, scope: context.scope, now: now,
                                        effects: applyEffects)
    }

    /// Every verdict change goes through here: outside brain mode no brain answer is kept, and
    /// entering or leaving brain mode turns the phone's own Auto off (ruling S6).
    private static func applyEffects(_ change: CpBrainModeChange) {
        do {
            try CpBrainModeEffects.run(change, views: CpBrainViewCache.store, disarm: {
                if try CpBrainAutoStandDown.disarm(CpSessionStore.repository().store) {
                    logger.notice("phone Auto turned off: Hearth Brain runs ChargePoint")
                }
            })
        } catch {
            logger.error("brain mode change not fully applied: \(error.localizedDescription, privacy: .public)")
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
