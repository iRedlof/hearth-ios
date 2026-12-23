import Foundation
import HearthCore

// What the brain pushes, and when (Phase 3b plan, B7). Only during a run, only to the run's
// phone, and only from state the runtime already read: nothing here calls ChargePoint.
//
// - The run's phone is the one that started it (`RunRecord.deviceId`). A run started off the
//   phone (the dashboard, Auto) goes to the phone that last sent a brain command, else the one
//   that registered last (`PushBook.offPhoneTarget`), pinned for the run. A new install
//   registering never takes it from the phone in the owner's hand.
// - The Live Activity follows the iPhone's own rules (`cpLiveDecide` against what was last
//   pushed): content from `cpLiveContent` of the brain's phone view, the keys carrying the
//   phone's brain origin (`CpBrainKeyOrigin`). Its own activity is updated; a run the phone did
//   not start is pushed to start once. A change of the "Checked" time alone waits
//   `PushPolicy.refreshAfter`.
// - The run's end sends one `end`, which leaves the Lock Screen at once (F-68), the charging-
//   complete card as its final frame when the run reached it.
// - Alerts follow the owner's alert settings (`cpAlertAllowed`); an offer rides on the Live
//   Activity when the phone has one (`cpOfferAlertRoute`), else it is an alert push.

/// What the run's phone was last pushed, for one run.
struct PushTrack: Sendable, Equatable {
    /// The run (its start) and the phone these belong to.
    var run: Date?
    var device: String?
    /// The Live Activity content last pushed, and when.
    var shown: CpLiveContent?
    var shownAt: Date?
    /// The phone's activity tokens `shown` was pushed to: a new token is a new activity, shown nothing.
    var shownTokens: [String] = []
    /// Push-to-start was sent for this run.
    var startSent = false
    /// The run was given another phone (its own was gone): that phone's activity is pushed to
    /// start, as for a run started off the phone.
    var retied = false
    /// The waitlist phase of the run's last reading (for "Charging done").
    var lastPhase: String?
    /// "Charging done" was told for this run (once a session, whichever way it ended, QA-07).
    var doneChargingTold = false
    /// What the readings say of the plug since the car last charged (`tellChargingDone`'s words).
    var plug = PlugState.unknown

    /// Unknown while charging (a session that then vanishes may have been unplugged); plugged in
    /// while ChargePoint waits for the car to leave (`PENDING_PLUG_OUT`, `OVER_STAYED`); unplugged
    /// at its "still here?" after an unplug (`DIB_PLUG_OUT`).
    enum PlugState: Sendable, Equatable { case unknown, plugged, unplugged }
    /// An offer alert routed to the Live Activity, for the next update to carry.
    var offerAlert: CpAlertContent?
    /// The Live Activity push last queued (update or start); a result for an older one is stale.
    var generation = 0
    /// An `end` was queued, and nothing since: a second one would be a double end.
    var endSent = false
    /// Something was queued for the run's phone during this run.
    var told = false
    /// The Live Activity push last journaled as skipped for want of a token (its reason and phase):
    /// one line per run state, never a line per reading.
    var skipLogged: String?

    /// Whether anything was sent to the phone's activity for this run.
    var pushedActivity: Bool { shown != nil || startSent }
}

extension AccountRuntime {
    // MARK: - Hooks

    /// A reading for the run (before its end rules): "Charging done" when the session just
    /// reached `PENDING_PLUG_OUT`, as the iPhone says it on every charge.
    func pushAfterReading(_ identity: CpObservedIdentity) async {
        guard let record = runRecord else { return }
        trackRun(record)
        let previous = pushTrack.lastPhase
        pushTrack.lastPhase = identity.phase
        if identity.phase == "DIB_PLUG_OUT" {
            pushTrack.plug = .unplugged
        } else if Self.waitsForCarToLeave.contains(identity.phase) {
            pushTrack.plug = .plugged
        } else if Self.charging(identity) {
            pushTrack.plug = .unknown
        }
        guard cpDoneChargingReached(previousPhase: previous, phase: identity.phase) else { return }
        await tellChargingDone(identity)
    }

