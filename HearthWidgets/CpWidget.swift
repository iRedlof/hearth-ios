import WidgetKit
import SwiftUI
import os
import HearthKit

// The ChargePoint widget: its entry, provider, widget and push handler (moved out of
// HearthWidgetBundle.swift unchanged, so the tap matrix's scoped gate can name the ChargePoint code by file).

/// The ChargePoint widget's timeline decisions, for Diagnostics and Console (no account data).
private let cpTimelineLog = Logger(subsystem: "com.rohit.hearth", category: "CpTimeline")

// MARK: - ChargePoint

struct CpEntry: TimelineEntry {
    let date: Date
    let snap: CpSnapshot
    /// A key's open confirm step, drawn in place of the card until it runs out (`CpPendingConfirm`).
    var confirm: CpPendingConfirm? = nil
    /// Its choice's phase once sent (loading, failed); nil while it asks.
    var confirmPhase: CpConfirmSendPhase? = nil
    /// WidgetKit's placeholder: drawn as the skeleton (`BeaconPlaceholderSkeleton`, F-75).
    var isPlaceholder = false
    /// The command running at `date`, from its state (`cpRunningCommand`, QA-73): its key alone.
    var running: String? = nil
    /// The state and facts its snapshot was drawn from, read when the entry was made (QA-73 PR 5):
    /// with them the entry draws as the one card (`CpWidgetEntryBody`); nil: the Beacon card.
    var stage: CpWidgetCardStage? = nil
}

