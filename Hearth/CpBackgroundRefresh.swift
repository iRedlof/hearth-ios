import BackgroundTasks
import UIKit
import WidgetKit
import os
import HearthKit

/// Asks iOS to run ChargePoint in the background at the next moment auto-run has something to do.
///
/// Android wakes itself with an exact alarm (`CpAutoStep.WakeAt`). iOS has no such alarm for an
/// app; a background-refresh request with an earliest date is the nearest thing. iOS decides when
/// (and whether) to honour it, so this is a second chance beside the widget's own reload time, not
/// a guarantee.
enum CpBackgroundRefresh {
    static let identifier = "com.rohit.hearth.chargepoint.refresh"
    private static let widgetKind = "com.rohit.hearth.chargepoint"
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "CpBackgroundRefresh")

    /// Must run before the app finishes launching.
    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
            handle(task)
        }
        // After every Live Activity sync in the app: ask again, as early as allowed while it shows.
        CpLiveActivityController.afterAppSync = { schedule() }
        // A prewarmed launch is not in the foreground: ActivityKit would refuse a start.
        CpLiveActivityController.appInForeground = { UIApplication.shared.applicationState != .background }
    }

    /// Schedules the next wake while Auto is armed, a Live Activity is showing, or ChargePoint is
    /// signed in with a saved site (so a join made in ChargePoint's own app starts the activity
    /// without opening Hearth); cancels the request when none is. While an activity shows, the wake is asked for a minute from now
    /// (`cpBackgroundRefreshEarliest`), so iOS can run the app to update it as soon as it permits.
    /// Submitting again replaces the pending request. In brain mode only while an activity shows
    /// (`cpBackgroundRefreshWanted(brainMode:…)`), so a wake can end one the brain cannot (QA-49).
    static func schedule(now: Date = .now) {
        if CpBrainModeCache.runsChargePoint {
            // Hearth Brain runs Auto and watches the waitlist; only a showing activity needs a wake.
            let showing = CpLiveActivityController.isShowing
            guard cpBackgroundRefreshWanted(brainMode: true, armed: false, activityShowing: showing,
                                            watchingWaitlist: false) else {
                BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
                return
            }
            submit(earliest: now.addingTimeInterval(CP_LIVE_BACKGROUND_REFRESH_SECONDS))
            return
        }
        let snapshot: CpStoreSnapshot
        do { snapshot = try CpSessionStore.repository().store.snapshot(now: now) }
        catch {
            logger.error("No stored ChargePoint state to schedule from: \(error.localizedDescription, privacy: .public)")
            return
        }
        let activityShowing = CpLiveActivityController.isShowing
        guard cpBackgroundRefreshWanted(armed: snapshot.run.armed, activityShowing: activityShowing,
                                        watchingWaitlist: snapshot.watchesWaitlist) else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
            return
        }
        submit(earliest: cpBackgroundRefreshEarliest(nextReload: snapshot.nextReload(now: now),
                                                     activityShowing: activityShowing, now: now))
    }

    private static func submit(earliest: Date) {
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = earliest
        do { try BGTaskScheduler.shared.submit(request) }
        catch { logger.error("Background refresh not scheduled: \(error.localizedDescription, privacy: .public)") }
    }

    private static func handle(_ task: BGTask) {
        nonisolated(unsafe) let task = task
        let work = Task {
            CpPhoneLog.app("backgroundRefresh")
            if CpBrainModeCache.runsChargePoint {
                // Brain mode: read the brain and end an activity whose run is over (QA-49). Nothing
                // else: the brain runs Auto, and Morning commute is never armed from here (brain
                // mode had no background refresh before).
                await CpLiveWake.run(.backgroundRefresh)
            } else {
                _ = await CpLiveSnapshot.fetch(advanceAuto: true)
            }
            CpPhoneLog.noteReload(.backgroundRefresh)
            WidgetCenter.shared.reloadTimelines(ofKind: widgetKind)
            schedule()
            // Within the task's own time: its expiry cancels the upload too (kept for the next try).
            await CpPhoneLog.upload(.backgroundRefresh)
            task.setTaskCompleted(success: !Task.isCancelled)
        }
        task.expirationHandler = { work.cancel() }
    }
}