    /// Brings the run's Live Activity in line with the phone view (after each reading and each
    /// command). Nothing without a run.
    /// `force`: a phone command just ended: its activity gets the brain's state now, even unchanged,
    /// with a new brain time, so the phone's own working step on it is replaced.
    func pushRunState(force: Bool = false) async {
        // Signed out for a moment (a session ChargePoint ended, being signed in again) is not the
        // run's end: the activity keeps its last content until the next good reading. A live
        // session is the one exception (F-98a): its content, from the last reading and marked
        // `signInLapsed`, is pushed once (then only on a change), so the card says so.
        guard let record = runRecord else { return }
        // F-98b: the sign-in is lapsed as this push sees it: the warning stays until a good read, and
        // the last good read's time is kept (run.json) so the cap counts from it after a restart too.
        if !session.isLive, let lapsedView = phoneView(at: clock.now()), lapsedView.liveContent?.signInLapsed == true {
            signInLapsedSinceRead = true
            if record.lapseCheckedAt == nil, pushTrack.shown != nil { // a card shows: its lapse is timed
                let since = lapsedView.observedAt
                _ = await keepRecord(started: record.startedAt) { $0.with(lapseCheckedAt: since) }
            }
        }
        // Restarted while lapsed: no reading to draw from, but the kept last good read still ends the card at the cap.
        if !session.isLive, phoneView(at: clock.now()) == nil, let since = runRecord?.lapseCheckedAt {
            await endLapsedAfterRestart(since: since)
            return
        }
        let lapsed = phoneView(at: clock.now())?.signInLapsed == true
        if !session.isLive, phoneView(at: clock.now())?.liveContent?.signInLapsed != true { return }
        guard let device = await runPushDevice(record) else { return }
        await applyPushOutcomes()
        // Never brought back on old numbers (F-98b): a lost activity waits for a good reading.
        if !lapsed { await restoreLostActivity(record, on: device) }
        let now = clock.now()
        // A new activity token (the phone replaced its activity, or the one started by push sent its
        // token) has been sent nothing yet: it gets the state now, not at the next change. Any
        // activity this run has not pushed to yet gets a new brain time (`LiveRevision.bump`):
        // ActivityKit stamps the phone's own start with the phone's clock, and drops a push older
        // than that as obsolete.
        let freshActivity = !device.activityTokens.isEmpty && device.activityTokens != pushTrack.shownTokens
        let newToken = pushTrack.shown != nil && freshActivity
        guard let view = phoneView(at: now) else { return }
        let pending = pushTrack.offerAlert
        pushTrack.offerAlert = nil
        let origin = liveOrigin(scope: device.scope)
        var action = cpLiveDecide(view.state, origin: origin, current: pushTrack.shown,
                                  canStart: true, offerAlert: pending != nil, checkedAt: view.observedAt,
                                  updatedAt: view.updatedAt, offerExcluded: view.offerExcluded,
                                  portNote: view.display.portNote, sessionKw: view.sessionKw,
                                  signInLapsed: view.signInLapsed,
                                  autoSnoozeFailed: view.autoSnoozeFailed, now: now)
        if newToken || force, action == .none,
           let content = cpLiveContent(view.state, origin: origin, checkedAt: view.observedAt, updatedAt: view.updatedAt,
                                       offerExcluded: view.offerExcluded, portNote: view.display.portNote,
                                       sessionKw: view.sessionKw, signInLapsed: view.signInLapsed,
                                  autoSnoozeFailed: view.autoSnoozeFailed, now: now) {
            action = .update(content, alert: false)
        }
        // A new activity, and any push that carries an alert, get a new time: an alert equal to the
        // phone's own update of the same state could be dropped as obsolete, and the offer with it.
        if freshActivity || force || Self.carriesAlert(action) {
            action = restamped(action, at: now, after: freshActivity ? device.activityStartedAt : nil)
        }
        var carried = false
        switch action {
        case .none:
            break
        case .start(let content):
            let byPush = LivePushStartPolicy.startsByPush(source: record.source, retied: pushTrack.retied,
                                                          via: runStartVia?.run == record.startedAt ? runStartVia?.via : nil,
                                                          startedAt: record.startedAt, now: now)
            if !device.activityTokens.isEmpty {
                await send(.liveUpdate(content, alert: nil, urgent: true), to: device, showing: content, at: now)
            } else if byPush, device.pushToStartToken != nil, !pushTrack.startSent {
                // The phone did not start this run, or cannot (a widget's Join, the app in the
                // background), or its token has not come: its activity is started by push (once).
                pushTrack.startSent = true
                await send(.liveStart(content, accountName: view.display.accountName), to: device, showing: content, at: now)
            } else if byPush, !pushTrack.startSent {
                // The brain would start it by push but the phone holds no push-to-start token
                // (QA-02): said once per state, so the gap is never silent. Before `byPush` (a run
                // the phone started, within `tokenGrace`) the phone's own activity may still come:
                // nothing is said. An activity started by push whose token never comes is the
                // update branch's "no activity token" (QA-03).
                journalLiveSkip("no push-to-start token", push: "liveStart", content: content, device: device)
            }
        case .update(let content, let alert):
            let wanted = alert || newToken || force || !onlyCheckedChanged(content, at: now)
            if wanted, device.activityTokens.isEmpty {
                journalLiveSkip("no activity token", push: "liveUpdate", content: content, device: device)
            }
            guard !device.activityTokens.isEmpty, wanted else { break }
            carried = alert
            // Priority 10 for anything the owner sees change (the place in line, Auto, a snooze
            // left, a phase); 5 when only the "Checked" time moved, or only a live session's
            // numbers (every 2.5 min while charging, 0.3.15), which can wait for the device and
            // leave the budget to the changes that matter (Apple: mix 5 and 10; Info.plist asks for
            // the frequent-updates budget).
            let numbersOnly = onlyNumbersDiffer(content)
            let urgent = alert || newToken || force || !(onlyCheckedDiffers(content) || numbersOnly)
            // The journal's word for a priority-5 update: the session's numbers, or the "Checked" time.
            let why = urgent ? nil : numbersOnly && !onlyCheckedDiffers(content)
                ? (content.phase == .inLine ? "level counts changed" : "charging numbers changed") : "checked time"
            await send(.liveUpdate(content, alert: alert ? pending : nil, urgent: urgent), to: device, showing: content,
                       at: now, why: why)
        case .end(let final):
            if view.signInLapsed, pushTrack.shown != nil {
                // F-98b: 60 min lapsed with no good reading; the card goes now (F-68), never kept on old numbers.
                await log.warning("The sign-in has been lapsed \(Int(CP_LIVE_LAPSE_CAP_SECONDS / 60)) min with no good "
                    + "reading: the Live Activity ends")
                // Ended: a restart has nothing left to end for this lapse.
                _ = await keepRecord(started: record.startedAt) { $0.with(lapseCheckedAt: nil) }
            }
            if let shown = pushTrack.shown {
                if device.activityTokens.isEmpty {
                    await oweEnd(final ?? shown, complete: final != nil, record: record, device: device)
                } else {
                    await sendEnd(final ?? shown, complete: final != nil, to: device.deviceId)
                }
            }
            pushTrack.shown = nil
        }
        // An offer the activity could not carry is never lost: it is the alert push.
        if let pending, !carried { await tell(.alert(pending, timeSensitive: true), device.deviceId) }
        await keepLiveStamp(record, at: now)
    }

