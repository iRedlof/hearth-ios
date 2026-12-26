import ActivityKit
import Foundation
import HearthKit
import os
import UIKit
import UserNotifications

/// Hearth Brain pushes, the app's side (Phase 3b, I3–I4): collects the phone's tokens and keeps
/// the brain told where to push (`CpPushRegistrar`). It begins only in brain mode; outside it
/// nothing is collected, and the brain is told to forget this phone once, when it may still hold it.
///
/// Not on the main actor: ActivityKit's `Activity` is not Sendable, so each one is read inside the
/// task that observes it. Tokens are never logged.
enum CpPushCenter {
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "CpPush")
    /// What the brain last took (`CpPushSentRecord`: a digest and a time, never a token), kept
    /// across launches: an unchanged body is not sent again, and the forget goes out even after a
    /// relaunch outside brain mode.
    private static let sentKey = "cp.push.sentRecord"
    /// The account this install is linked to on this build's brain (`instance|accountId`), as
    /// Settings last read it: part of what a registration went to (`CpPushDestination`).
    private static let linkKey = HearthAppGroup.linkedAccountKey

    static let registrar = CpPushRegistrar(
        context: { context() }, send: { await register($0) }, sent: loadSent(), rememberSent: { saveSent($0) },
        outcomeChanged: { _ in
            Task { @MainActor in NotificationCenter.default.post(name: outcomeDidChange, object: nil) }
        },
        systemPushToStartToken: { systemPushToStartToken() },
        // A background launch (iOS waking Hearth with a token, QA-03) is suspended within seconds:
        // UIKit's background time is held from each change until its send is done.
        holdRuntime: {
            let held = await CpPushBackgroundTask.begin()
            return { await CpPushBackgroundTask.end(held) }
        },
        // QA-47: that iOS had none, never a token; QA-53: and why (after the wait, or Live Activities off).
        pushToStartMissing: { reason in
            CpPhoneLog.liveActivity("pushToStart", outcome: "missing", code: reason.rawValue, hasToken: false)
        })

    /// ActivityKit's own copy of the push-to-start token (QA-02): `pushToStartTokenUpdates` need
    /// not yield on a launch, so every registration reads this too.
    private static func systemPushToStartToken() -> String? {
        guard #available(iOS 17.2, *) else { return nil }
        return Activity<CpLiveActivityAttributes>.pushToStartToken.map(cpPushTokenHex)
    }

    /// QA-53 (a): at every launch and foreground, Live Activity authorization as the phone's
    /// diagnostics see it (`CpLiveAuthorizationNote`): whether Live Activities are on for Hearth,
    /// whether frequent updates are, and whether iOS holds a push-to-start token (never its value).
    static func recordLiveAuthorization() {
        guard CpLiveActivityController.enabledHere else { return }
        let note = CpLiveAuthorizationNote(activitiesEnabled: CpLiveActivityController.activitiesEnabled,
                                           frequentPushesEnabled: ActivityAuthorizationInfo().frequentPushesEnabled,
                                           pushToStartPresent: systemPushToStartToken() != nil)
        CpPhoneLog.liveActivity(note.name, state: note.state, reason: note.reason, hasToken: note.hasToken)
    }

    /// Posted on the main thread when the registration's outcome changes (the Settings row).
    static let outcomeDidChange = Notification.Name("com.rohit.hearth.cpPushOutcomeDidChange")

    private static let state = CpPushCenterState()

    /// At launch, from `HearthApp.init`: wires the shared code's hooks. Nothing else runs yet.
    static func install() {
        #if DEBUG
        assert(String(describing: CpLiveActivityAttributes.self) == CpLiveWire.attributesType,
               "the brain's push-to-start names this type")
        #endif
        // The launch's Live Activity authorization (QA-53); every foreground records it too.
        recordLiveAuthorization()
        CpPushHooks.brainModeChanged = { refresh() }
        CpPushHooks.activitiesChanged = { Task { await trackActivities() } }
        // The widget extension kept a new WidgetKit push token, or the brain began taking one:
        // registered at once while the app runs (else at the next foreground).
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
            CpPushCenter.refresh()
        }, CpWidgetPushStore.changed as CFString, nil, .deliverImmediately)
        // QA-47, QA-53 (Apple DTS): at every launch, whatever the brain mode (it may not be known
        // yet), ask iOS for the push registration and take the push-to-start token at once and as
        // it changes. Only what is done with the tokens waits for brain mode (the registrar).
        startLaunch()
        // A background launch too: iOS wakes the app to hand over the token of an activity the
        // brain started by push, and only an observer started at launch receives it.
        refresh()
    }

    /// The foreground, Settings open, a move into or out of brain mode, or a new widget push
    /// token: begins in brain mode, then registers when anything changed.
    static func refresh() {
        guard CpLiveActivityController.enabledHere else { return }
        if CpBrainModeCache.runsChargePoint { begin() }
        Task {
            // ActivityKit's current push-to-start token, at every launch and foreground (QA-47); a
            // moment with none never clears the one held.
            if let current = systemPushToStartToken() { await registrar.setPushToStartToken(current) }
            await registrar.setWidgetToken(await CpWidgetPushStore.registrableToken())
            await registrar.nudge()
        }
    }

    // MARK: - Tokens

    /// Once per launch, in brain mode: ask for notification permission when never asked, and
    /// observe the activities (the app's and the brain's). The push registration and the
    /// push-to-start token are asked for at launch (`startLaunch`), whatever the mode.
    private static func begin() {
        guard state.claimBegin() else { return }
        logger.notice("push: collecting tokens (brain mode)")
        Task { await askForNotifications() }
        Task {
            for await activity in Activity<CpLiveActivityAttributes>.activityUpdates {
                let id = activity.id
                CpLiveFirstSeen.note(id)   // its token grace counts from here (a background launch too)
                logger.notice("push: an activity started (by the app or by push)")
                observe(id)
                // One shows (a push start beside the app's own ends), and an old cached answer
                // never marks the brain's newer push stale.
                await CpLiveActivityController.adoptArrival()
                // A card the brain push-started with the app in the background: ask iOS for a
                // background refresh now, so a wake can end it if the brain cannot (QA-49).
                CpBackgroundRefresh.schedule()
            }
        }
        Task { await trackActivities() }
    }

    /// Once per launch (`CpPushLaunch`): the remote-notification registration (no prompt), the
    /// push-to-start token at once and as it changes (a rotation re-registers at once: the body
    /// changes, so it is never held back for a day), and how long the first one took.
    private static func startLaunch() {
        guard CpLiveActivityController.enabledHere, state.claimPushToStart() else { return }
        let seen = CpPushTokenSeen()
        CpPushLaunch(
            registerForRemoteNotifications: { await MainActor.run { UIApplication.shared.registerForRemoteNotifications() } },
            pushToStartTokenNow: { systemPushToStartToken() },
            pushToStartTokens: { pushToStartTokens() },
            // The token ActivityKit held at launch: straight to the registrar, no wake.
            atLaunchToken: { token in
                CpPhoneLog.liveActivity(seen.first() ? "tokenRegistered" : "tokenChanged", reason: "pushToStart", hasToken: true)
                await registrar.setPushToStartToken(token)
            },
            tokenArrived: { token in
                // That a token came, never the token.
                CpPhoneLog.liveActivity(seen.first() ? "tokenRegistered" : "tokenChanged", reason: "pushToStart", hasToken: true)
                await registrar.setPushToStartToken(token)
                await CpLiveWake.run(.pushToStartToken)
            },
            now: { Date() },
            // `try?`: a cancelled wait only means the launch's stream ended; nothing is said then.
            sleep: { try? await Task.sleep(for: .seconds($0)) },
            note: { arrival in
                CpPhoneLog.liveActivity("pushToStartArrival", reason: "pushToStart", code: arrival.rawValue,
                                        hasToken: arrival != .noneIn60s)
            }).start()
    }

    /// ActivityKit's push-to-start token stream, as hex (iOS 17.2+; none before).
    private static func pushToStartTokens() -> AsyncStream<String> {
        AsyncStream { continuation in
            guard #available(iOS 17.2, *) else { return continuation.finish() }
            let follow = Task {
                for await token in Activity<CpLiveActivityAttributes>.pushToStartTokenUpdates {
                    continuation.yield(cpPushTokenHex(token))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in follow.cancel() }
        }
    }

    /// From the app delegate.
    static func didRegister(deviceToken: Data) {
        Task { await registrar.setAlertToken(cpPushTokenHex(deviceToken)) }
    }

    static func didFailToRegister(_ error: Error) {
        logger.error("push: no alert token: \(error.localizedDescription, privacy: .public)")
        // The registration now runs at every launch: its failure is the brain's concern only in
        // brain mode (outside it no token is ever sent).
        guard CpBrainModeCache.runsChargePoint else { return }
        CpPhoneLog.error("pushRegister", error, message: "no alert token")
    }

    /// Every activity showing is observed and kept in the ledger; any that has ended leaves the
    /// registration. One that went while the app was away (suspended, or killed: the ledger
    /// outlives the process) and that no observer follows is recorded once first (QA-58).
    static func trackActivities() async {
        guard state.begun else { return }
        let tracked = await registrar.trackedActivities
        let sweep = CpLiveGoneStore.update { ledger in
            // Read under the ledger's lock, which the observer's claim and forget take too: a card
            // its observer just released is seen as it is now, never re-added or mislabelled.
            let listed = Activity<CpLiveActivityAttributes>.activities.map(listed)
            let sweep = cpLiveGoneSweep(ledger, registrarTracked: tracked, observed: state.observedIds,
                                        listed: listed, now: Date())
            return (sweep.ledger, sweep)
        }
        for note in sweep.notes {
            CpPhoneLog.liveActivity(note.name, state: note.state, reason: note.reason, outcome: note.outcome, code: note.code)
        }
        for id in sweep.drops { await registrar.setActivityToken(nil, for: id) }
        for id in sweep.showing { observe(id) }
    }

    private static func listed(_ activity: Activity<CpLiveActivityAttributes>) -> CpLiveListed {
        let shown = activity.content.state
        return CpLiveListed(id: activity.id, state: observed(activity.activityState), phase: shown.phase,
                            lastUpdateAt: shown.updatedAt ?? shown.checkedAt)
    }

    private static func observed(_ state: ActivityState) -> CpLiveObservedState {
        switch state {
        case .active: .active
        case .stale: .stale
        case .ended: .ended
        case .dismissed: .dismissed
        // A state a later iOS adds: ignored (no record, no token drop).
        @unknown default: .unknown
        }
    }

    /// Follows one activity's update token and its end. Each task finds the activity by its id, so
    /// the non-Sendable `Activity` never leaves the task that reads it.
    private static func observe(_ id: String) {
        guard state.claim(id) else { return }
        Task {
            guard let activity = activity(id) else { return state.release(id) }
            // A token ActivityKit already holds (a relaunch while the activity shows) is taken at
            // once; the sequence then brings any change.
            var known = activity.pushToken != nil
            if let token = activity.pushToken {
                CpPhoneLog.liveActivity("tokenRegistered", reason: "activity", hasToken: true)
                await registrar.setActivityToken(cpPushTokenHex(token), for: id, startedAt: CpLiveStartTimes.time(id))
            }
            for await token in activity.pushTokenUpdates {
                CpPhoneLog.liveActivity(known ? "tokenChanged" : "tokenRegistered", reason: "activity", hasToken: true)
                known = true
                await registrar.setActivityToken(cpPushTokenHex(token), for: id, startedAt: CpLiveStartTimes.time(id))
                // iOS runs the app in the background to hand this over: an activity whose run is
                // already over (a token too late for the brain to end it, QA-49) ends here.
                await CpLiveWake.run(.activityToken)
            }
        }
        Task {
            guard let activity = activity(id) else { return }
            // QA-58: each ended or dismissed change is recorded first (which, the phase it showed,
            // how old its content was), then the token leaves once (`cpLiveFollowGone`). Staying
            // on after `.ended` until `.dismissed` is intended: the removal is its own record.
            let states = AsyncStream<CpLiveObservedState> { continuation in
                // Found again by id, so the non-Sendable `Activity` stays in the task that reads it.
                let follow = Task {
                    if let followed = Self.activity(id) {
                        for await phase in followed.activityStateUpdates { continuation.yield(observed(phase)) }
                    }
                    continuation.finish()
                }
                continuation.onTermination = { _ in follow.cancel() }
            }
            await cpLiveFollowGone(states, claim: { dismissed in
                CpLiveGoneStore.claim(id, dismissed ? .dismissed : .ended)
            }, record: { dismissed, tokenHeld in
                let shown = activity.content.state
                let note = CpLiveGoneNote(dismissed: dismissed, phase: shown.phase,
                                          lastUpdateAt: shown.updatedAt ?? shown.checkedAt, now: Date())
                CpPhoneLog.liveActivity(note.name, state: note.state, reason: note.reason, code: note.code,
                                        hasToken: tokenHeld)
            }, drop: {
                await registrar.setActivityToken(nil, for: id)
                CpLiveGoneStore.forget(id)
                state.release(id)
            })
        }
    }

    private static func activity(_ id: String) -> Activity<CpLiveActivityAttributes>? {
        Activity<CpLiveActivityAttributes>.activities.first { $0.id == id }
    }

    private static func askForNotifications() async {
        let center = UNUserNotificationCenter.current()
        guard await center.notificationSettings().authorizationStatus == .notDetermined else { return }
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound])
            logger.notice("push: notifications \(granted ? "allowed" : "not allowed", privacy: .public)")
        } catch {
            logger.error("push: notification permission not asked: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Registration

    /// Brain mode first: outside it with nothing ever registered there is nothing to say, so the
    /// install id is not even made.
    private static func context() -> CpPushContext? {
        let brainMode = CpBrainModeCache.runsChargePoint
        guard brainMode || loadSent() != nil else { return nil }
        guard let ha = HaConfigStore.context(), ha.config != nil, let deviceId = CpPushIdentity.installId else { return nil }
        // Only a brain whose answers carry the Live Activity's time (0.3.2) takes the start time.
        return CpPushContext(brainMode: brainMode, deviceId: deviceId,
                             environment: CpPushIdentity.environment, scope: ha.scope,
                             instance: .bundled, account: linkedAccount(),
                             sendsActivityStart: CpBrainViewCache.current()?.liveUpdatedAt != nil,
                             takesWidgetToken: CpWidgetPushStore.brainTakesToken(scope: ha.scope),
                             awaitsPushToStart: awaitsPushToStart)
    }

    /// This iPhone can be pushed to start an activity: iOS 17.2 with Live Activities on.
    private static var awaitsPushToStart: Bool {
        guard #available(iOS 17.2, *) else { return false }
        return CpLiveActivityController.activitiesEnabled
    }

    private static func register(_ registration: CpPushRegistration) async -> CpPushSendOutcome {
        guard let config = HaConfigStore.context()?.config else { return .failed(CpBrainText.unreachable) }
        let outcome = await CpPushSendOutcome.of { try await HaClient(config).brainRegisterPush(registration, instance: .bundled) }
        // What was sent, never a token: which kinds, and how many activities.
        let what = registration.forgetsDevice ? "forget this iPhone"
            : "alert \(registration.alertToken == nil ? "no" : "yes"), start \(registration.pushToStartToken == nil ? "no" : "yes"), "
              + "\(registration.activityTokens.count) activities, widgets \(registration.widgetToken == nil ? "no" : "yes"), "
              + "\(registration.environment.rawValue)"
        switch outcome {
        case .registered: logger.notice("push registration (\(what, privacy: .public)): taken")
        case .failed, .notSupported:
            logger.error("push registration (\(what, privacy: .public)): \(outcome.line ?? "", privacy: .public)")
            CpPhoneLog.error("pushRegister", code: outcome == .notSupported ? "notSupported"
                                : CpPhoneDiagnosticWords.failureCode(outcome.line ?? ""), message: "registration not taken")
        }
        return outcome
    }

    private static func loadSent() -> CpPushSentRecord? {
        guard let data = UserDefaults(suiteName: HaConfigStore.appGroup)?.data(forKey: sentKey) else { return nil }
        do { return try JSONDecoder().decode(CpPushSentRecord.self, from: data) } catch {
            // Unreadable: as if never sent, so the next registration goes out.
            logger.error("push: sent record unreadable: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private static func saveSent(_ record: CpPushSentRecord?) {
        let defaults = UserDefaults(suiteName: HaConfigStore.appGroup)
        guard let record else { return defaults?.removeObject(forKey: sentKey) ?? () }
        do { defaults?.set(try JSONEncoder().encode(record), forKey: sentKey) } catch {
            logger.error("push: sent record not kept: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - The account link

    /// Settings read this install's link (`CpBrainAccountSection`): nil when not linked. A change
    /// (not-bound → bound, a create or a pick) forgets what an earlier brain or account took and
    /// registers again at once, so pushes reach the new account without waiting a day.
    static func brainLinked(accountId: String?) {
        let value = accountId.map { "\(HaBrainInstance.bundled.rawValue)|\($0)" }
        let defaults = UserDefaults(suiteName: HaConfigStore.appGroup)
        guard defaults?.string(forKey: linkKey) != value else { return }
        if let value { defaults?.set(value, forKey: linkKey) } else { defaults?.removeObject(forKey: linkKey) }
        logger.notice("push: account link \(value == nil ? "cleared" : "changed", privacy: .public)")
        guard value != nil else {
            Task { await registrar.unlinked() }
            return
        }
        Task { await registrar.linkChanged() }
    }

    private static func linkedAccount() -> String? {
        HearthAppGroup.linkedAccount(UserDefaults(suiteName: HaConfigStore.appGroup)?.string(forKey: linkKey),
                                     instance: .bundled)
    }

    // MARK: - Settings

    /// The Hearth Brain group's push row (I7).
    static func row() async -> CpPushRow {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        let allowed = status == .authorized || status == .provisional || status == .ephemeral
        return CpPushRow.make(notificationsAllowed: allowed,
                              activitiesEnabled: CpLiveActivityController.activitiesEnabled,
                              outcome: await registrar.lastOutcome)
    }
}

/// UIKit's extra background time for one registration (from its change to its send), so a
/// background launch is not suspended before it is sent. On the main actor, as UIKit asks.
@MainActor enum CpPushBackgroundTask {
    /// One task's id, ended once: by the send, or by UIKit's expiry (both on the main thread).
    final class Held: @unchecked Sendable { fileprivate var id = UIBackgroundTaskIdentifier.invalid }

    static func begin() -> Held {
        let held = Held()
        held.id = UIApplication.shared.beginBackgroundTask(withName: "Hearth Brain push registration") {
            end(held)
        }
        return held
    }

    static func end(_ held: Held) {
        guard held.id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(held.id)
        held.id = .invalid
    }
}

/// Whether this launch's push-to-start token already came once (its diagnostics word).
private final class CpPushTokenSeen: @unchecked Sendable {
    private let lock = NSLock()
    private var seen = false

    /// True the first time only.
    func first() -> Bool { lock.withLock { defer { seen = true }; return !seen } }
}

/// Which activities are observed, and whether collecting has begun, across the center's tasks.
private final class CpPushCenterState: @unchecked Sendable {
    private let lock = NSLock()
    private var began = false
    private var observingPushToStart = false
    private var observed: Set<String> = []

    /// The push-to-start stream is observed once per launch.
    func claimPushToStart() -> Bool {
        lock.withLock {
            guard !observingPushToStart else { return false }
            observingPushToStart = true
            return true
        }
    }

    var begun: Bool { lock.withLock { began } }

    func claimBegin() -> Bool {
        lock.withLock {
            guard !began else { return false }
            began = true
            return true
        }
    }

    func claim(_ id: String) -> Bool { lock.withLock { observed.insert(id).inserted } }

    func release(_ id: String) { lock.withLock { _ = observed.remove(id) } }

    /// The activities with a live observer, which records its own end (QA-58).
    var observedIds: Set<String> { lock.withLock { observed } }
}

// MARK: - Opening the ChargePoint details from an alert (I6, QA-106)

/// A tap on a ChargePoint notification, pushed by Hearth Brain or made by the phone, asks Home for
/// the ChargePoint details sheet (F-104, F-107).
@MainActor final class CpDetailsRequest: ObservableObject {
    static let shared = CpDetailsRequest()
    @Published var request: UUID?
}

/// A tap on Goodnight's notification asks Home for the Alarm page, which reads the alarm, the door
/// and the garage as it opens (QA-206).
@MainActor final class AlarmPageRequest: ObservableObject {
    static let shared = AlarmPageRequest()
    @Published var request: UUID?
}

/// The app delegate: the alert token, and what a Hearth Brain alert does on screen and on a tap.
/// Local notifications keep today's behaviour (not shown in the foreground, a tap opens the app).
final class HearthAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        CpPushCenter.didRegister(deviceToken: deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        CpPushCenter.didFailToRegister(error)
    }

    // Both with iOS's own completion handler, never `async`: it must be called on the main thread (`NotificationAnswer`, QA-577).
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping @Sendable (UNNotificationPresentationOptions) -> Void) {
        // Brain alerts, and Safety alerts (the garage's and the lock's "didn't" / "Can't confirm"),
        // show with Hearth in the foreground too.
        let options: UNNotificationPresentationOptions = Self.isBrainAlert(notification)
            || houseSafetyAlertPresentsInForeground(notification.request.identifier) ? [.banner, .list, .sound] : []
        NotificationAnswer.onMain({ completionHandler(options) })
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive tapped: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping @Sendable () -> Void) {
        // Unsafe only by name: iOS made it for this call, and nothing changes it.
        nonisolated(unsafe) let tapped = tapped
        NotificationAnswer.onMain({ completionHandler() }, after: { await self.open(didReceive: tapped) })
    }

    /// What a tap opens. iOS is answered after it, whichever way it returns.
    @MainActor private func open(didReceive response: UNNotificationResponse) async {
        let request = response.notification.request
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier, [GoodnightAlert.id, GoodnightAlert.disarmID, GoodnightGarageAlert.id].contains(request.identifier) {
            await MainActor.run { AlarmPageRequest.shared.request = UUID() }
            return
        }
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              CpBrainPushAlerts.opensChargePoint(threadId: request.content.threadIdentifier,
                                                 identifier: request.identifier) else { return }
        let active = await MainActor.run {
            CpDetailsRequest.shared.request = UUID()
            return UIApplication.shared.applicationState == .active
        }
        // The sheet opens from the saved card at once; with Hearth already open, this reads the brain.
        let alertAt = response.notification.date
        Task { await CpBrainPlugRefresh.alertTapped(at: alertAt, active: active) }
    }

    private nonisolated static func isBrainAlert(_ notification: UNNotification) -> Bool {
        let request = notification.request
        return CpBrainPushAlerts.isBrainAlert(threadId: request.content.threadIdentifier,
                                              identifier: request.identifier,
                                              pushed: request.trigger is UNPushNotificationTrigger)
    }
}
