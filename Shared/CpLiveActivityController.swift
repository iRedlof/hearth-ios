import ActivityKit
import Foundation
import HearthKit
import os

/// Starts, updates and ends the ChargePoint Live Activity after a ChargePoint refresh. The
/// decisions are `cpLiveDecide` / `cpOfferAlertRoute` (HearthKit, tested); this carries them out.
///
/// Called after every refresh path: the app's own (Home, the ChargePoint page, Join with Auto,
/// Morning commute, coming to the foreground), the BGAppRefresh task, the "Check ChargePoint now"
/// Shortcuts intent and the keys (the widget's Join and Auto keys run in the app's process as
/// LiveActivityIntents), all through `CpLiveSnapshot.fetch` or `CpWidgetOperation`. The app starts
/// the activity whenever it finds the person in a waitlist, Auto on or off, so a join made in
/// ChargePoint's own app starts it at Hearth's next refresh. The widget extension
/// refreshes through `CpLiveSnapshot.fetch` too, and may only update the activity
/// (`cpLiveUpdateOnly`), so the widget and the activity show one state.
///
/// Not on the main actor: ActivityKit's `Activity` is not Sendable, so it stays in the caller's task.
enum CpLiveActivityController {
    private static let log = Logger(subsystem: "com.rohit.hearth", category: "cp-live-activity")

    /// The widget extension (it draws the activity; the app owns it).
    static var inExtension: Bool { Bundle.main.bundleURL.pathExtension == "appex" }

    /// Set by the app at launch (`CpBackgroundRefresh.register`): run after each app-process sync,
    /// so the next background refresh is asked for as soon as iOS allows while an activity shows.
    /// Safety of `nonisolated(unsafe)`: written exactly once, in `CpBackgroundRefresh.register()`
    /// from `HearthApp.init`, before any scene or task can sync; read only in the app process
    /// (`syncFromStore`'s app branch). The widget extension never writes or reads it.
    nonisolated(unsafe) static var afterAppSync: (@Sendable () -> Void)?

    /// Set by the app at launch, beside `afterAppSync` and with the same safety: whether the app is
    /// in the foreground. ActivityKit refuses a start from a prewarmed background launch ("Target
    /// is not foreground"), so the app's sync only updates or ends there (QA LA-2). Nil reads as
    /// foreground.
    nonisolated(unsafe) static var appInForeground: (@Sendable @MainActor () -> Bool)?

    /// The activity on screen. Past its stale date (the deadline) it is still the one showing:
    /// it is updated, never doubled by a second start.
    private static var showing: Activity<CpLiveActivityAttributes>? {
        Activity<CpLiveActivityAttributes>.activities.first { [.active, .stale].contains($0.activityState) }
    }

    static var isShowing: Bool { enabledHere && showing != nil }

    /// How many Hearth activities show (active or stale), for a wake's decision (`CpLiveWake`).
    static var showingCount: Int {
        guard enabledHere else { return 0 }
        return Activity<CpLiveActivityAttributes>.activities.filter { [.active, .stale].contains($0.activityState) }.count
    }

    /// True when an offer alert should ride on the activity's update instead of a notification.
    /// Only the app: the extension's update path is not proven on a device, so its offers stay
    /// Hearth's notification.
    static var activityCanAlert: Bool { enabledHere && !inExtension && showing != nil }

    /// Off in the DEBUG harnesses, whose made-up accounts must never put a card on the Lock Screen
    /// (nor register a push token, `CpPushCenter`).
    static var enabledHere: Bool {
        #if DEBUG
        if CpSessionStore.fixtureActive || CpSessionStore.demoTransportProvider != nil || CpSessionStore.demoAccountsStored {
            return false
        }
        #endif
        return true
    }

    /// Reads the stored ChargePoint state and brings the activity in line with it. One sync at a
    /// time (`CpLiveSyncGate`): two at once each saw no activity and each started one (QA LA-2).
    /// `origin`: a wake (`CpLiveWake`) ends every owed card, never another account's, and never
    /// replaces a tokenless one (`cpLiveSyncRules`).
    static func syncFromStore(now: Date = .now, origin: CpLiveSyncOrigin = .app) async {
        await CpLiveSyncGate.shared.run { await syncNow(now: now, origin: origin) }
    }

    private static func syncNow(now: Date, origin: CpLiveSyncOrigin) async {
        #if DEBUG
        // QA-73 PR 4's stage harness (`-cpCardStage`) owns the activity on its launch: no stored run
        // stands behind it, so a sync would end it.
        if ProcessInfo.processInfo.arguments.contains("-cpCardStage") { return }
        #endif
        guard enabledHere else {
            CpLiveOfferAlerts.flushAsNotification()
            return
        }
        do {
            guard case .read(let read) = try source(now: now) else {
                // Brain mode with no view, an old answer, or a failed read since: never start or
                // update from it; an activity already showing is marked stale at once, unless the
                // brain pushed it a newer reading than that answer.
                await markShowingStale(now: now, unlessNewerThan: CpBrainViewCache.current())
                CpLiveOfferAlerts.flushAsNotification()
                return
            }
            if inExtension {
                await updateFromExtension(read, now: now)
                CpLiveOfferAlerts.flushAsNotification()
            } else {
                await sync(read, origin: origin)
                afterAppSync?()
                CpPushHooks.activitiesChanged?()
            }
        } catch {
            log.error("Live Activity not synced, no ChargePoint state: \(error.localizedDescription, privacy: .public)")
            if inExtension { CpLiveDiagnostics.record(CpLiveExtensionRecord(outcome: .noState, at: now, activitiesSeen: 0)) }
            CpLiveOfferAlerts.flushAsNotification()
        }
    }

    /// Where the activity's state comes from. In brain mode Hearth Brain's last answer, as
    /// `cpLiveBrainStep` allows (never the phone's own store); otherwise the phone's store.
    private static func source(now: Date) throws -> CpLiveSource {
        guard CpBrainModeCache.runsChargePoint else { return .read(try readStore(now: now)) }
        switch cpLiveBrainStep(CpBrainViewCache.current(), now: now) {
        case .markStale:
            return .markStale
        case .follow(let record, let state):
            // The keys carry Hearth Brain's origin: Accept, Snooze and Leave go to the brain.
            return .read(CpLiveRead(state: state, origin: CpBrainCard.keyOrigin(record) ?? "",
                                    accountName: record.display.accountName,
                                    checkedAt: record.observedAt ?? record.brainNow,
                                    updatedAt: record.liveStateTime, offerExcluded: record.offerExcluded == true,
                                    portNote: record.display.portNote, sessionKw: record.sessionKw,
                                    signInLapsed: record.signInLapsed == true,
                                    autoSnoozeFailed: record.autoSnoozeFailed == true))
        }
    }

