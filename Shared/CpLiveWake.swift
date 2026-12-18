import Foundation
import os
import HearthKit

/// QA-49: on a wake of the app's process (`CpLiveWakePath`), the brain is read and any Hearth Live
/// Activity whose run is over by its answer is ended, dismissed at once (F-68), through the one
/// sync (`CpLiveActivityController.syncFromStore`). Decided by `cpLiveWakeStep` (HearthCore,
/// tested). In the widget extension, outside brain mode or with no activity showing it does nothing.
enum CpLiveWake {
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "cp-live-activity")

    /// Runs the wake and waits for it.
    static func run(_ path: CpLiveWakePath) async {
        guard CpLiveActivityController.enabledHere else { return }
        let step = cpLiveWakeStep(inApp: !CpLiveActivityController.inExtension,
                                  brainMode: CpBrainModeCache.runsChargePoint,
                                  activitiesShowing: CpLiveActivityController.showingCount,
                                  lastReadAge: CpBrainViewCache.lastReadAge())
        guard step != .nothing else { return }
        let outcome = await cpLiveWakeRun(step, read: {
            guard let result = await CpBrainViewCache.read() else { return false }
            return result.failure == nil
        }, sync: {
            await CpLiveActivityController.syncFromStore()
        })
        logger.notice("Live Activity wake (\(path.rawValue, privacy: .public)): \(outcome.rawValue, privacy: .public)")
        CpPhoneLog.liveActivity("wake", reason: path.rawValue, outcome: outcome == .synced ? "done" : "failed",
                                code: outcome == .readFailed ? "readFailed" : nil)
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
