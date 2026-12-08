import ActivityKit
import Foundation
import HearthKit
import os

/// Starts, updates and ends the ChargePoint Live Activity after a ChargePoint refresh. The
/// decisions are `cpLiveDecide` / `cpOfferAlertRoute` (HearthKit, tested); this carries them out.
///
/// Called after every refresh path: the app's own (Home, the ChargePoint page, Join with Auto),
/// the BGAppRefresh task, the "Check ChargePoint now" Shortcuts intent and the keys, all through
/// `CpLiveSnapshot.fetch` or `CpWidgetOperation`. The widget extension also refreshes through
/// `CpLiveSnapshot.fetch`; whether it may change the activity is `extensionUpdates`.
///
/// Not on the main actor: ActivityKit's `Activity` is not Sendable, so it stays in the caller's task.
enum CpLiveActivityController {
    private static let log = Logger(subsystem: "com.rohit.hearth", category: "cp-live-activity")

    /// The widget extension (it draws the activity; the app owns it).
    static var inExtension: Bool { Bundle.main.bundleURL.pathExtension == "appex" }

    /// Whether the widget extension's timeline refresh may update or end the activity: no.
    /// Checked in the iOS 27 Simulator (2026-12-07, DEBUG `-cpLiveProbeExtension`): 2.6 s after
    /// the app's activity was created, the extension's `Activity.activities` was empty, so it has
    /// nothing to update. Its refresh leaves the activity to the next app-process refresh, and an
    /// offer it finds is announced by Hearth's notification instead.
    static let extensionUpdates = false

    /// This process may change the activity that is showing.
    static var canUpdateHere: Bool { !inExtension || extensionUpdates }

    private static var showing: Activity<CpLiveActivityAttributes>? {
        Activity<CpLiveActivityAttributes>.activities.first { $0.activityState == .active }
    }

    /// True when an offer alert should ride on the activity's update instead of a notification.
    static var activityCanAlert: Bool { enabledHere && canUpdateHere && showing != nil }

    /// Off in the DEBUG harnesses, whose made-up accounts must never put a card on the Lock Screen.
    private static var enabledHere: Bool {
        #if DEBUG
        if CpSessionStore.fixtureActive || CpSessionStore.demoTransportProvider != nil || CpSessionStore.demoAccountsStored {
            return false
        }
        #endif
        return true
    }

    /// Reads the stored ChargePoint state and brings the activity in line with it.
    static func syncFromStore(now: Date = .now) async {
        guard enabledHere, canUpdateHere else {
            CpLiveOfferAlerts.flushAsNotification()
            return
        }
        do {
            let snapshot = try CpSessionStore.repository().store.snapshot(now: now)
            let state = try snapshot.viewState
            let accountName = try snapshot.displaySnapshot(now: now).accountName
            await sync(state, origin: CpSessionStore.encodedActionOrigin(snapshot.renderedOrigin), accountName: accountName)
        } catch {
            log.error("Live Activity not synced, no ChargePoint state: \(error.localizedDescription, privacy: .public)")
            CpLiveOfferAlerts.flushAsNotification()
        }
    }

    static func sync(_ state: CpState, origin: String, accountName: String?) async {
        let pending = CpLiveOfferAlerts.take()
        var live = showing
        // A different account is a different activity: the old one goes at once.
        if let current = live, current.attributes.accountName != accountName {
            await current.end(nil, dismissalPolicy: .immediate)
            live = nil
        }
        let action = cpLiveDecide(state, origin: origin, current: live?.content.state,
                                  canStart: !inExtension, offerAlert: pending != nil)
        if let pending, cpOfferAlertFallsBack(action) { CpNotify.post(title: pending.title, body: pending.body, id: pending.id) }
        switch action {
        case .none:
            break
        case .start(let content):
            start(content, accountName: accountName)
        case .update(let content, let alert):
            let config = alert ? pending.map {
                AlertConfiguration(title: "\($0.title)", body: "\($0.body)", sound: .default)
            } : nil
            await live?.update(ActivityContent(state: content, staleDate: content.staleDate), alertConfiguration: config)
        case .end(let final):
            await live?.end(final.map { ActivityContent(state: $0, staleDate: nil) },
                            dismissalPolicy: final == nil ? .immediate : .default)
        }
    }

    /// Requests a new activity. With Live Activities turned off for Hearth nothing starts; the
    /// widget and the notifications still carry the waitlist.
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

    #if DEBUG
    /// The site of the activity `-cpLiveProbeExtension` starts, to check whether the widget
    /// extension may update it.
    static let probeSite = "Extension probe"

    /// Run from the widget extension as it starts: try to update the probe activity, and log
    /// what the extension can see. A changed word on the Lock Screen means it may.
    static func probeFromExtension() {
        guard inExtension else { return }
        Task {
            let all = Activity<CpLiveActivityAttributes>.activities
            log.notice("Extension probe: sees \(all.count, privacy: .public) activities")
            for activity in all where activity.content.state.site == probeSite {
                var state = activity.content.state
                state.word = "Ext updated"
                await activity.update(ActivityContent(state: state, staleDate: nil))
                log.notice("Extension probe: update sent, now \(activity.content.state.word, privacy: .public)")
            }
        }
    }
    #endif

    /// Ends every ChargePoint activity at once.
    static func endAll() async {
        for activity in Activity<CpLiveActivityAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
}

/// The offer alert an Auto run handed to the activity, held until the sync that follows the same
/// refresh in this process carries it (or posts it as the notification after all).
enum CpLiveOfferAlerts {
    private final class Box: @unchecked Sendable {
        let lock = NSLock()
        var value: CpAlertContent?
    }
    private static let box = Box()

    static func put(_ content: CpAlertContent) { box.lock.withLock { box.value = content } }
    static func take() -> CpAlertContent? { box.lock.withLock { defer { box.value = nil }; return box.value } }

    static func flushAsNotification() {
        if let pending = take() { CpNotify.post(title: pending.title, body: pending.body, id: pending.id) }
    }
}
