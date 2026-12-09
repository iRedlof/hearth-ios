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
    private static let chargePointWidgetKind = "com.rohit.hearth.chargepoint"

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
                              reloadWidgets: { WidgetCenter.shared.reloadTimelines(ofKind: chargePointWidgetKind) },
                              syncLiveActivity: { Task { await CpLiveActivityController.syncFromStore() } })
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

    /// Settings' brain status from the cached verdict and the last brain answer of this stint
    /// (no network); nil outside brain mode. Last sync is that answer's own brain `now`.
    static func status() -> CpBrainStatus? {
        guard let context = HaConfigStore.context(), let config = context.config else { return nil }
        let session = session
        return CpBrainStatus(verdict: session?.verdict(scope: context.scope), signIn: .unread,
                             lastSync: session?.view(scope: context.scope)?.brainNow, haBaseUrl: config.baseUrl)
    }

    /// The same, after one brain read (`CpBrainSession.read`: the shared view record and the
    /// verdict, as every fetch does). The read's body also gives the brain's own sign-in health
    /// and the phone view version. Only a brain that answered is asked; nil when the read took
    /// Hearth out of brain mode.
    static func readStatus() async -> CpBrainStatus? {
        guard let cached = status(), cached.verdict.mode == .on, !cached.verdict.haSignInNeeded,
              let context = HaConfigStore.context(), let config = context.config,
              let session else { return status() }
        let body = CpBrainBodyTap()
        let base = calls(HaClient(config))
        let tapped = CpBrainCalls(probe: base.probe, configJson: base.configJson, snapshotJson: {
            let data = try await base.snapshotJson()
            body.keep(data)
            return data
        })
        _ = await session.read(scope: context.scope, calls: tapped)
        guard let fresh = status() else { return nil }
        let read = body.data.map(CpBrainSnapshotRead.init(json:))
        return CpBrainStatus(verdict: fresh.verdict, signIn: read?.signIn ?? .unread,
                             phoneUnsupported: read?.phoneUnsupported ?? false,
                             lastSync: fresh.lastSync, haBaseUrl: config.baseUrl)
    }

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

/// Keeps the body of the one snapshot read Settings makes, for the fields the view record omits.
private final class CpBrainBodyTap: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: Data?

    var data: Data? { lock.withLock { kept } }
    func keep(_ data: Data) { lock.withLock { kept = data } }
}