    private static func readStore(now: Date) throws -> CpLiveRead {
        let snapshot = try CpSessionStore.repository().store.snapshot(now: now)
        let state = try snapshot.viewState
        var read = CpLiveRead(state: state, origin: CpSessionStore.encodedActionOrigin(snapshot.renderedOrigin),
                              accountName: try snapshot.displaySnapshot(now: now).accountName,
                              checkedAt: snapshot.reading?.observedAt, updatedAt: nil)
        // The one source of "Snooze now" first, as the card's (F-99a).
        read.autoSnoozeFailed = snapshot.autoSnoozeFailed
        // The charging line the brain sends, from the phone's own reading: with the power known,
        // "Charging · 6.6 kW"; with none, nothing, so the activity says "Reading pending" (QA-62).
        read.portNote = state.charging.flatMap { cpChargingPortNote(kw: $0.powerKw, moveBy: nil, slowed: false, otherPortInUse: false) }
        return read
    }

    /// Brain mode just ended: the phone's own store holds only what it read before brain mode, so
    /// nothing is started or updated from it. An activity showing is marked stale; the next phone
    /// read's own sync brings it in line.
    static func markStaleOnLeavingBrainMode(now: Date = .now) async {
        guard enabledHere else { return }
        await markShowingStale(now: now, unlessNewerThan: nil)
    }

    /// An activity arrived (the app's start, or Hearth Brain's by push). In brain mode with a
    /// cached answer too old to drive it, only the duplicate check runs: that answer must not mark
    /// the brain's newer push stale. Otherwise the usual sync.
    static func adoptArrival(now: Date = .now) async {
        guard enabledHere, !inExtension else { return }
        let brainMode = CpBrainModeCache.runsChargePoint
        let drives = cpLiveBrainStep(CpBrainViewCache.current(), now: now) != .markStale
        switch CpLiveAdoption.onArrival(brainMode: brainMode, cacheDrives: drives) {
        case .sync: await syncFromStore(now: now)
        case .endDuplicatesOnly: await endDuplicates()
        }
    }

    /// Keeps the activity's last content but makes it stale now, so the Lock Screen stops
    /// presenting it as current. In brain mode (`cached`, the brain's cached answer)
    /// content read after that answer came by push and is left alone (`CpLiveAdoption.marksStale`).
    private static func markShowingStale(now: Date, unlessNewerThan cached: CpBrainViewRecord?) async {
        let seen = Activity<CpLiveActivityAttributes>.activities.count
        guard let live = showing else {
            log.notice("Live Activity: old Hearth Brain answer, no activity showing")
            if inExtension { CpLiveDiagnostics.record(CpLiveExtensionRecord(outcome: .staleSkipped, at: now, activitiesSeen: seen)) }
            return
        }
        if CpBrainModeCache.runsChargePoint, !CpLiveAdoption.marksStale(shown: live.content.state, cached: cached) {
            log.notice("Live Activity not marked stale: Hearth Brain pushed a newer reading than the cached answer")
            if inExtension { CpLiveDiagnostics.record(CpLiveExtensionRecord(outcome: .unchanged, at: now, activitiesSeen: seen)) }
            return
        }
        log.notice("Live Activity marked stale: the brain answer has no view, is old or its last read failed")
        // The same state, so the same brain time: a newer push that lands meanwhile still wins.
        await write(live, live.content.state, staleDate: now, staleMark: true)
        CpPhoneLog.liveActivity("stale", state: live.content.state.phase.rawValue,
                                reason: cached == nil ? "leftBrainMode" : "oldAnswer", hasToken: live.pushToken != nil)
        if inExtension { CpLiveDiagnostics.record(CpLiveExtensionRecord(outcome: .markedStale, at: now, activitiesSeen: seen)) }
    }

    /// A key's confirm step opened (`record`) or closed (`nil`, with the closing step's `token`) on
    /// the activity. The step rides in the content (`CpLiveContent.pendingStep`, stale at its
    /// expiry), drawn on the newest content there is: the store is read again and older content than
    /// is showing is never sent (`cpLiveStepContent`). It goes out through `write`, stamped after the
    /// brain's time of that state (`cpLiveLocalWrite`), under the sync gate. A step whose target is
    /// no longer the one shown is closed instead.
    static func drawStep(_ record: CpPendingConfirm?, closing token: String? = nil) async {
        guard enabledHere, !inExtension else { return }
        await CpLiveSyncGate.shared.run { await drawStepNow(record, closing: token) }
    }

    private static func drawStepNow(_ record: CpPendingConfirm?, closing token: String?) async {
        guard let live = showing else { return }
        let shown = live.content.state
        // A step drawn from its record alone (a push took it out of the content) leaves nothing to
        // close: the activity is drawn again, or its keys would stay as they are (QA-182).
        if record == nil, shown.pendingStep == nil, shown.updatedAt != nil {
            return await write(live, shown, staleDate: shown.activityStaleDate, redraws: true)
        }
        // A close only closes its own step: a newer step is left.
        if record == nil, shown.pendingStep?.token != token { return }
        let step = record.map { CpLiveStep(kind: $0.kind.rawValue, token: $0.token) }
        // The card's key rule decides whether the step's key is drawn (QA-109: Rejoin, Stop, I'm done).
        let next = cpLiveCardStepContent(shown: shown, stored: storedContent(accountName: live.attributes.accountName),
                                         step: step, origin: record?.origin, until: record?.expiresAt, now: Date())
        if record != nil, next.pendingStep == nil {
            log.notice("Live Activity step not drawn: the card changed under it")
            CpPendingConfirmStore.clear(.liveActivity)
        }
        guard next != shown else { return }
        if record != nil, cpLiveLocalWrite(next, over: shown, localStart: CpLiveStartTimes.time(live.id)) == .refused {
            // No room left in this state's step band: the key stays as drawn until the brain's next push.
            log.notice("Live Activity step not opened: this brain state's step writes are used up")
            CpPendingConfirmStore.clear(.liveActivity)
            return
        }
        await write(live, next, staleDate: next.activityStaleDate)
    }

