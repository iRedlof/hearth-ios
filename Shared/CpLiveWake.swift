import Foundation
import os
import HearthKit

/// QA-49: on a wake of the app's process (`CpLiveWakePath`), the brain is read and any Hearth Live
/// Activity whose run is over by its answer is ended, dismissed at once (F-68), through the one
/// sync (`CpLiveActivityController.syncFromStore`). Decided by `cpLiveWakeStep` (HearthKit,
/// tested). In the widget extension, outside brain mode or with no activity showing it does nothing.
enum CpLiveWake {
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "cp-live-activity")

    /// Runs the wake and waits for it. Whatever it finds, the next background refresh is asked
    /// for after it (`CpBackgroundRefresh.schedule`, through `afterAppSync`): a card a widget Join
    /// push-started with the app already in the background is otherwise never asked for one.
    static func run(_ path: CpLiveWakePath, now: Date = Date()) async {
        guard CpLiveActivityController.enabledHere, !CpLiveActivityController.inExtension else { return }
        defer { CpLiveActivityController.afterAppSync?() }
        // The shared cache must drive the card itself: the extension may have written a failed read
        // over this process's good one (review item 2).
        let cacheDrives = CpBrainViewCache.current()?.drivesLiveActivity(now: now) == true
        let step = cpLiveWakeStep(path, inApp: true, brainMode: CpBrainModeCache.runsChargePoint,
                                  activitiesShowing: CpLiveActivityController.showingCount,
                                  lastReadAge: CpBrainViewCache.lastReadAge(now: now), cacheDrives: cacheDrives,
                                  confirmStepOpen: confirmStepOpen(now: now))
        guard step != .nothing else { return }
        let outcome = await cpLiveWakeRun(step, read: {
            guard let result = await CpBrainViewCache.read() else { return false }
            return result.failure == nil
        }, sync: {
            await CpLiveActivityController.syncFromStore(origin: .wake)
        })
        logger.notice("Live Activity wake (\(path.rawValue, privacy: .public)): \(outcome.rawValue, privacy: .public)")
        CpPhoneLog.liveActivity("wake", reason: path.rawValue, outcome: outcome == .synced ? "done" : "failed",
                                code: outcome == .readFailed ? "readFailed" : nil)
    }

    /// A confirm step still open on either surface (review item 4).
    private static func confirmStepOpen(now: Date) -> Bool {
        [CpConfirmSurface.widget, .liveActivity].contains { CpPendingConfirmStore.load($0).map { $0.expiresAt > now } ?? false }
    }

    /// A `LiveActivityIntent`'s wake, after its own work: not awaited, so the intent returns (and
    /// WidgetKit draws) as soon as it did before; the process is kept awake while it runs.
    static func start(_ path: CpLiveWakePath) {
        guard CpLiveActivityController.enabledHere, !CpLiveActivityController.inExtension else { return }
        let awake = CpProcessAwake(reason: "Live Activity wake")
        let task = Task {
            await run(path)
            awake.end()
        }
        awake.onExpiry { task.cancel() }
    }
}
