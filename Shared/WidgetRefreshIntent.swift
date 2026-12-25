import AppIntents
import WidgetKit
import HearthKit
import os.log

/// The header "Check again" button — re-reads the widget from Home Assistant now, like Android's
/// refresh glyph. Reloading the timeline re-runs the provider's live fetch; the "Checked <time>"
/// stamp updates when the fresh read returns. ChargePoint's key is Check now
/// (`CpBrainPlugRefresh.widgetRefreshKey`). `isDiscoverable = false`: a widget control, not a Shortcut.
struct WidgetRefreshIntent: AppIntent {
    static var title: LocalizedStringResource { "Refresh" }
    static var isDiscoverable: Bool { false }

    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "WidgetRefresh")
    @Parameter(title: "Widget kind") var kind: String
    @Parameter(title: "Thermostat selection") var thermostatOrigin: String

    init() { kind = ""; thermostatOrigin = "" }
    init(_ kind: String, thermostatOrigin: String = "") { self.kind = kind; self.thermostatOrigin = thermostatOrigin }

    @MainActor func perform() async throws -> some IntentResult {
        try await WidgetChange.perform(kind: kind.isEmpty ? nil : kind) { try await change() }
    }

    @MainActor private func change() async throws -> some IntentResult {
        if kind == "com.rohit.hearth.chargepoint" {
            if CpSessionStore.fixtureReloadHandled() { return .result() }
            // The ChargePoint key is "Check now" (`CpWidgetRefreshKey`): in brain mode it asks the
            // brain for the plug counts when due, then reads and reloads; else the reload alone.
            RefreshTurnsStore.bump(kind: kind)
            await CpBrainPlugRefresh.widgetRefreshKey()
            RefreshSignal.shared.bump()   // so the in-app Live view re-fetches when the glyph is tapped there
            // WidgetKit draws the widget again once this returns: a draw named for it (F-96).
            CpPhoneLog.noteReload(.intentReturn)
            return .result()
        }
        if kind == "com.rohit.hearth.thermostat" {
            guard let origin = HearthKit.thermostatOrigin(from: thermostatOrigin),
                  let context = HaConfigStore.context(), origin.matches(context) else { return .result() }
            // Not noted, its words only stay until their time is up; the reading goes on.
            do { try HaConfigStore.store?.noteClimateCheck(expectedScope: context.scope) }
            catch { Self.logger.error("Check again not noted: \(error.localizedDescription, privacy: .public)") }
            RefreshTurnsStore.bump(kind: kind)
            WidgetReloads.changed(kind: kind)
            RefreshSignal.shared.requestThermostatRefresh(ThermostatRefreshRequest(selection: origin))
            return .result()
        }
        // One more turn for the arrow: the fresh drawing spins it once as the new reading lands.
        // Every size of the kind reloads (the small and medium Thermostat); the tapped one's own
        // reload after this intent shares its read (`WidgetTimelineServe`), so each size reads once.
        RefreshTurnsStore.bump(kind: kind)
        if kind.isEmpty {
            WidgetReloads.all(.intent)
        } else {
            WidgetReloads.changed(kind: kind)
        }
        RefreshSignal.shared.bump()   // so the in-app Live view re-fetches when the glyph is tapped there
        return .result()
    }
}