    /// F-98b after a restart: the sign-in has stayed lapsed, with no good reading since `since` (the
    /// last good read, kept in run.json), and the brain has no reading to draw: at the cap the run's
    /// activity is ended (F-68: at once), once, and the kept time is cleared, so a second restart
    /// never sends another end (to a newer activity).
    private func endLapsedAfterRestart(since: Date) async {
        let now = clock.now()
        guard now.timeIntervalSince(since) >= CP_LIVE_LAPSE_CAP_SECONDS, !pushTrack.endSent,
              let record = runRecord, record.livePushed, let device = await runPushDevice(record),
              !device.activityTokens.isEmpty else { return }
        var content = CpLiveContent(phase: .charging, word: "Charging", site: settings.location?.title ?? "ChargePoint",
                                    autoOn: false, checkedAt: since)
        content.signInLapsed = true
        await log.warning("The sign-in has been lapsed \(Int(CP_LIVE_LAPSE_CAP_SECONDS / 60)) min with no good "
            + "reading: the Live Activity ends")
        await sendEnd(content, complete: false, to: device.deviceId)
        _ = await keepRecord(started: record.startedAt) { $0.with(lapseCheckedAt: nil) }
    }

    /// The Live Activity's time, kept in run.json when it runs ahead of the clock (a bump, or two
    /// states in one second), so a restart never reuses it (`LiveRevision.restore`). A time at or
    /// behind the clock needs no keeping: the clock after a restart is later.
    private func keepLiveStamp(_ record: RunRecord, at now: Date) async {
        guard let at = liveRevision.at, at.timeIntervalSince1970 > now.timeIntervalSince1970.rounded(.down),
              at != record.liveStampedAt else { return }
        _ = await keepRecord(started: record.startedAt) { $0.with(liveStampedAt: at) }
    }

