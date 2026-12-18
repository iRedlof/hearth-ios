import AppIntents
import WidgetKit
import HearthKit
import os

/// "Check ChargePoint now": reads ChargePoint this moment and lets Auto-waitlist take its step,
/// then redraws the widget. Unlike the widget's own controls it is offered to Siri and the
/// Shortcuts app, so an iPhone automation can run it the moment ChargePoint's own "you're up"
/// text or email arrives — the only way iOS can react to that without a server (a widget is
/// refreshed on the system's schedule, every 15 to 60 minutes).
///
/// It never opens the app and needs no unlock (the default authentication policy), so an
/// automation can run it on a locked phone. It does only what Auto-waitlist would do at its next
/// refresh: with Auto off it reads and reports. Its refresh also updates the Live Activity; as a
/// LiveActivityIntent it runs in the app's process, which may start one when it finds the person
/// in line with Auto on.
///
/// While Hearth Brain runs ChargePoint it reads the brain instead (which runs Auto itself), and
/// never ChargePoint.
struct CpCheckNowIntent: LiveActivityIntent {
    static var title: LocalizedStringResource { "Check ChargePoint now" }
    static var description: IntentDescription? {
        IntentDescription("Reads ChargePoint right now. If Auto-waitlist is on and it is your turn, Hearth answers the offer straight away.")
    }
    static var openAppWhenRun: Bool { false }

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        // QA-49: after this run's own work, the app's process ends an activity whose run is over.
        defer { CpLiveWake.start(.intent) }
        let startedAt = Date()
        // Read locally even in brain mode (no ChargePoint call): if brain mode ends during this
        // run, the phone's own read follows and its Auto step must be told from an older one.
        let autoStepBefore = Self.storedSnapshot()?.lastAutoAction
        // Brain mode: the plug counts are read only on request, so Check now asks for them first
        // (when missing or older than 2 minutes); the read below then has them.
        await CpBrainPlugRefresh.ask(.checkNow, bumpApp: true, via: .intent)
        let (snapshot, storeFailed, brain) = await CpLiveSnapshot.fetchReporting(advanceAuto: true)
        CpPhoneLog.noteReload(.intent)
        WidgetCenter.shared.reloadTimelines(ofKind: "com.rohit.hearth.chargepoint")
        CpPhoneLog.intent("checkNow", surface: .app, tapAt: startedAt, outcome: Task.isCancelled ? "cancelled" : "done",
                          code: storeFailed ? "storeUnavailable" : nil)
        // Every run leaves one line on ChargePoint → Diagnostics, so an automation that never
        // fires can be told from one that fires and finds nothing to do. AppIntents does not say
        // what started the run (automation, Siri, the app), so the record does not either.
        let record = brain.map { CpCheckNowRun.make(at: startedAt, state: $0.state, autoStep: nil, failure: $0.failure) }
            ?? Self.run(startedAt: startedAt, autoStepBefore: autoStepBefore, storeFailed: storeFailed)
        CpLiveDiagnostics.recordCheckNow(record)
        let summary = cpCheckNowSummary(snapshot)
        return .result(value: summary, dialog: IntentDialog(stringLiteral: summary))
    }

    /// What this run did, from the store as the run left it. Only fixed, secret-free texts reach
    /// the record: the read failure's reason and Auto's outcome words.
    private static func run(startedAt: Date, autoStepBefore: CpActionRecord?, storeFailed: Bool) -> CpCheckNowRun {
        let after = storedSnapshot()
        let state = after.flatMap { snapshot in
            do { return try snapshot.viewState } catch {
                log.error("Check now: no ChargePoint state: \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }
        let autoStep = after?.lastAutoAction.flatMap { $0 == autoStepBefore ? nil : $0 }
        let readFailure = after?.failure.flatMap { $0.attemptedAt >= startedAt ? $0.message : nil }
        let failure = storeFailed ? storeUnavailable : readFailure
        return CpCheckNowRun.make(at: startedAt, state: state, autoStep: autoStep, failure: failure)
    }

    private static func storedSnapshot() -> CpStoreSnapshot? {
        do { return try CpSessionStore.repository().store.snapshot(now: Date()) } catch {
            log.error("Check now: ChargePoint store unreadable: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private static let storeUnavailable = "shared storage unavailable"
    private static let log = Logger(subsystem: "com.rohit.hearth", category: "cp-check-now")
}