    /// An early tap on the activity's step (`tooSoon`): the step redrawn with "Tap again", one local
    /// write of the same content in its band, once, and only while the step's own writes keep their
    /// room (`cpLiveEarlyTapContent`).
    static func drawEarlyTap(token: String) async {
        guard enabledHere, !inExtension else { return }
        await CpLiveSyncGate.shared.run {
            guard let live = showing,
                  let next = cpLiveEarlyTapContent(shown: live.content.state, token: token),
                  case .step = cpLiveLocalWrite(next, over: live.content.state, localStart: CpLiveStartTimes.time(live.id))
            else { return }
            await write(live, next, staleDate: next.activityStaleDate)
        }
    }

    /// The answer's tap on the activity's step: the step gives way to the command's running word
    /// ("Accepting…", `cpLiveWorkingContent`) until the feedback's wait runs out, so the row shows the
    /// command working rather than the keys it was tapped from. The brain's next push (a new state)
    /// replaces it; the refresh after a failed command takes it back to the keys. Where it can't be
    /// drawn (the key changed, or this state's step writes are used up) the step just closes.
    /// `answer`: the choice's wire; `until`: its run's deadline (then, stale, it draws no answer).
    static func drawWorking(answer: String, token: String, until: Date) async {
        guard enabledHere, !inExtension else { return }
        let origin = CpPendingConfirmStore.load(.liveActivity)?.origin ?? ""
        await CpLiveSyncGate.shared.run { await drawWorkingNow(answer, origin: origin, token: token, until: until) }
    }

    private static func drawWorkingNow(_ answer: String, origin: String, token: String, until: Date) async {
        guard let live = showing else { return }
        let shown = live.content.state
        // Only over its own step, or where a push took it away while its record stands (QA-182).
        let lost = shown.pendingStep == nil && CpPendingConfirmStore.load(.liveActivity)?.token == token
        guard shown.pendingStep?.token == token || lost else { return }
        guard let next = cpLiveWorkingContent(shown: shown, stored: storedContent(accountName: live.attributes.accountName),
                                              answer: answer, origin: origin, token: token, until: until),
              cpLiveLocalWrite(next, over: shown, localStart: CpLiveStartTimes.time(live.id)) != .refused else {
            // Left as drawn (its buttons answer busy while the command runs), never the keys.
            log.notice("Live Activity working step not drawn; the step stays as it is")
            return
        }
        await write(live, next, staleDate: next.activityStaleDate)
        endAtDeadline(token: token, until: until)
    }

    /// iOS may redraw a stale activity late (QA-430), so while this process runs the app itself writes
    /// "No answer" at the run's deadline. With the process suspended or gone, it is left to iOS.
    private static func endAtDeadline(token: String, until: Date) {
        Task {
            do { try await Task.sleep(for: .seconds(max(0, until.timeIntervalSinceNow) + 0.1)) } catch { return }
            await drawRun(token: token)
        }
    }

    /// The step of `token`'s run on the newest content there is (`cpLiveRunShown`): running, failed or
    /// no answer. Nothing when it has none there, or the activity shows another step. `held`: for a tap
    /// that waits for it.
    static func drawRun(token: String, held: Bool = false) async {
        guard enabledHere, !inExtension else { return }
        await CpLiveSyncGate.shared.run { await drawRunNow(token: token, held: held) }
    }

    private static func drawRunNow(token: String, held: Bool = false) async {
        guard let live = showing, let record = CpPendingConfirmStore.load(.liveActivity), record.token == token else { return }
        let shown = live.content.state
        guard shown.pendingStep == nil || shown.pendingStep?.token == token else { return }
        let base = cpLiveStepContent(shown: shown, stored: storedContent(accountName: live.attributes.accountName),
                                     step: nil, origin: nil, until: nil)
        // Confirmed, with its step still in the content: the card, but only one read since. The old
        // one would bring back the keys of an offer that is taken.
        let read = shown.pendingStep != nil && base.updatedAt != shown.updatedAt
        let over = read && CpPendingConfirmStore.phase(record) == .done ? base : nil
        guard let next = runShown(record, on: base, held: held) ?? over, next != shown else { return }
        guard cpLiveLocalWrite(next, over: shown, localStart: CpLiveStartTimes.time(live.id)) != .refused else {
            log.notice("Live Activity run not drawn: this brain state's step writes are used up")
            return
        }
        await write(live, next, staleDate: next.activityStaleDate)
        if cpLiveWorkingLabel(next) != nil, let until = next.stepUntil { endAtDeadline(token: token, until: until) }
    }

    private static func runShown(_ record: CpPendingConfirm?, on content: CpLiveContent, held: Bool) -> CpLiveContent? {
        guard record?.sending != nil else { return nil }
        let brain = CpBrainViewCache.current()
        return cpLiveRunShown(record, on: content, feedback: CpBrainCommands.latestFeedback(),
                              readingAfter: brain?.readingAfter, corrected: brain?.corrected, held: held, now: Date())
    }

    /// The run under the activity's working step failed: the row says so ("Couldn't accept") with
    /// Try again and Cancel, for the card's failure time (`cpLiveFailedContent`); never a silent
    /// return to the keys.
    static func drawFailed(answer: String, token: String, line: String) async {
        guard enabledHere, !inExtension else { return }
        await CpLiveSyncGate.shared.run {
            guard let live = showing else { return }
            let shown = live.content.state
            // A newer state took the step away before its end was known (QA-182).
            if shown.pendingStep == nil { return await drawRunNow(token: token) }
            let until = Date().addingTimeInterval(CpBrainCommandFeedback.failureShownFor)
            guard let next = cpLiveFailedContent(shown: shown, answer: answer, token: token, until: until, line: line),
                  cpLiveLocalWrite(next, over: shown, localStart: CpLiveStartTimes.time(live.id)) != .refused else {
                // The working step stays: at its deadline it draws no answer, with Try again.
                log.notice("Live Activity failed step not drawn; the working step stays")
                return
            }
            await write(live, next, staleDate: next.activityStaleDate)
        }
    }