struct CpProvider: TimelineProvider {
    func placeholder(in context: Context) -> CpEntry { CpEntry(date: .now, snap: .sample, isPlaceholder: true) }
    func getSnapshot(in context: Context, completion: @escaping (CpEntry) -> Void) {
        if context.isPreview {
            // The gallery's sample is an offer, drawn as the one card like every run state.
            let sample = CpWidgetCardStage.sample(now: .now)
            completion(CpEntry(date: .now, snap: sample.snap, stage: sample.stage))
            return
        }
        nonisolated(unsafe) let completion = completion
        #if DEBUG
        if let staged = CpWidgetStageSeam.entries(now: .now).first { completion(staged); return }
        #endif
        Task {
            let fetched = await CpProvider.fetchReporting(advanceAuto: false)
            completion(CpEntry(date: .now, snap: fetched.snap,
                               running: CpProvider.runningCommand(at: .now), stage: fetched.stage))
        }
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<CpEntry>) -> Void) {
        nonisolated(unsafe) let completion = completion
        // When WidgetKit asked: the draw spends the reload hints left before it, not those left
        // while its brain reads run (they asked for the next draw).
        let askedAt = Date()
        cpTimelineLog.notice("timeline asked")
        CpWidgetPushStore.noteDrawn()
        #if DEBUG
        if let seeded = CpWidgetStageSeam.timeline(now: askedAt) { completion(seeded); return }   // QA-73's harness
        #endif
        // F-103: WidgetKit reloads after a blank tap's intent too; that reload reads nothing.
        let afterBlankTap = CpWidgetBlankTapStore.spend(now: askedAt)
        Task {
            let confirm = await CpProvider.confirmTimeline()
            if let drawn = confirm.drawn {
                CpWidgetBlankTapStore.nextReadAt = drawn.reload
                completion(drawn.timeline)
                CpPhoneLog.drawn(askedAt: askedAt, state: CpPhoneDiagnosticWords.stateKind(nil, confirm: true),
                                 nextReload: drawn.reload, closing: confirm.closing)
                return
            }
            if afterBlankTap, let kept = CpCardSource.keptEntry(now: .now),
               let next = CpWidgetBlankTap.nextRead(after: .now, due: CpWidgetBlankTapStore.nextReadAt) {
                // The kept card again, with no ChargePoint or brain read. The next reload comes soon
                // (`CpWidgetBlankTap.nextRead`): a brain push WidgetKit folded into this reload is
                // read then, never lost to the stray tap (#284 review).
                let reload = min(CpProvider.nextReload(), next)
                CpWidgetBlankTapStore.nextReadAt = reload
                let entries = [CpEntry(date: .now, snap: kept.snap,
                                       running: CpProvider.runningCommand(at: .now), stage: kept.stage)]
                    + CpProvider.laterEntries()
                completion(Timeline(entries: entries, policy: .after(reload)))
                cpTimelineLog.notice("timeline: after a blank tap, the kept card")
                CpPhoneLog.drawn(askedAt: askedAt, state: CpPhoneDiagnosticWords.stateKind(kept.stage?.state, unread: false),
                                 nextReload: reload, closing: confirm.closing)
                return
            }
            let (snap, unread, stage) = await CpProvider.fetchReporting()   // one read, never while it draws
            let entries = [CpEntry(date: .now, snap: snap,
                                   running: CpProvider.runningCommand(at: .now), stage: stage)] + CpProvider.laterEntries()
            // A card that could not be read is read again soon, not at the idle pace (QA-09).
            let reload = unread
                ? CpBrainModeResolve.reloadAfterFailure(now: .now, scope: CpBrainModeCache.signedInScope,
                                                        backoff: CpBrainModeCache.currentProbeBackoff,
                                                        nextReload: CpProvider.nextReload())
                : CpProvider.nextReload()
            CpWidgetBlankTapStore.nextReadAt = reload
            completion(Timeline(entries: entries, policy: .after(reload)))
            // After the timeline is handed over, never before: the draw's diagnostics. The app
            // uploads them (foreground, background refresh); the extension, killed at about
            // 30 MB, never does.
            // A step that closed onto the card: this draw is its close (`confirm.done`, F-96).
            CpPhoneLog.drawn(askedAt: askedAt,
                             state: CpPhoneDiagnosticWords.stateKind(stage?.state, unread: unread),
                             nextReload: reload, closing: confirm.closing)
        }
    }

    /// The command running on the card at `date` (`cpRunningCommand`), from its state (QA-73).
    static func runningCommand(at date: Date) -> String? {
        #if DEBUG
        if ParityCatalog.activeWidgetID(prefix: "chargepoint") != nil { return nil }
        #endif
        return CpCardSource.runningCommand(now: date)
    }

    /// A key's step is open (`CpPendingConfirmStore`): it is drawn at once, with no ChargePoint or
    /// Hearth Brain read first, and the card it covered comes back at its expiry; the reload asked
    /// for then reads the card afresh. A step whose captured target is no longer the kept card's
    /// (the card changed under it) is closed. `drawn` nil when no step is open on the widget;
    /// `closing`: the confirm run this draw no longer shows loading (its close, F-96), if any.
    private static func confirmTimeline(now: Date = .now) async
        -> (drawn: (timeline: Timeline<CpEntry>, reload: Date)?, closing: CpConfirmClosing?) {
        #if DEBUG
        if ParityCatalog.activeWidgetID(prefix: "chargepoint") != nil { return (nil, nil) }
        #endif
        // A step loading for a while reads the brain first: the read settles its feedback (done
        // closes the step; a failure shows on it) should the brain's push or the phone's wait not.
        let loading = CpPendingConfirmStore.load(.widget)?.sending
        if let loading, now.timeIntervalSince(loading.startedAt) >= cpConfirmSendFreshSeconds {
            _ = await fetch()
        }
        let kept = CpCardSource.keptEntry(now: now)   // the card and its stage, from one read
        let feedback = CpBrainCommands.latestFeedback()
        if let loading {
            cpTimelineLog.notice("""
                confirm timeline: run age \(now.timeIntervalSince(loading.startedAt), format: .fixed(precision: 1), privacy: .public) s, \
                read \(now.timeIntervalSince(loading.startedAt) >= cpConfirmSendFreshSeconds, privacy: .public), \
                feedback \(feedback.map { $0.requestId == loading.requestId ? ($0.done ? "done" : $0.failure != nil ? "failed" : "running") : "other" } ?? "none", privacy: .public)
                """)
        }
        guard let step = CpPendingConfirmStore.shown(.widget, now: now, shownOrigin: kept.map { CpCardSource.keyOrigin($0.snap) })
        else {
            if loading != nil { cpTimelineLog.notice("confirm timeline: step closed, the card") }
            return (nil, CpConfirmClosing.drawn(sending: loading, phase: nil, stepShown: false))
        }
        // The card the step asks over, and after it, with the one card's stage (QA-73 PR 5).
        let card: CpSnapshot, stage: CpWidgetCardStage?
        if let kept { (card, stage) = (kept.snap, kept.stage) } else {
            (card, _, stage) = await fetchReporting()
        }
        let phase = CpPendingConfirmStore.phase(step, now: now)
        let closing = CpConfirmClosing.drawn(sending: step.sending, phase: phase, stepShown: true)
        guard phase != nil else {
            return ((Timeline(entries: [CpEntry(date: now, snap: card, confirm: step, stage: stage),
                                        CpEntry(date: step.expiresAt, snap: card,
                                                running: runningCommand(at: step.expiresAt), stage: stage)],
                              policy: .after(step.expiresAt)), step.expiresAt), closing)
        }
        // Loading, then (if nothing settles it) the timeout on the step, then the card.
        let later = cpConfirmSendRedrawDates(step, phase: phase, now: now).map { date in
            date >= step.expiresAt ? CpEntry(date: date, snap: card,
                                             running: runningCommand(at: date), stage: stage)
                : CpEntry(date: date, snap: card, confirm: step, confirmPhase: CpPendingConfirmStore.phase(step, now: date),
                          stage: stage)
        }
        let reload = cpConfirmSendReloadBy(step, phase: phase, now: now) ?? step.expiresAt
        cpTimelineLog.notice("confirm timeline: step \(String(describing: phase), privacy: .public), reload in \(reload.timeIntervalSince(now), format: .fixed(precision: 1), privacy: .public) s")
        return ((Timeline(entries: [CpEntry(date: now, snap: card, confirm: step, confirmPhase: phase, stage: stage)] + later,
                          policy: .after(reload)), reload), closing)
    }

    /// What the same stored reading says later (an offer run out, a place in line grown old), so
    /// the widget does not go on showing it as current if iOS is late with the next refresh.
    private static func laterEntries(now: Date = .now) -> [CpEntry] {
        #if DEBUG
        if ParityCatalog.activeWidgetID(prefix: "chargepoint") != nil { return [] }
        #endif
        // Hearth Brain's view is read fresh each refresh; its countdown ticks by itself. A command
        // running on the card is drawn at the moments its feedback changes by itself.
        if CpBrainModeCache.runsChargePoint { return brainEntries(now: now) }
        do {
            let stored = try CpSessionStore.repository().store.snapshot(now: now)
            let running = cpRunningCommand(stored.operation)
            return try laterDates(stored, after: now).map {
                let snap = try stored.displaySnapshot(now: $0)
                return CpEntry(date: $0, snap: snap, running: running,
                               stage: CpCardSource.widgetStage(snap, stored: stored))
            }
        } catch {
            return []   // no stored state: the entry for now already says so
        }
    }

    /// The brain's card at each moment it changes with no new answer: a command on it ("Joining…")
    /// at each step of its feedback (`CpBrainCommandFeedback.redrawDates`), so a command nothing
    /// settles reads as the timeout at the wait's end; and its offer's, hold's or question's
    /// deadline (`CpBrainCard.elapsedDates`, F-89 item 10), so the card says what ran out then even
    /// if iOS is late with the reload asked for just past it.
    private static func brainEntries(now: Date) -> [CpEntry] {
        guard let record = CpBrainViewCache.current() else { return [] }
        let feedback = CpBrainCommands.feedback()
        let dates = Set((feedback?.redrawDates(after: now) ?? []) + CpBrainCard.elapsedDates(record, after: now)).sorted()
        return dates.map {
            let snap = CpBrainCard.actionable(record, feedback: feedback, now: $0)
            return CpEntry(date: $0, snap: snap,
                           running: feedback?.runningCommand(now: $0),
                           stage: CpCardSource.widgetStage(snap, record: record)
                               .saying(unanswered: CpBrainCard.unanswered(record, feedback: feedback, now: $0)))
        }
    }

    /// On an iPhone the countdown is the system's own timer text and ticks every second by itself
    /// (checked on a real device, 2026-11-29), so the timeline carries only the moments the
    /// reading changes — Apple asks for entries "at least about 5 minutes apart". The Simulator
    /// leaves a widget's timer text still, so there, and only there, an entry is added for each
    /// step of the countdown to keep the clock moving while the app is being looked at.
    private static func laterDates(_ stored: CpStoreSnapshot, after now: Date) throws -> [Date] {
        #if targetEnvironment(simulator)
        return try stored.timelineEntryDates(after: now)
        #else
        return stored.displayChangeDates(after: now)
        #endif
    }

    /// When to ask WidgetKit for the next refresh: auto-run's next action time when there is one,
    /// instead of a flat interval that can miss a two-minute window (`cpNextReload`).
    private static func nextReload(now: Date = .now) -> Date {
        if CpBrainModeCache.runsChargePoint {
            // From Hearth Brain's last answer: just past its deadline, else the in-line or idle pace;
            // sooner while a command runs, so its outcome is read even if the brain's push is late.
            let paced = CpBrainViewCache.current()?.nextReload(now: now) ?? now.addingTimeInterval(CP_RELOAD_IDLE_SECONDS)
            return CpBrainCommands.feedback()?.reloadBy(now: now).map { min($0, paced) } ?? paced
        }
        do { return try CpSessionStore.repository().store.snapshot(now: now).nextReload(now: now) }
        catch { return now.addingTimeInterval(CP_RELOAD_IDLE_SECONDS) }   // no stored state: idle pace
    }

    private static func fetch(advanceAuto: Bool = true) async -> CpSnapshot {
        await fetchReporting(advanceAuto: advanceAuto).snap
    }

    /// The card, whether it is the one drawn when nothing could be read, and the stage the one card
    /// draws it from, both from one read (`CpCardSource.widgetEntry`, #278 review).
    private static func fetchReporting(advanceAuto: Bool = true)
        async -> (snap: CpSnapshot, unread: Bool, stage: CpWidgetCardStage?) {
        #if DEBUG
        if ParityCatalog.activeWidgetID(prefix: "chargepoint") != nil { return (.sample, false, nil) }
        #endif
        // iOS schedules refreshes at its discretion; Auto remains best-effort.
        let result = await CpLiveSnapshot.fetchReporting(advanceAuto: advanceAuto)
        let entry = CpCardSource.widgetEntry((result.snapshot, result.storeFailed, result.brain))
        // The entry's own read failing (its unavailable card) is unread too: read again at the
        // failure pace, and logged as a failed read (#282 review).
        if entry.fellBack { cpTimelineLog.notice("timeline: the store read failed after the fetch; unavailable card") }
        return (entry.snap, result.storeFailed || entry.fellBack, entry.stage)
    }
}

