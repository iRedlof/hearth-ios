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
                                  CpPhoneLog.noteReload(.app)
                                  WidgetCenter.shared.reloadTimelines(ofKind: HomeWidgetKind.chargePoint.widgetKitKind)
                                  // The Lock Screen widgets' own extension (F-74): a move into or out of brain mode.
                                  WidgetCenter.shared.reloadTimelines(ofKind: HearthAppGroup.cpLockWidgetKind)
                              },
                              // The app's Home reads again from the new path (the extension has none).
                              refreshApp: {
                                  guard !CpLiveActivityController.inExtension else { return }
                                  Task { @MainActor in RefreshSignal.shared.bump() }
                              },
                              syncLiveActivity: {
                                  Task { await CpLiveActivityController.syncFromStore() }
                                  CpPushHooks.brainModeChanged?()
                              },
                              markLiveActivityStale: {
                                  Task { await CpLiveActivityController.markStaleOnLeavingBrainMode() }
                                  CpPushHooks.brainModeChanged?()
                              })
    }

    /// Home Assistant's calls for this account's client. Every snapshot read (app and widget) also
    /// keeps the brain's sign-in health beside the view record (`CpBrainHealthRecord`).
    /// This build's instance (`HaBrainInstance.bundled`) and this install's account.
    static func calls(_ client: HaClient) -> CpBrainCalls {
        let install = CpPushIdentity.installId
        return CpBrainCalls(probe: { await client.brainProbe(.bundled, install: install) },
                     configJson: { try await client.configJson() },
                     snapshotJson: {
                         let startedAt = Date()
                         let data: Data
                         do { data = try await client.brainSnapshotJson(.bundled, install: install) } catch {
                             CpPhoneLog.readFailed("snapshot", startedAt: startedAt, error: error)
                             throw error
                         }
                         CpPhoneLog.read("snapshot", startedAt: startedAt)
                         keepHealth(data)
                         CpWidgetPushStore.noteBrain(data)
                         CpBrainCommands.noteCapabilities(data)
                         return data
                     })
    }

    private static var healthStorage: CpBrainModeFileStorage? {
        guard let container = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: HaConfigStore.appGroup) else { return nil }
        return CpBrainModeFileStorage(directory: container.appendingPathComponent(folder),
                                      name: CpBrainHealthRecord.recordName)
    }

    private static func keepHealth(_ data: Data) {
        guard let scope = HaConfigStore.context()?.scope,
              let incoming = CpBrainHealthRecord(scope: scope, json: data), let storage = healthStorage else { return }
        do {
            try storage.update { stored in
                guard let next = CpBrainHealthRecord.newer(stored: CpBrainHealthRecord.decode(stored),
                                                           incoming: incoming) else { return nil }
                return try JSONEncoder().encode(next)
            }
        } catch {
            logger.error("brain health not kept: \(error.localizedDescription, privacy: .private)")
        }
    }

    /// The verdict for the signed-in Home Assistant account; nil (not brain mode) when there is
    /// none, it belongs to another account, or Home Assistant is not set up.
    static func current() -> CpBrainVerdict? {
        guard let context = HaConfigStore.context(), context.config != nil else { return nil }
        return store?.current(scope: context.scope)
    }

    /// True only while a cached verdict says Hearth Brain owns ChargePoint for this home.
    static var runsChargePoint: Bool { current()?.runsChargePoint ?? false }

    /// `runsChargePoint` for a ChargePoint read: with no verdict yet for the signed-in account,
    /// Home Assistant is probed once first, in this process (QA-09: the widget, after an install or
    /// a new sign-in, read before the app had probed and showed "Unavailable").
    static func resolvedRunsChargePoint() async -> Bool {
        guard let scope = HaConfigStore.context()?.scope else { return false }
        return await CpBrainModeResolve.runsChargePoint(cached: current(), canProbe: canProbe, scope: scope, now: Date(),
                                                        backoff: probeBackoff, keepBackoff: { probeBackoff = $0 },
                                                        probe: { await refresh() })
    }

    /// The last unanswered probe (App Group defaults, shared by the app and the widget).
    private static let backoffKey = "cp.brainMode.probeBackoff"
    private static var probeBackoff: CpBrainModeProbeBackoff? {
        get {
            guard let data = UserDefaults(suiteName: HaConfigStore.appGroup)?.data(forKey: backoffKey) else { return nil }
            do { return try JSONDecoder().decode(CpBrainModeProbeBackoff.self, from: data) } catch {
                logger.error("brain probe backoff unreadable: \(error.localizedDescription, privacy: .public)")
                return nil   // unreadable: as if none, so the probe goes out
            }
        }
        set {
            let defaults = UserDefaults(suiteName: HaConfigStore.appGroup)
            // The app and the widget both write: never lower what the other kept.
            guard let merged = CpBrainModeProbeBackoff.merged(stored: probeBackoff, incoming: newValue, now: Date()) else {
                return defaults?.removeObject(forKey: backoffKey) ?? ()
            }
            do { defaults?.set(try JSONEncoder().encode(merged), forKey: backoffKey) } catch {
                logger.error("brain probe backoff not kept: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// The probe backoff in force, for the widget's reload after an unread card.
    static var currentProbeBackoff: CpBrainModeProbeBackoff? { probeBackoff }

    /// The signed-in account, for the widget's reload (`CpBrainModeResolve.reloadAfterFailure`).
    static var signedInScope: String { HaConfigStore.context()?.scope ?? "" }

    /// The ChargePoint page's quiet line while the phone's Auto waits for a verdict.
    static var autoWaitsLine: String? {
        guard canProbe else { return nil }   // the DEBUG harnesses' Auto is the phone's
        return CpBrainModeResolve.autoWaitsLine(verdict: current(), haConfigured: HaConfigStore.context()?.config != nil)
    }

    /// One log line per hold of the phone's Auto (`CpAutoHoldLog`), in this process.
    private static let holdLog = OSAllocatedUnfairLock(initialState: CpAutoHoldLog())

    static func noteAutoHold(_ held: Bool) {
        guard holdLog.withLock({ $0.note(held: held) }) else { return }
        logger.notice("ChargePoint: the phone's Auto waits for Home Assistant (no brain-mode answer kept)")
    }

    /// Whether the phone's own Auto may act now (`CpBrainModeResolve.phoneMayRunAuto`).
    static var phoneMayRunAuto: Bool {
        #if DEBUG
        // The DEBUG harnesses' made-up accounts and Home Assistant: their Auto is the phone's.
        if !canProbe, HaConfigStore.context()?.config != nil { return true }
        #endif
        return CpBrainModeResolve.phoneMayRunAuto(verdict: current(), haConfigured: HaConfigStore.context()?.config != nil)
    }

    /// A real Home Assistant is signed in; the DEBUG harnesses' made-up one is never asked.
    private static var canProbe: Bool {
        #if DEBUG
        if CpSessionStore.fixtureActive || CpSessionStore.demoTransportProvider != nil || CpSessionStore.demoAccountsStored {
            return false
        }
        #endif
        return HaConfigStore.context()?.config != nil
    }

    /// Settings' and Home's brain status from what the App Group keeps (no network): the verdict,
    /// this stint's last brain answer and the health read with it. Nil outside brain mode.
    static func status() -> CpBrainStatus? {
        guard let context = HaConfigStore.context(), let config = context.config else { return nil }
        let session = session
        let health = CpBrainHealthRecord.decode(try? healthStorage?.read())  // unreadable: health unknown
        return CpBrainStatus.make(verdict: session?.verdict(scope: context.scope),
                                  view: session?.view(scope: context.scope), health: health,
                                  haBaseUrl: config.baseUrl)
    }

    /// The same, after one brain read (`CpBrainSession.read`, as every fetch does: the view record,
    /// the verdict and the health). Only a brain that answered is asked; nil when the read took
    /// Hearth out of brain mode.
    static func readStatus() async -> CpBrainStatus? {
        guard let cached = status(), cached.verdict.mode == .on, !cached.verdict.haSignInNeeded,
              let context = HaConfigStore.context(), let config = context.config,
              let session else { return status() }
        _ = await session.read(scope: context.scope, calls: calls(HaClient(config)))
        return status()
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