    /// A refresh's content over a shown working or failed step: the step kept while it stands
    /// (`cpLiveKeepingWorking`). A working step stands until its run's own end settles the step's
    /// record (`CpPendingConfirmStore.finish`): the command path's refresh, just before that end,
    /// must not take it back to the keys, or a failure would have no step left to be shown on.
    private static func keepingWorking(_ content: CpLiveContent, over shown: CpLiveContent) -> CpLiveContent {
        let brain = CpBrainViewCache.current()
        return cpLiveRefreshed(content, over: shown, record: CpPendingConfirmStore.load(.liveActivity),
                               feedback: CpBrainCommands.latestFeedback(), readingAfter: brain?.readingAfter,
                               corrected: brain?.corrected, now: Date())
    }

    /// The content the store holds now for this activity's account; nil when it holds none to draw.
    private static func storedContent(accountName: String?) -> CpLiveContent? {
        guard case .read(let read)? = try? source(now: Date()),   // no state: the shown content is the newest
              read.accountName == accountName else { return nil }
        return cpLiveContent(read.state, origin: read.origin, checkedAt: read.checkedAt, updatedAt: read.updatedAt,
                             offerExcluded: read.offerExcluded, portNote: read.portNote,
                             sessionKw: read.sessionKw, signInLapsed: read.signInLapsed,
                             autoSnoozeFailed: read.autoSnoozeFailed, now: Date())
    }

    /// The target the activity's keys carry now; nil without an activity.
    static var shownOrigin: String? { shownContent?.origin }

    /// The content the activity shows now; nil without an activity.
    static var shownContent: CpLiveContent? { enabledHere ? showing?.content.state : nil }

    /// Sends `content`, then reads the store once more: if the other process committed a newer read
    /// meanwhile (its update may have landed first and this one over it), sends that once. No loop.
    private static func update(_ live: Activity<CpLiveActivityAttributes>, with content: CpLiveContent,
                               alert: AlertConfiguration? = nil) async {
        let content = keepingWorking(content, over: live.content.state)
        if content == live.content.state, alert == nil { return }
        await write(live, content, staleDate: content.activityStaleDate, alert: alert)
        let fresh: CpLiveRead
        do {
            // The follow-up asks the same guard: a stale brain answer never follows up.
            guard case .read(let read) = try source(now: Date()) else { return }
            fresh = read
        }
        catch {
            log.error("Live Activity follow-up skipped, no ChargePoint state: \(error.localizedDescription, privacy: .public)")
            return
        }
        guard live.attributes.accountName == fresh.accountName,
              case .update(let next, _) = cpLiveFollowUp(written: content, fresh: fresh.state, origin: fresh.origin,
                                                         freshCheckedAt: fresh.checkedAt, freshUpdatedAt: fresh.updatedAt,
                                                         freshOfferExcluded: fresh.offerExcluded,
                                                         freshPortNote: fresh.portNote, freshSessionKw: fresh.sessionKw,
                                                         freshSignInLapsed: fresh.signInLapsed,
                                                         freshAutoSnoozeFailed: fresh.autoSnoozeFailed, now: Date())
        else { return }
        log.notice("Live Activity follow-up: a newer read landed during the update")
        let kept = keepingWorking(next, over: live.content.state)
        guard kept != live.content.state else { return }
        await write(live, kept, staleDate: kept.activityStaleDate)
    }

    /// Every content the app or the extension sends goes out with Hearth Brain's time for its state
    /// as ActivityKit's `timestamp` (`cpLiveLocalStamp`), the time the brain's own push of that state
    /// carries. ActivityKit ignores an update older than the last one, pushed or local, so an answer
    /// read before a push landed can no longer go back over it, and the push is no longer
    /// "obsolete" because this update was stamped with the phone's now (2026-12-11, reproduced on
    /// the Simulator: `liveactivitiesd` "Event is obsolete for activity"). Phone mode over brain
    /// content is stamped after the brain's time; before iOS 17.2 brain content on an activity the
    /// brain pushes to is left to the brain.
    ///
    /// Over a shown confirm step, or to open or close one, a write of the same brain state is
    /// stamped in that state's step band, `[B, B + 0.49]` after #151's local stamp `B`
    /// (`cpLiveLocalWrite`), so ActivityKit takes it and the brain's next push still replaces it.
    private static func write(_ live: Activity<CpLiveActivityAttributes>, _ content: CpLiveContent,
                              staleDate: Date?, alert: AlertConfiguration? = nil, staleMark: Bool = false,
                              redraws: Bool = false) async {
        let started = CpLiveStartTimes.time(live.id)
        let planned = redraws ? cpLiveRedraw(content, localStart: started)
            : cpLiveLocalWrite(content, over: live.content.state, localStart: started)
        guard let content = planned.content else {
            log.notice("Live Activity step not opened: this brain state's step writes are used up")
            return
        }
        // The stale mark is meant to be past at once; no other write is (QA-429).
        let state = ActivityContent(state: content, staleDate: staleMark ? staleDate : content.sentStaleDate(staleDate, at: Date()))
        var how = stamp(live, content, staleMark: staleMark)
        if let stepStamp = planned.stamp, case .at = how { how = .at(stepStamp) }
        switch how {
        case .skip:
            log.notice("Live Activity local update skipped: before iOS 17.2 it cannot be stamped; the brain pushes it")
        case .now:
            await live.update(state, alertConfiguration: alert)
        case .at(let time):
            if #available(iOS 17.2, *) { await live.update(state, alertConfiguration: alert, timestamp: time) }
            CpLiveLastStamps.record(live.id, time)
        }
    }

    /// An end, stamped as `write` stamps the content it ends with (the answer that ended it).
    private static func finish(_ live: Activity<CpLiveActivityAttributes>, final: CpLiveContent?, by read: CpLiveRead,
                               dismissalPolicy: ActivityUIDismissalPolicy) async {
        let content = final.map { ActivityContent(state: $0, staleDate: nil) }
        var ender = final ?? live.content.state
        ender.updatedAt = read.updatedAt
        CpPhoneLog.liveActivity("end", state: ender.phase.rawValue, reason: final == nil ? "over" : "final",
                                hasToken: live.pushToken != nil)
        switch stamp(live, ender, staleMark: false) {
        case .at(let time):
            if #available(iOS 17.2, *) { await live.end(content, dismissalPolicy: dismissalPolicy, timestamp: time) }
            CpLiveLastStamps.record(live.id, time)
        case .now, .skip:
            // An end is never skipped: the brain ends it too, but a leftover card is worse.
            await live.end(content, dismissalPolicy: dismissalPolicy)
        }
    }

