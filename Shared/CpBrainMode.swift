import Foundation
import os
import HearthKit

/// The App Group copy of the brain-mode verdict (`CpBrainVerdict`) that the app, the widget
/// extension and the Live Activity intents all read. Refreshed on app foreground, on Settings open
/// and on every ChargePoint fetch; it never changes the iPhone's path by itself.
enum CpBrainModeCache {
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "CpBrainMode")
    private static let folder = "Library/Application Support/CPBrain"
    private static let heardFolder = "Heard"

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

    /// When Hearth last heard from the brain, kept apart from the verdict so failed probes never
    /// forget it (its own directory: `CpBrainModeFileStorage` names its record file).
    static var heardStore: CpBrainHeardStore? {
        guard let container = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: HaConfigStore.appGroup) else { return nil }
        let directory = container.appendingPathComponent(folder).appendingPathComponent(heardFolder)
        return CpBrainHeardStore(storage: CpBrainModeFileStorage(directory: directory))
    }

    /// Settings' brain status from the cached verdict alone (no network); nil outside brain mode.
    static func status() -> CpBrainStatus? {
        guard let context = HaConfigStore.context(), let config = context.config else { return nil }
        return CpBrainStatus(verdict: store?.current(scope: context.scope), signIn: .unread,
                             lastSync: heardStore?.lastHeard(scope: context.scope), haBaseUrl: config.baseUrl)
    }

    /// The same, after one snapshot read for the brain's own ChargePoint sign-in and phone view
    /// version. Only a brain that answered is asked; a failed read keeps the cached status. The
    /// last-heard time is the snapshot's own `now`.
    static func readStatus() async -> CpBrainStatus? {
        guard let cached = status(), cached.verdict.mode == .on, !cached.verdict.haSignInNeeded,
              let context = HaConfigStore.context(), let config = context.config else { return status() }
        let json: Data
        do {
            json = try await HaClient(config).brainSnapshotJson()
        } catch {
            logger.error("brain snapshot read failed: \(error.localizedDescription, privacy: .private)")
            return cached
        }
        let read = CpBrainSnapshotRead(json: json)
        var heard = cached.lastSync
        if let taken = read.taken {
            do { heard = try heardStore?.record(heard: taken, scope: context.scope) ?? heard }
            catch { logger.error("brain last-heard not saved: \(error.localizedDescription, privacy: .private)") }
        }
        return CpBrainStatus(verdict: cached.verdict, signIn: read.signIn, phoneUnsupported: read.phoneUnsupported,
                             lastSync: heard, haBaseUrl: config.baseUrl)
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