    /// QA-08: the phone had an activity this run pushed to, and has lost it while the run goes on
    /// (an app update ends an app's Live Activities; so may iOS): its registration with no activity
    /// token has stood `LiveRestorePolicy.grace`. It is started again by push at this push (`cpLiveDecide`
    /// with nothing shown), once a run (`RunRecord.liveRestored`, kept first, so a restart never
    /// brings back one the owner swiped away; not kept: not restored now, tried at the next push).
    private func restoreLostActivity(_ record: RunRecord, on device: PushDevice) async {
        guard device.activityTokens.isEmpty, !pushTrack.shownTokens.isEmpty, pushTrack.shown != nil,
              !record.liveRestored,
              LiveRestorePolicy.restores(await pushes.activityLoss(of: device.deviceId), now: clock.now())
        else { return }
        var first = false
        let kept = await keepRecord(started: record.startedAt) { current in
            first = !current.liveRestored
            return current.restoringLive()
        }
        guard kept, first else { return }
        pushTrack.shown = nil
        pushTrack.shownAt = nil
        pushTrack.shownTokens = []
        pushTrack.startSent = false
        await log.info("The run's Live Activity is gone from \(device.label); starting it again by push")
    }

    static func carriesAlert(_ action: CpLiveAction) -> Bool {
        if case .update(_, alert: true) = action { return true }
        return false
    }

    /// The run is ending: one `end` for the activity this run pushed to, gone from the Lock Screen at
    /// once (F-68); its final frame is the Complete card when the run reached it. Called before the
    /// run is gone.
    func pushRunEnded() async {
        guard let record = runRecord, let device = await runPushDevice(record) else { return }
        defer { pushTrack = PushTrack() }
        guard !pushTrack.endSent else { return }
        // A phone with no activity token is owed the end only for an activity this run pushed to (a
        // push-started one whose token has not come, QA-49); with none, there is nothing to end.
        guard !device.activityTokens.isEmpty || pushTrack.pushedActivity || record.livePushed else { return }
        let latest = phoneView(at: clock.now()).flatMap {
            cpLiveContent($0.state, checkedAt: $0.observedAt, updatedAt: $0.updatedAt, offerExcluded: $0.offerExcluded,
                          portNote: $0.display.portNote, sessionKw: $0.sessionKw, signInLapsed: $0.signInLapsed,
                          autoSnoozeFailed: $0.autoSnoozeFailed)
        }
        let final = [latest, pushTrack.shown].compactMap { $0 }.first { $0.phase == .done }
        guard let content = final ?? pushTrack.shown ?? latest else { return }
        if device.activityTokens.isEmpty {
            await oweEnd(content, complete: final != nil, record: record, device: device)
        } else {
            await sendEnd(content, complete: final != nil, to: device.deviceId)
        }
    }