    private static func stamp(_ live: Activity<CpLiveActivityAttributes>, _ content: CpLiveContent,
                              staleMark: Bool) -> CpLiveLocalStamp {
        var canTimestamp = false
        if #available(iOS 17.2, *) { canTimestamp = true }
        return cpLiveLocalStamp(content, shown: live.content.state, lastStamp: CpLiveLastStamps.time(live.id),
                                localStart: CpLiveStartTimes.time(live.id), now: Date(), staleMark: staleMark,
                                canTimestamp: canTimestamp, pushUpdated: live.pushToken != nil)
    }

    /// The app's path: start, update or end, with the offer alert when one rides on it.
    private static func sync(_ read: CpLiveRead, origin: CpLiveSyncOrigin) async {
        let pending = CpLiveOfferAlerts.take()
        let canStart = await appInForeground?() ?? true
        if !canStart { log.notice("Live Activity: the app is not in the foreground; no start") }
        let rules = cpLiveSyncRules(origin: origin, inForeground: canStart)
        // A wake: every showing card whose end is owed ends first (F-69), not only the first.
        if origin == .wake { await endOwedCards(read) }
        if CpBrainModeCache.runsChargePoint { await endDuplicates() }
        var live = showing
        if let current = live {
            switch cpLiveCardHandling(sameAccount: current.attributes.accountName == read.accountName, rules: rules) {
            case .decide:
                break
            case .endOtherAccount:
                // A different account is a different activity: the old one goes at once (the
                // foreground, where the person just switched: F-72).
                CpPhoneLog.liveActivity("end", reason: "account")
                await current.end(nil, dismissalPolicy: .immediate)
                live = nil
            case .leave:
                // Another account's card away from the foreground: left exactly as it is (F-72).
                log.notice("Live Activity: another account's card, left as it is away from the foreground")
                if let pending { CpNotify.post(title: pending.title, body: pending.body, id: pending.id) }
                return
            }
        }
        // One the brain started by push whose update token iOS never gave the app (QA-03): it is
        // never left behind (`CpLiveAdoption.replacement`). Never from a wake, which neither
        // replaces it nor waits out its grace.
        if rules.mayReplaceTokenless, let current = live,
           CpLiveAdoption.replacesTokenless(hasPushToken: current.pushToken != nil,
                                            startedHere: CpLiveStartTimes.time(current.id) != nil,
                                            canStart: canStart, brainMode: CpBrainModeCache.runsChargePoint),
           await confirmsTokenless(current) {
            await replaceTokenless(current, read: read, pending: pending)
            return
        }
        let decided = cpLiveDecide(read.state, origin: read.origin, current: live?.content.state,
                                   canStart: canStart, offerAlert: pending != nil, checkedAt: read.checkedAt,
                                   updatedAt: read.updatedAt, offerExcluded: read.offerExcluded, portNote: read.portNote,
                             sessionKw: read.sessionKw, signInLapsed: read.signInLapsed,
                             autoSnoozeFailed: read.autoSnoozeFailed, now: Date())
        let action = owedEnd(decided, read: read, live: live)
        if let showing = cpLiveAlreadyShowingRecord(read.state, current: live?.content.state, canStart: canStart, at: Date()) {
            CpLiveDiagnostics.recordStart(showing)
        }
        if let pending, cpOfferAlertFallsBack(action) { CpNotify.post(title: pending.title, body: pending.body, id: pending.id) }
        switch action {
        case .none:
            break
        case .start(let content):
            // An activity ActivityKit ended (the 8-hour cap) can linger on the Lock Screen with
            // its old reading; the new one replaces it rather than standing beside it.
            for old in Activity<CpLiveActivityAttributes>.activities where old.activityState == .ended {
                await old.end(nil, dismissalPolicy: .immediate)
            }
            CpLiveDiagnostics.recordStart(start(content, accountName: read.accountName))
        case .update(let content, let alert):
            let config = alert ? pending.map {
                AlertConfiguration(title: "\($0.title)", body: "\($0.body)", sound: .default)
            } : nil
            if let live { await update(live, with: content, alert: config) }
        case .end(let final):
            if let live {
                // F-68: gone as soon as the run ends, its final content the last drawn.
                await finish(live, final: final, by: read, dismissalPolicy: .init(cpLiveEndDismissal(hasFinalContent: final != nil)))
            }
        }
    }

    /// F-69: an end only when the read has nothing live and `live` is from before that state
    /// (`cpLiveOwedEnd`); a late end never kills a new run's activity.
    private static func owedEnd(_ action: CpLiveAction, read: CpLiveRead,
                                live: Activity<CpLiveActivityAttributes>?) -> CpLiveAction {
        let owed = cpLiveOwedEnd(action, state: read.state, stateUpdatedAt: read.updatedAt, stateCheckedAt: read.checkedAt,
                                 shown: live?.content.state, startedHereAt: live.flatMap { CpLiveStartTimes.time($0.id) },
                                 signInLapsed: read.signInLapsed, now: Date())
        if case .end = action, owed == .none, let live { noteEndNotOwed(live, verdict: verdict(read: read, live: live)) }
        return owed
    }

    private static func verdict(read: CpLiveRead, live: Activity<CpLiveActivityAttributes>) -> CpLiveEndVerdict {
        cpLiveEndVerdict(state: read.state, stateUpdatedAt: read.updatedAt, stateCheckedAt: read.checkedAt,
                         shown: live.content.state, startedHereAt: CpLiveStartTimes.time(live.id),
                         signInLapsed: read.signInLapsed, now: Date())
    }

    /// An end held back (F-69); a card kept for want of a comparable time is said once per card.
    private static func noteEndNotOwed(_ live: Activity<CpLiveActivityAttributes>, verdict: CpLiveEndVerdict) {
        if verdict == .timeUnknown {
            guard CpLiveTimeUnknownLog.firstFor(live.id) else { return }
            log.notice("Live Activity kept: its time can't be ordered against the read (an older brain or no state time)")
        } else {
            log.notice("Live Activity end not owed (F-69): \(verdict.rawValue, privacy: .public)")
        }
        CpPhoneLog.liveActivity("end", reason: "notOwed", outcome: "cancelled", code: verdict.rawValue,
                                hasToken: live.pushToken != nil)
    }

