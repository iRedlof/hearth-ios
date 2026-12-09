import Foundation

/// The Home Assistant calls a brain session makes, as closures (the app passes `HaClient`'s).
public struct CpBrainCalls: Sendable {
    public let probe: @Sendable () async -> HaBrainProbe
    public let configJson: @Sendable () async throws -> String
    public let snapshotJson: @Sendable () async throws -> Data

    public init(probe: @escaping @Sendable () async -> HaBrainProbe,
                configJson: @escaping @Sendable () async throws -> String,
                snapshotJson: @escaping @Sendable () async throws -> Data) {
        self.probe = probe; self.configJson = configJson; self.snapshotJson = snapshotJson
    }
}

/// Everything brain mode keeps in the App Group, behind one type so every path the app wires —
/// the foreground refresh, a brain read, the Live Activity, the widget's timeline — gets the same
/// rules: every verdict update runs `CpBrainModeEffects`, and a brain answer is only read inside
/// brain mode and from its current stint.
public struct CpBrainSession: Sendable {
    public let modes: CpBrainModeStore
    public let views: CpBrainViewStore?
    /// The phone's own ChargePoint store, for the Auto stand-down (ruling S6).
    private let phoneStore: @Sendable () throws -> CpStateStore
    private let log: @Sendable (String) -> Void
    /// After a move into or out of brain mode: redraw the ChargePoint widgets; on entering, sync
    /// the Live Activity from the brain; on leaving, only mark it stale (`CpBrainModeEffects`).
    /// Required, so the app's wiring cannot be dropped silently; the app starts each unawaited.
    private let reloadWidgets: @Sendable () -> Void
    /// After the same move: the app's Home reads again (Simulator QA M1).
    private let refreshApp: @Sendable () -> Void
    private let syncLiveActivity: @Sendable () -> Void
    private let markLiveActivityStale: @Sendable () -> Void

    public init(modes: CpBrainModeStore, views: CpBrainViewStore?,
                phoneStore: @escaping @Sendable () throws -> CpStateStore,
                log: @escaping @Sendable (String) -> Void,
                reloadWidgets: @escaping @Sendable () -> Void,
                refreshApp: @escaping @Sendable () -> Void,
                syncLiveActivity: @escaping @Sendable () -> Void,
                markLiveActivityStale: @escaping @Sendable () -> Void) {
        self.modes = modes; self.views = views; self.phoneStore = phoneStore; self.log = log
        self.reloadWidgets = reloadWidgets; self.refreshApp = refreshApp; self.syncLiveActivity = syncLiveActivity
        self.markLiveActivityStale = markLiveActivityStale
    }

    public func verdict(scope: String) -> CpBrainVerdict? { modes.current(scope: scope) }

    public func runsChargePoint(scope: String) -> Bool { verdict(scope: scope)?.runsChargePoint ?? false }

    /// The brain answer to draw from: nil outside brain mode, and nil for an answer asked for
    /// before the latest move into brain mode.
    public func view(scope: String) -> CpBrainViewRecord? {
        guard let verdict = verdict(scope: scope), verdict.runsChargePoint else { return nil }
        return views?.current(scope: scope, since: verdict.enteredAt)
    }

    /// Probe, components when needed, verdict, effects.
    public func refresh(scope: String, now: Date, calls: CpBrainCalls) async -> CpBrainVerdict? {
        await CpBrainModeRefresh.run(store: modes, scope: scope, now: now, probe: calls.probe,
                                     configJson: calls.configJson, effects: effects)
    }

    /// Applies an answer already in hand (a snapshot read's), with its effects.
    public func apply(probe: HaBrainProbe, scope: String, now: Date) -> CpBrainVerdict? {
        CpBrainModeRefresh.apply(store: modes, probe: probe, configJson: nil, scope: scope, now: now, effects: effects)
    }

    /// One brain read, and the verdict brought in line with its answer: through the full refresh
    /// where the components decide (a 503, a 404 inside brain mode), else from the answer alone.
    /// Nil when the verdict left brain mode, so the caller runs today's path.
    public func read(scope: String, clock: @escaping () -> Date = Date.init,
                     calls: CpBrainCalls) async -> CpBrainReadResult? {
        let checkedAt = clock()
        let before = verdict(scope: scope)
        let result = await CpBrainRead.read(scope: scope, store: views, since: before?.enteredAt, clock: clock,
                                            snapshotJson: calls.snapshotJson)
        let after = CpBrainModeRule.needsComponents(result.probe, cached: before)
            ? await refresh(scope: scope, now: checkedAt, calls: calls)
            : apply(probe: result.probe, scope: scope, now: checkedAt)
        if let after, !after.runsChargePoint { return nil }
        return result
    }

    private func effects(_ change: CpBrainModeChange) {
        let phoneStore = phoneStore, log = log
        CpBrainModeEffects.run(change, views: views, disarm: {
            try CpBrainAutoStandDown.disarm(phoneStore(), log: log)
        }, log: log, reloadWidgets: reloadWidgets, refreshApp: refreshApp, syncLiveActivity: syncLiveActivity,
           markLiveActivityStale: markLiveActivityStale)
    }
}

/// A fetch: in brain mode only the brain; otherwise today's read, with the brain check started
/// beside it and never awaited (`CpBrainBackgroundCheck`).
public enum CpBrainFetch {
    /// The background check's inputs; nil where it never runs (the DEBUG harnesses, no Home Assistant).
    public struct Check {
        public let inExtension: Bool
        public let lastAttempt: Date?
        public let recordAttempt: (Date) -> Void
        public let run: @Sendable () async -> Void

        public init(inExtension: Bool, lastAttempt: Date?, recordAttempt: @escaping (Date) -> Void,
                    run: @escaping @Sendable () async -> Void) {
            self.inExtension = inExtension; self.lastAttempt = lastAttempt
            self.recordAttempt = recordAttempt; self.run = run
        }
    }

    /// Returns the fetch's value and the check it started (nil when none), which it never awaits.
    public static func run<T>(brainMode: Bool, now: Date, check: Check?, brain: () async -> T?,
                              phone: () async -> T) async -> (value: T, check: Task<Void, Never>?) {
        var started: Task<Void, Never>?
        let value = await CpReadRoute.run(brainMode: brainMode, brain: brain, phone: { leftBrainMode in
            if !leftBrainMode, let check {
                started = CpBrainBackgroundCheck.startIfDue(inExtension: check.inExtension, now: now,
                    lastAttempt: check.lastAttempt, recordAttempt: check.recordAttempt, check: check.run)
            }
            return await phone()
        })
        return (value, started)
    }
}

/// What the Live Activity may do with brain mode's last answer.
public enum CpLiveBrainStep: Sendable, Equatable {
    /// Follow this answer as usual (start, update or end).
    case follow(CpBrainViewRecord, CpState)
    /// Never start or update: no view, an old answer, or a failed read since. An activity already
    /// showing is marked stale at once.
    case markStale
}

/// The start guard, and the follow-up guard after an update: both ask this.
public func cpLiveBrainStep(_ record: CpBrainViewRecord?, now: Date) -> CpLiveBrainStep {
    guard let record, let state = record.state, record.drivesLiveActivity(now: now) else { return .markStale }
    return .follow(record, state)
}