    /// Tells the run's phone `alert` (already allowed by the owner's settings): on its Live
    /// Activity's next update when it is an offer and the phone has one, else as an alert push.
    func pushAlert(_ alert: CpAlert, _ content: CpAlertContent) async {
        guard let record = runRecord, let device = await runPushDevice(record) else { return }
        switch cpOfferAlertRoute(alert, allowed: true, activityCanAlert: !device.activityTokens.isEmpty) {
        case .activity: pushTrack.offerAlert = content
        case .notification: await tell(.alert(content, timeSensitive: Self.timeSensitive(alert)), device.deviceId)
        case .none: break
        }
    }

    /// Tells the run's phone a note that is always sent (the run's lifecycle, `BrainLineAlert`):
    /// an alert push, time-sensitive, as Android posts it on its urgent channel.
    func pushNotice(_ content: CpAlertContent, onResult: (@Sendable (Bool) async -> Void)? = nil) async {
        guard let record = runRecord, let device = await runPushDevice(record) else { return }
        await tell(.alert(content, timeSensitive: true), device.deviceId, onResult: onResult)
    }

    /// The phone an account's own notice goes to: the run's, else the one the owner uses.
    func noticeDevice() async -> PushDevice? {
        guard let record = runRecord else { return await pushes.offPhoneDevice() }
        return await runPushDevice(record)
    }

    /// A Join from a phone the run is not tied to: the run is that phone's now. Another phone the
    /// run was pushing to has its activity ended at once, and is told why; the phone the run was
    /// already pushing to (a dashboard run) is only tied to it by id.
    func takeOver(_ record: RunRecord, by phone: String) async {
        let old = await runPushDevice(record)
        let moved = old.map { $0.deviceId != phone } ?? false
        // Only a phone the run actually pushed to is told, and only while the owner gets alerts.
        if let old, moved, pushTrack.told {
            if let shown = pushTrack.shown, !old.activityTokens.isEmpty {
                await sendEnd(shown, complete: false, to: old.deviceId)
            }
            if settings.alerts.anyOn {
                await pushes.enqueue(.alert(Self.runMoved, timeSensitive: false), for: old.deviceId)
            }
        }
        if old?.deviceId != phone { pushTrack = PushTrack() }
        guard await keepRecord(started: record.startedAt, { $0.taken(by: phone) }) else { return }
        await log.info(moved ? "The run is \(PushDevice.label(phone))'s now: it sent a Join"
                             : "The run is tied to \(PushDevice.label(phone)), which sent a Join")
    }

    /// The phone `installId` left this account: a run tied to it has its Live Activity ended on
    /// it (dismissed at once), and the account's push book forgets it (`PushCenter.forgetDevice`),
    /// so nothing of this account reaches it any more. The run goes on, off the phone.
    public func forgetPhone(_ installId: String) async {
        let id = installId.lowercased()
        var ending: CpLiveContent?
        if let record = runRecord, (pushTrack.device ?? record.deviceId) == id {
            if !pushTrack.endSent { ending = pushTrack.shown.map { endingContent($0) } }
            pushTrack = PushTrack(run: record.startedAt)
        }
        await pushes.forgetDevice(id, ending: ending)
    }