    /// A wake's ends: every showing card of the read's account whose end is owed (`cpLiveWakeEnds`).
    private static func endOwedCards(_ read: CpLiveRead) async {
        let shown = Activity<CpLiveActivityAttributes>.activities.filter { [.active, .stale].contains($0.activityState) }
        let plan = cpLiveWakeEnds(shown.map {
            CpLiveCard(id: $0.id, accountName: $0.attributes.accountName, content: $0.content.state,
                       startedHereAt: CpLiveStartTimes.time($0.id))
        }, state: read.state, accountName: read.accountName, origin: read.origin, checkedAt: read.checkedAt,
           updatedAt: read.updatedAt, offerExcluded: read.offerExcluded, portNote: read.portNote,
                             sessionKw: read.sessionKw, signInLapsed: read.signInLapsed,
                             autoSnoozeFailed: read.autoSnoozeFailed, now: Date())
        for id in plan.timeUnknown {
            if let live = shown.first(where: { $0.id == id }) { noteEndNotOwed(live, verdict: .timeUnknown) }
        }
        for end in plan.ends {
            guard let live = shown.first(where: { $0.id == end.id }) else { continue }
            CpPhoneLog.liveActivity("end", reason: "wake", hasToken: live.pushToken != nil)
            await finish(live, final: end.final, by: read,
                         dismissalPolicy: .init(cpLiveEndDismissal(hasFinalContent: end.final != nil)))
        }
    }

    /// The brain's tokenless activity at the app's first foreground sync: decided as any showing
    /// activity is, then replaced by the app's own (with a token) from the newer content, or ended.
    /// Tokenless only after a grace from when this phone first saw it (`CpLiveFirstSeen`): a
    /// device's foreground push-start reaches the app before its token, and is then kept.
    /// Runs under `CpLiveSyncGate`: confirm-step drawing waits on it during the grace (up to 3 s).
    private static func confirmsTokenless(_ activity: Activity<CpLiveActivityAttributes>) async -> Bool {
        let firstSeen = CpLiveFirstSeen.note(activity.id)
        return await CpLiveAdoption.confirmsTokenless(firstSeen: firstSeen, hasToken: { activity.pushToken != nil },
                                                      now: { Date() },
                                                      // `try?`: a cancelled wait just ends it early (the grace is re-judged next sync).
                                                      sleep: { try? await Task.sleep(for: .seconds($0)) })
    }

    private static func replaceTokenless(_ current: Activity<CpLiveActivityAttributes>, read: CpLiveRead,
                                         pending: CpAlertContent?) async {
        let action = cpLiveDecide(read.state, origin: read.origin, current: current.content.state, canStart: true,
                                  offerAlert: false, checkedAt: read.checkedAt, updatedAt: read.updatedAt,
                                  offerExcluded: read.offerExcluded, portNote: read.portNote,
                             sessionKw: read.sessionKw, signInLapsed: read.signInLapsed,
                             autoSnoozeFailed: read.autoSnoozeFailed, now: Date())
        // F-69: a read that would end the tokenless one ends it only when that end is owed; else
        // it stays as it is (a done card it shows still ends: nothing is live).
        guard let replacement = cpLiveTokenlessReplacement(action, state: read.state, stateUpdatedAt: read.updatedAt,
                                                           stateCheckedAt: read.checkedAt, shown: current.content.state,
                                                           signInLapsed: read.signInLapsed, now: Date()) else {
            noteEndNotOwed(current, verdict: verdict(read: read, live: current))
            if let pending { CpNotify.post(title: pending.title, body: pending.body, id: pending.id) }
            return
        }
        // A start can't carry an alert: an offer alert behind this refresh is the notification.
        if let pending, replacement.postsPendingAlert { CpNotify.post(title: pending.title, body: pending.body, id: pending.id) }
        switch replacement {
        case .replace(let content):
            log.notice("Live Activity: the brain's has no update token here; the app's own replaces it (\(content.phase.rawValue, privacy: .public))")
            let started = start(content, accountName: read.accountName)
            CpLiveDiagnostics.recordStart(started)
            CpPhoneLog.liveActivity("replace", state: content.phase.rawValue, reason: "tokenless",
                                    outcome: started.outcome == .started ? "done" : "failed",
                                    code: started.outcome == .started ? nil : started.outcome.rawValue)
            guard CpLiveAdoption.keepsTokenless(afterStart: started.outcome) else {
                // The app's own did not start: the tokenless one ends rather than staying frozen.
                log.notice("Live Activity: the app's own did not start; the brain's tokenless one ended")
                await current.end(nil, dismissalPolicy: .immediate)
                return
            }
            await endDuplicates()
        case .end(let final):
            log.notice("Live Activity: the brain's has no update token here and the run is over; ended")
            await finish(current, final: final, by: read, dismissalPolicy: .init(cpLiveEndDismissal(hasFinalContent: final != nil)))
        }
    }

    /// The widget extension's path, after its timeline read: update the app's activity to the same
    /// read the widget draws, never start or end one, and record what happened for Diagnostics.
    /// The extension's last synced read, in its process only (`CpLiveReadMemo`).
    private static let extensionReadMemo = CpLiveReadMemo<CpLiveRead>()

    private static func updateFromExtension(_ read: CpLiveRead, now: Date) async {
        // The same read as this process's last sync: the activity was brought in line with it then,
        // and one shown since came from the app or the brain, from this read or a newer one
        // (ActivityKit orders updates by time). Skipping spares the extension ActivityKit's read
        // (it is killed at about 30 MB). The Diagnostics record stays the last sync's.
        guard !extensionReadMemo.isLast(read) else { return }
        extensionReadMemo.remember(read)
        let all = Activity<CpLiveActivityAttributes>.activities
        guard let live = showing else {
            log.notice("Extension sees no active activity (\(all.count, privacy: .public) in all)")
            CpLiveDiagnostics.record(CpLiveExtensionRecord(outcome: .noActivity, at: now, activitiesSeen: all.count))
            return
        }
        // A different account: the app ends that one; the extension leaves it alone.
        let current = live.attributes.accountName == read.accountName ? live.content.state : nil
        let action = current == nil ? .none : cpLiveUpdateOnly(
            cpLiveDecide(read.state, origin: read.origin, current: current, canStart: false,
                         offerAlert: false, checkedAt: read.checkedAt, updatedAt: read.updatedAt,
                         offerExcluded: read.offerExcluded, portNote: read.portNote,
                             sessionKw: read.sessionKw, signInLapsed: read.signInLapsed,
                             autoSnoozeFailed: read.autoSnoozeFailed, now: Date()))
        guard case .update(let content, _) = action else {
            CpLiveDiagnostics.record(CpLiveExtensionRecord(outcome: .unchanged, at: now, activitiesSeen: all.count))
            return
        }
        await update(live, with: content)
        let shown = live.content.state.phase
        log.notice("Extension updated the activity to \(content.phase.rawValue, privacy: .public), shows \(shown.rawValue, privacy: .public)")
        CpLiveDiagnostics.record(CpLiveExtensionRecord(outcome: .updated, at: now, activitiesSeen: all.count,
                                                       sentPhase: content.phase, shownPhase: shown))
    }

