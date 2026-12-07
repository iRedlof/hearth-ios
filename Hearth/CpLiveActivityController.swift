import ActivityKit
import Foundation
import HearthKit
import os

/// Starts, updates and ends the ChargePoint Live Activity from a fresh ChargePoint reading.
///
/// MOCK: nothing in the app calls `sync` yet. The plan (harmony/analysis/cp-live-activity-plan.md)
/// wires it after each refresh the app already runs: the app's own refresh, BGAppRefresh, the
/// "Check ChargePoint now" Shortcuts intent, and the widget's keys. Only DEBUG `-cpLiveStart`
/// uses it today, to draw a real activity in the Simulator.
/// Not on the main actor: ActivityKit's `Activity` is not Sendable, so it stays in the caller's task.
enum CpLiveActivityController {
    private static let log = Logger(subsystem: "com.rohit.hearth", category: "cp-live-activity")

    /// Brings the activity in line with `state`: start it when in line with Auto on, update it
    /// when it shows something new, end it when the person has left or is done.
    static func sync(_ state: CpState, origin: String, accountName: String?) async {
        let current = Activity<CpLiveActivityAttributes>.activities.first
        guard let content = cpLiveContent(state, origin: origin) else {
            if let current { await end(current, final: nil) }
            return
        }
        // ActivityKit ends an activity after 8 hours; a refresh after that starts a new one.
        let live = current.flatMap { $0.activityState == .active ? $0 : nil }
        if let live {
            guard live.content.state != content else { return }
            let alert = content.alerts(after: live.content.state) ? offerAlert(content) : nil
            await live.update(ActivityContent(state: content, staleDate: content.staleDate), alertConfiguration: alert)
            return
        }
        guard cpLiveShouldStart(state) else { return }
        start(content, accountName: accountName)
    }

    /// Requests a new activity. Fails quietly to the log when the person has turned Live
    /// Activities off for Hearth; the widget and notifications still carry the waitlist.
    @discardableResult
    static func start(_ content: CpLiveContent, accountName: String?) -> Bool {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            log.info("Live Activities are off for Hearth; not starting")
            return false
        }
        do {
            _ = try Activity.request(attributes: CpLiveActivityAttributes(accountName: accountName),
                                     content: ActivityContent(state: content, staleDate: content.staleDate),
                                     pushType: nil)
            return true
        } catch {
            log.error("Couldn't start the ChargePoint Live Activity: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Ends every ChargePoint activity, leaving `final` on the Lock Screen for a while if given.
    static func endAll(final: CpLiveContent? = nil) async {
        for activity in Activity<CpLiveActivityAttributes>.activities { await end(activity, final: final) }
    }

    private static func end(_ activity: Activity<CpLiveActivityAttributes>, final: CpLiveContent?) async {
        let content = final.map { ActivityContent(state: $0, staleDate: nil) }
        await activity.end(content, dismissalPolicy: final == nil ? .immediate : .default)
    }

    /// The offer is the one moment worth lighting the screen for.
    private static func offerAlert(_ content: CpLiveContent) -> AlertConfiguration {
        AlertConfiguration(title: "You're up at \(content.site)",
                           body: "Accept \(content.byLine.map { $0.lowercased() } ?? "now")",
                           sound: .default)
    }
}