    /// `phone` registered with another account (QA-48): this one no longer pushes to it
    /// (`PushCenter.release`), and a run tied to it goes on, off the phone. Whether it held any.
    func releasePhone(to phone: PushDevice) async -> Bool {
        let gone = await pushes.release(to: phone)
        if let record = runRecord, let tied = pushTrack.device ?? record.deviceId, gone.contains(tied) {
            pushTrack = PushTrack(run: record.startedAt)
        }
        return !gone.isEmpty
    }

    // MARK: - Helpers

    /// ChargePoint's phases while it waits for a charged car to leave (HearthCore's move states).
    static let waitsForCarToLeave: Set<String> = [CP_DONE_CHARGING_PHASE, "OVER_STAYED"]

    static let runMoved = CpAlertContent(title: "ChargePoint run moved",
                                         body: "Another iPhone took over this run.", id: "cp.runMoved")

    /// Alerts that break through Focus: the owner has to act on them soon.
    static func timeSensitive(_ alert: CpAlert) -> Bool {
        switch alert {
        case .accepted, .snoozed, .done: false
        case .offer, .secondOffer, .driveNow, .failed, .signedOut, .doneCharging, .pluggedIn: true
        }
    }

    /// The charger and the time an alert names (`cpAlertContent`'s `who` and `by`).
    func alertSubjects(_ identity: CpObservedIdentity?) -> (who: String, by: String) {
        let who = spot?.offerCharger.map(cpChargerShort).flatMap { $0.isEmpty ? nil : $0 } ?? "your charger"
        let by = identity?.deadlineMs.map { ActionAlerts.clockTime(Self.date(ms: $0), in: config.timeZone) }
            ?? CP_ALERT_UNKNOWN_DEADLINE
        return (who, by)
    }

    /// Starts a fresh track when the run (or its phone) changed.
    private func trackRun(_ record: RunRecord) {
        let otherPhone = record.deviceId != nil && pushTrack.device != nil && record.deviceId != pushTrack.device
        if pushTrack.run != record.startedAt || otherPhone { pushTrack = PushTrack(run: record.startedAt) }
    }

    /// The run's phone: the one it is tied to (`RunRecord.deviceId`, kept in run.json, so a
    /// restart or a newer phone never moves the run's pushes). A run with no phone yet (started
    /// off the phone before any registered) or whose phone is gone (reinstalled, unregistered,
    /// its tokens refused) is given the off-phone choice and tied to it. An iPhone run from
    /// before 0.2.5, with no phone named, has none.
    private func runPushDevice(_ record: RunRecord) async -> PushDevice? {
        trackRun(record)
        let tied = pushTrack.device ?? record.deviceId
        if let tied, let device = await pushes.device(tied) {
            pushTrack.device = tied
            return device
        }
        guard tied != nil || record.source != BrainRequestSource.iphone.rawValue,
              let chosen = await pushes.offPhoneDevice() else { return nil }
        if tied != nil { pushTrack = PushTrack(run: record.startedAt, retied: true) }
        pushTrack.device = chosen.deviceId
        guard await keepRecord(started: record.startedAt, { $0.tied(to: chosen.deviceId) }) else { return chosen }
        let gone = tied.map { "\(PushDevice.label($0)) is no longer registered; " } ?? ""
        await log.info("\(gone)The run's pushes go to \(chosen.label), \(Self.whyChosen(chosen))")
        return chosen
    }

    /// The snapshot's `push`: its target the run's phone during a run (as `runPushDevice` gives
    /// it, without choosing), else where a run started off the phone would go.
    func pushStatus() async -> PushStatus {
        guard let record = runRecord else { return await pushes.status(.offPhone) }
        if let id = record.deviceId {
            let tied = await pushes.status(.device(id))
            // A phone that is gone is replaced at the next push (`runPushDevice`): show that one.
            return tied.target == nil ? await pushes.status(.offPhone) : tied
        }
        return await pushes.status(record.source == BrainRequestSource.iphone.rawValue ? .nobody : .offPhone)
    }