    /// Brain mode: Hearth Brain may start the activity by push at the moment the app requested
    /// its own. The one the brain can update is kept (`CpLiveAdoption.duplicates`) and any other
    /// ends at once, so one shows.
    private static func endDuplicates() async {
        let shown = Activity<CpLiveActivityAttributes>.activities.filter { [.active, .stale].contains($0.activityState) }
        let extra = CpLiveAdoption.duplicates(showing: shown.map {
            CpLiveAdoption.Shown.order(id: $0.id, hasPushToken: $0.pushToken != nil, content: $0.content.state,
                                       startedHere: CpLiveStartTimes.time($0.id) != nil)
        })
        guard !extra.isEmpty else { return }
        log.notice("Live Activity: \(extra.count, privacy: .public) duplicate ended, one kept")
        CpPhoneLog.liveActivity("end", reason: "duplicate")
        for activity in shown where extra.contains(activity.id) {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    /// Requests a new activity and returns what happened, for Diagnostics. With Live Activities
    /// turned off for Hearth nothing starts; the widget and the notifications still carry the
    /// waitlist, and the ChargePoint page says how to turn them on. In brain mode it asks for an
    /// update token, so Hearth Brain can keep it current and end it with Hearth closed.
    @discardableResult
    static func start(_ content: CpLiveContent, accountName: String?) -> CpLiveStartRecord {
        let attempt = { (outcome: CpLiveStartRecord.Outcome, error: String?) in
            CpLiveStartRecord(outcome: outcome, at: Date(), phase: content.phase, autoOn: content.autoOn, error: error)
        }
        let phase = content.phase.rawValue
        guard activitiesEnabled else {
            log.notice("Live Activities are off for Hearth; not starting")
            CpPhoneLog.liveActivity("start", state: phase, outcome: "failed", code: "activitiesOff")
            return attempt(.activitiesOff, nil)
        }
        do {
            let forPush = CpLiveAdoption.startsForPush(brainMode: CpBrainModeCache.runsChargePoint)
            try request(content, accountName: accountName, forPush: forPush)
            log.notice("Started the ChargePoint Live Activity (\(content.phase.rawValue, privacy: .public), Auto \(content.autoOn ? "on" : "off", privacy: .public))")
            CpPhoneLog.liveActivity("start", state: phase, reason: forPush ? "forPush" : "local", outcome: "done")
            return attempt(.started, nil)
        } catch {
            log.error("Couldn't start the ChargePoint Live Activity: \(error.localizedDescription, privacy: .public)")
            CpPhoneLog.liveActivity("start", state: phase, outcome: "failed", code: CpPhoneDiagnosticWords.error(error).code)
            return attempt(.failed, error.localizedDescription)
        }
    }

    /// `forPush`: with an update token; refused (no push entitlement in this build), it starts
    /// without one rather than not at all, and the brain pushes alerts instead.
    private static func request(_ content: CpLiveContent, accountName: String?, forPush: Bool) throws {
        let attributes = CpLiveActivityAttributes(accountName: accountName)
        let state = ActivityContent(state: content, staleDate: content.sentStaleDate(content.activityStaleDate, at: Date()))
        // ActivityKit stamps every start with this phone's clock: each one is recorded, so later
        // local writes are stamped after it and the brain is told it with the token.
        guard forPush else {
            CpLiveStartTimes.record(try Activity.request(attributes: attributes, content: state, pushType: nil).id, at: Date())
            return
        }
        do {
            let activity = try Activity.request(attributes: attributes, content: state, pushType: .token)
            CpLiveStartTimes.record(activity.id, at: Date())
        } catch {
            log.error("Live Activity for push refused (\(error.localizedDescription, privacy: .public)); starting without")
            CpLiveStartTimes.record(try Activity.request(attributes: attributes, content: state, pushType: nil).id, at: Date())
        }
    }

    /// Whether Live Activities are on for Hearth (Settings → Hearth → Live Activities).
    /// `-cpLiveActivitiesOff` (DEBUG) reads as off, for the ChargePoint page's note.
    static var activitiesEnabled: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-cpLiveActivitiesOff") { return false }
        #endif
        return ActivityAuthorizationInfo().areActivitiesEnabled
    }

    #if DEBUG
    /// `-cpLiveFixtureTokenless`: an activity with no update token, not recorded as started here,
    /// for the brain's account: what a push-start leaves on the Simulator (QA-03).
    static func startTokenlessForTest(_ content: CpLiveContent) {
        // Pushed long before the brain's latest answer (a run since left), as after a Leave.
        var content = content
        if ProcessInfo.processInfo.arguments.contains("-cpLiveFixtureOld") {
            content.checkedAt = Date().addingTimeInterval(-86_400)
            content.updatedAt = content.checkedAt
        }
        let attributes = CpLiveActivityAttributes(accountName: CpBrainViewCache.current()?.display.accountName)
        do {
            _ = try Activity.request(attributes: attributes, content: ActivityContent(state: content, staleDate: nil),
                                     pushType: nil)
            log.notice("Fixture: a tokenless activity (\(content.phase.rawValue, privacy: .public)) started")
        } catch {
            log.error("Fixture: tokenless activity refused: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The site of the activity `-cpLiveProbeExtension` starts, to check whether the widget
    /// extension can update it (the Simulator's could not see it, 2026-12-07).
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
        CpPhoneLog.liveActivity("end", reason: "all")
        for activity in Activity<CpLiveActivityAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
}

/// Which cards have had their "kept: no comparable time" line (F-69), so it is said once each.
enum CpLiveTimeUnknownLog {
    private static let seen = OSAllocatedUnfairLock<Set<String>>(initialState: [])

    /// True the first time for `id` in this process.
    static func firstFor(_ id: String) -> Bool { seen.withLock { $0.insert(id).inserted } }
}

/// When this phone first saw each activity (an arrival, a launch that found it), in App Group
/// defaults so a background launch at a push-start counts toward its token grace. Newest few kept.
enum CpLiveFirstSeen {
    private static let key = "cp.liveActivity.firstSeen"
    private static let kept = 8
    private static var defaults: UserDefaults { UserDefaults(suiteName: HaConfigStore.appGroup) ?? .standard }

    /// When `id` was first seen, noting now if never.
    @discardableResult
    static func note(_ id: String, now: Date = Date()) -> Date {
        var times = defaults.dictionary(forKey: key) as? [String: Double] ?? [:]
        if let seen = times[id] { return Date(timeIntervalSince1970: seen) }
        times[id] = now.timeIntervalSince1970
        let newest = times.sorted { $0.value > $1.value }.prefix(kept)
        defaults.set(Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) }), forKey: key)
        return now
    }
}

/// The last time each activity was stamped with by this phone (`write`, `finish`), in App Group
/// defaults (the app and the widget extension both write): a later phone-mode write is stamped
/// after it, so it is never obsolete (`cpLiveLocalStamp`'s `lastStamp`). The newest few are kept.
enum CpLiveLastStamps {
    private static let key = "cp.liveActivity.lastStamps"
    private static let kept = 8
    private static var defaults: UserDefaults { UserDefaults(suiteName: HaConfigStore.appGroup) ?? .standard }