#if DEBUG
extension CpWidgetStageSeam {
    /// The seeded stage (QA-73 PR 5's harness) as the provider's entries: one, for now, carrying
    /// its stage and open step as a live entry does (its countdown runs by itself).
    static func entries(now: Date) -> [CpEntry] {
        guard let seam = load(now: now) else { return [] }
        cpTimelineLog.notice("timeline: seeded stage \(seam.id, privacy: .public)")
        // The tap matrix's placeholder (CPB-PLACEHOLDER): the provider's own placeholder entry, drawn
        // by the same body WidgetKit uses at install, so its taps can be tested on demand.
        if seam.id == CpWidgetStageSeam.placeholderID { return [CpEntry(date: now, snap: seam.snap, isPlaceholder: true)] }
        return [CpEntry(date: now, snap: seam.snap, confirm: seam.confirm, confirmPhase: seam.phase, stage: seam.stage)]
    }

    /// The seeded stage's timeline, until the seed lapses (then the live card is read again); nil
    /// when none.
    static func timeline(now: Date) -> Timeline<CpEntry>? {
        guard let seam = load(now: now) else { return nil }
        return Timeline(entries: entries(now: now), policy: .after(seam.until))
    }
}
#endif

struct ChargePointWidget: Widget {
    var body: some WidgetConfiguration {
        let configuration = StaticConfiguration(kind: HearthAppGroup.chargePointWidgetKind, provider: CpProvider()) { entry in
            CardStyledContent(beacon: .chargePoint) {
                // F-103: a tap never opens Hearth. The keys and ↻ act in place; a tap anywhere else
                // lands on the catcher under the card and does nothing (iOS would open the app on
                // any tap outside a control, so there is no widgetURL either). Opening an app is a
                // key's own, by its words: Open app, a sign-in or setup step.
                ZStack {
                    CpWidgetTapCatcher()
                    ParityWidgetContent(prefix: "chargepoint") {
                        if entry.isPlaceholder { BeaconPlaceholderSkeleton(tone: entry.snap.tone) }
                        // QA-73 PR 5: the one card for every run state (an open step asking in its
                        // key row), from the stage the entry carries; the Beacon card for the rest.
                        else {
                            CpWidgetEntryBody(snap: entry.snap, stage: entry.stage, confirm: entry.confirm,
                                              confirmPhase: entry.confirmPhase,
                                              running: entry.running, date: entry.date)
                        }
                    }
                }
            }
        }
        .configurationDisplayName("ChargePoint")
        .description("Your ChargePoint site, waitlist, and charging at a glance.")
        .supportedFamilies(WidgetPreviewKind.chargepoint.widgetKitFamilies)
        .contentMarginsDisabled()
        // iOS 26: Hearth Brain pushes this widget on every change that matters (WidgetKit push
        // updates); its timeline then reads the brain at once instead of at the next scheduled
        // reload. Earlier iOS keeps the timeline.
        if #available(iOSApplicationExtension 26.0, *) {
            return configuration.pushHandler(CpWidgetPushHandler.self)
        } else {
            return configuration
        }
    }
}

/// WidgetKit's push token for the ChargePoint widget: kept for the app, which registers it with
/// Hearth Brain beside the phone's other tokens (`CpWidgetPushStore`). Kept even when no ChargePoint
/// widget is set up (WidgetKit does not hand it over again when one is added); registered only while
/// one is, so the brain stops pushing a phone that shows none.
@available(iOSApplicationExtension 26.0, *)
struct CpWidgetPushHandler: WidgetPushHandler {
    func pushTokenDidChange(_ pushInfo: WidgetPushInfo, widgets: [WidgetInfo]) {
        let showing = widgets.contains { $0.kind == HearthAppGroup.chargePointWidgetKind }
        CpWidgetPushStore.keep(token: cpPushTokenHex(pushInfo.token), showing: showing)
    }
}