    /// The results of the Live Activity pushes sent for this run: one that did not reach the phone
    /// (refused, or skipped with no key or token) is not shown, so the next reading sends it again.
    private func applyPushOutcomes() async {
        for outcome in await pushes.takeOutcomes() where !outcome.ok {
            guard outcome.ticket.run == pushTrack.run, outcome.ticket.generation == pushTrack.generation else { continue }
            pushTrack.shown = nil
            pushTrack.shownAt = nil
            // Nothing reached the activity: the next push is its first again, with a new time.
            pushTrack.shownTokens = []
            if outcome.kind == PushMessage.startKind { pushTrack.startSent = false }
        }
    }

    /// An end due with no activity token to send it to (a push-started activity whose token has not
    /// come, QA-49): said once, and owed to that install until it registers a token
    /// (`PushCenter.payOwedEnd`), at most 8 h.
    private func oweEnd(_ content: CpLiveContent, complete: Bool, record: RunRecord, device: PushDevice) async {
        guard !pushTrack.endSent else { return }
        pushTrack.endSent = true
        journalLiveSkip("no activity token", push: "liveEnd", content: content, device: device)
        // Stamped now (`endingContent`): the end keeps this brain time when it is paid later.
        await pushes.oweEnd(OwedLiveEnd(deviceId: device.deviceId, content: endingContent(content), complete: complete,
                                        at: clock.now()))
        await log.info("Live Activity end owed to \(device.label): its activity token has not come")
    }

    /// Queues an `end`, unless one was queued with nothing since.
    private func sendEnd(_ content: CpLiveContent, complete: Bool, to deviceId: String) async {
        guard !pushTrack.endSent else { return }
        pushTrack.endSent = true
        await tell(.liveEnd(endingContent(content), complete: complete), deviceId)
    }

    /// The update or start for an activity this run has not pushed to, or one with an alert, with
    /// a new brain time (later than the phone's start of it, `startedAt`, when known).
    private func restamped(_ action: CpLiveAction, at now: Date, after startedAt: Date?) -> CpLiveAction {
        func stamped(_ content: CpLiveContent) -> CpLiveContent {
            var copy = content
            copy.updatedAt = liveRevision.bump(at: now, after: startedAt)
            return copy
        }
        switch action {
        case .start(let content): return .start(stamped(content))
        case .update(let content, let alert): return .update(stamped(content), alert: alert)
        case .none, .end: return action
        }
    }

    /// The content an `end` leaves, with a new brain time: later than every update before it, so
    /// ActivityKit never drops the end as older than what the phone last showed.
    private func endingContent(_ content: CpLiveContent) -> CpLiveContent {
        var ending = content
        ending.updatedAt = endStamp(at: clock.now())
        return ending
    }

    /// Queues `message` for the run's phone.
    private func tell(_ message: PushMessage, _ deviceId: String, ticket: PushTicket? = nil, why: String? = nil,
                      onResult: (@Sendable (Bool) async -> Void)? = nil) async {
        pushTrack.told = true
        await pushes.enqueue(message, for: deviceId, ticket: ticket, why: why, onResult: onResult)
    }

    /// A Live Activity push the run wanted but the phone has no token for: one journal line per
    /// reason and phase (`PushTrack.skipLogged`), so the gap shows in the timeline without a flood.
    private func journalLiveSkip(_ reason: String, push: String, content: CpLiveContent, device: PushDevice) {
        let key = "\(reason)|\(content.phase.rawValue)"
        guard pushTrack.skipLogged != key else { return }
        pushTrack.skipLogged = key
        journal.log(JournalEntry(t: clock.now(), kind: .push).with {
            $0.push = push
            $0.outcome = "skipped"
            $0.note = reason
            $0.why = "the phone holds no token for it"
            $0.device = PushDevice.shortId(device.deviceId)
            $0.phase = content.phase.rawValue
            $0.position = content.place
            $0.priority = 10
        })
    }

