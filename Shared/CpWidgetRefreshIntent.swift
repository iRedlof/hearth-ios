import AppIntents
import HearthKit

/// The ChargePoint widget's refresh (the header ring and the Check again key). It is
/// `WidgetRefreshIntent`'s ChargePoint branch run as a LiveActivityIntent, so it runs in the app's
/// process: there, after the brain read, the Live Activity is brought in line
/// (`CpWidgetRefreshKey`). The widget extension cannot update the app's activity, so a refresh run
/// there left it on its old state (live 2026-12-11: "in line #1" while held). It never opens the
/// app, and with the app in the background it only updates or ends an activity, never starts one.
struct CpWidgetRefreshIntent: LiveActivityIntent {
    static let kind = "com.rohit.hearth.chargepoint"
    static var title: LocalizedStringResource { "Refresh ChargePoint" }
    static var isDiscoverable: Bool { false }
    static var openAppWhenRun: Bool { false }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        if CpSessionStore.fixtureReloadHandled() { return .result() }
        // QA-49: after this run's own work, the app's process ends an activity whose run is over.
        defer { CpLiveWake.start(.intent) }
        // Check: WidgetKit draws the widget again once this returns, a draw named for it (F-96).
        defer { CpPhoneLog.noteReload(.intentReturn) }
        let tapAt = Date()
        RefreshTurnsStore.bump(kind: Self.kind)
        await CpBrainPlugRefresh.widgetRefreshKey()
        RefreshSignal.shared.bump()
        CpPhoneLog.intent("refresh", surface: .widget, tapAt: tapAt, outcome: Task.isCancelled ? "cancelled" : "done")
        return .result()
    }
}