    static func record(_ id: String, _ time: Date) {
        var times = defaults.dictionary(forKey: key) as? [String: Double] ?? [:]
        times[id] = max(times[id] ?? 0, time.timeIntervalSince1970)
        let newest = times.sorted { $0.value > $1.value }.prefix(kept)
        defaults.set(Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) }), forKey: key)
    }

    static func time(_ id: String) -> Date? {
        (defaults.dictionary(forKey: key) as? [String: Double])?[id].map(Date.init(timeIntervalSince1970:))
    }
}

/// When this phone started each of its activities (`Activity.request`), by its own clock, for the
/// push registration (`CpPushRegistration.activityStartedAt`): App Group defaults, the newest few.
enum CpLiveStartTimes {
    private static let key = "cp.liveActivity.startTimes"
    private static let kept = 8
    private static var defaults: UserDefaults { UserDefaults(suiteName: HaConfigStore.appGroup) ?? .standard }

    static func record(_ id: String, at date: Date) {
        var times = defaults.dictionary(forKey: key) as? [String: Double] ?? [:]
        times[id] = date.timeIntervalSince1970
        let newest = times.sorted { $0.value > $1.value }.prefix(kept)
        defaults.set(Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) }), forKey: key)
    }

    static func time(_ id: String) -> Date? {
        (defaults.dictionary(forKey: key) as? [String: Double])?[id].map(Date.init(timeIntervalSince1970:))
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

/// The activity's input: a read to follow, or (brain mode) an answer it must not follow.
private enum CpLiveSource {
    case read(CpLiveRead)
    case markStale
}

/// One stored ChargePoint read, as the activity needs it.
private struct CpLiveRead: Equatable, Sendable {
    let state: CpState
    let origin: String
    let accountName: String?
    /// The stored reading's time: the "Checked" stamp, and the order of updates without a brain time.
    let checkedAt: Date?
    /// Hearth Brain's time for this state (brain mode, brain 0.3.2): the order of updates, and
    /// ActivityKit's timestamp. nil in phone mode and from an older brain.
    let updatedAt: Date?
    /// The offer is at an excluded charger and Auto lets it lapse (brain 0.3.7): every content built
    /// from this read has no Accept, as the brain's push of it. Always false in phone mode.
    var offerExcluded = false
    /// The other port's line (brain 0.3.9, the brain card's `portNote`): every content built from
    /// this read keeps it, as the brain's push of it. Always nil in phone mode.
    var portNote: CpPortNote? = nil
    /// The brain's own read of the session's power (brain 0.3.40, `CpBrainViewRecord.sessionKw`): the
    /// content's `sessionKw` when ChargePoint's reading has none, as the brain's push of it (F-98b).
    /// Always nil in phone mode.
    var sessionKw: Double? = nil
    /// The sign-in lapsed with no good reading since (brain 0.3.40, F-98b), as the brain's push of
    /// this state. Phone mode: the phone's own signed-out state says it.
    var signInLapsed = false
    /// Auto's snooze of the hold failed (F-99a, `cpAutoSnoozeFailed`): brain mode the brain's, phone
    /// mode the phone's own store, the same input the card's "Snooze now" reads.
    var autoSnoozeFailed = false
}

/// The widget extension's last Live Activity attempt, the app's last start attempt, and the last
/// "Check ChargePoint now" runs, in the App Group for the app's Diagnostics.
enum CpLiveDiagnostics {
    private static let key = "cp.liveActivity.extensionRecord"
    private static let startKey = "cp.liveActivity.startRecord"
    private static let checkNowKey = "cp.checkNow.runs"
    private static var defaults: UserDefaults { UserDefaults(suiteName: HaConfigStore.appGroup) ?? .standard }

    static func record(_ record: CpLiveExtensionRecord) { save(record, forKey: key) }

    static func load() -> CpLiveExtensionRecord? { decode(forKey: key) }

    static func recordStart(_ record: CpLiveStartRecord) { save(record, forKey: startKey) }

    static func loadStart() -> CpLiveStartRecord? { decode(forKey: startKey) }

    /// Adds one run: newest first, the last `CP_CHECK_NOW_RUNS_KEPT` kept.
    static func recordCheckNow(_ run: CpCheckNowRun) {
        save(cpCheckNowRuns(adding: run, to: loadCheckNowRuns()), forKey: checkNowKey)
    }

    static func loadCheckNowRuns() -> [CpCheckNowRun] { decode(forKey: checkNowKey) ?? [] }

    private static func save<T: Encodable>(_ record: T, forKey key: String) {
        do { defaults.set(try JSONEncoder().encode(record), forKey: key) }
        catch { Logger(subsystem: "com.rohit.hearth", category: "cp-live-activity")
            .error("Live Activity record \(key, privacy: .public) not saved: \(error.localizedDescription, privacy: .public)") }
    }

    private static func decode<T: Decodable>(forKey key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)   // unreadable: none recorded
    }
}

extension ActivityUIDismissalPolicy {
    /// The app's mapping of HearthKit's end rule (`cpLiveEndDismissal`).
    init(_ dismissal: CpLiveEndDismissal) {
        switch dismissal {
        case .immediate: self = .immediate
        }
    }
}