    /// The keys' origin, as the phone's own card gives them in brain mode
    /// (`CpBrainCard.keyOrigin`): the phone's scope and the snapshot's target, decoded exactly as
    /// the phone decodes it; empty with nothing actionable.
    private func liveOrigin(scope: String) -> String {
        guard let target = currentTarget(),
              let data = try? JSONEncoder().encode(TargetJSON(target: target)),
              let shown = try? JSONDecoder().decode(HaBrainTarget.self, from: data) else { return "" }
        return CpBrainKeyOrigin(scope: scope, target: shown).encoded ?? ""
    }

    /// Only the "Checked" time differs from what was pushed, and the last push is recent.
    private func onlyCheckedChanged(_ content: CpLiveContent, at now: Date) -> Bool {
        let recent = pushTrack.shownAt.map { now.timeIntervalSince($0) < PushPolicy.refreshAfter } ?? false
        return onlyCheckedDiffers(content) && recent
    }

    /// Only numbers and the "Checked" time differ from what was pushed: charging before and now,
    /// the session's numbers (kWh, its power and length (QA-73), its speed line, not its slowdown);
    /// or in line before and now, the levels' plug counts (QA-73). A quiet update either way.
    private func onlyNumbersDiffer(_ content: CpLiveContent) -> Bool {
        Self.onlyNumbersDiffer(shown: pushTrack.shown, content)
    }

    /// `onlyNumbersDiffer`'s rule, from what was pushed (`shown`) to `content`.
    static func onlyNumbersDiffer(shown pushed: CpLiveContent?, _ content: CpLiveContent) -> Bool {
        guard var shown = pushed, shown.phase == content.phase else { return false }
        shown.checkedAt = content.checkedAt
        switch content.phase {
        case .charging:
            shown.kwh = content.kwh
            shown.sessionKw = content.sessionKw
            shown.sessionMinutes = content.sessionMinutes
            // `canStop` is NOT a number: Stop ↔ Open app is a key change, sent at once (F-99a).
            // A slowdown, or not drawing power (F-66), turning on or off is no mere number: it stays urgent.
            if shown.portNote?.slowed == content.portNote?.slowed,
               shown.portNote?.notDrawing == content.portNote?.notDrawing {
                shown.portNote = content.portNote
            }
        case .inLine:
            // The same levels, their counts moved (a level appearing or going is a visible change).
            guard shown.floors?.map(\.level) == content.floors?.map(\.level) else { return false }
            shown.floors = content.floors
        default:
            return false
        }
        return shown.showsSame(as: content)
    }

    /// What the owner sees is what was pushed, apart from the "Checked" time (and the brain time).
    private func onlyCheckedDiffers(_ content: CpLiveContent) -> Bool {
        guard var shown = pushTrack.shown else { return false }
        shown.checkedAt = content.checkedAt
        return shown.showsSame(as: content)
    }

    /// Queues a Live Activity update or start, with a ticket for its result
    /// (`applyPushOutcomes`). It counts as shown until a result says it did not reach the phone.
    private func send(_ message: PushMessage, to device: PushDevice, showing content: CpLiveContent, at now: Date,
                      why: String? = nil) async {
        pushTrack.generation += 1
        pushTrack.endSent = false
        pushTrack.skipLogged = nil
        let ticket = pushTrack.run.map { PushTicket(run: $0, generation: pushTrack.generation) }
        await tell(message, device.deviceId, ticket: ticket, why: why)
        // Kept in run.json: an end due after a restart is still owed (QA-49).
        if let record = runRecord, !record.livePushed {
            _ = await keepRecord(started: record.startedAt) { $0.pushingLive() }
        }
        pushTrack.shown = content
        pushTrack.shownAt = now
        pushTrack.shownTokens = device.activityTokens
    }
}
