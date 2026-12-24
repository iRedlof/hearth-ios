import AppIntents
import WidgetKit
import HearthKit
import os

/// Toggle a light straight from the widget tile (`light.turn_on` / `turn_off`), then reload so the
/// tile verifies against real HA state (never fakes success). Lights aren't gated.
struct LightToggleIntent: AppIntent {
    static var title: LocalizedStringResource { "Toggle light" }
    static var isDiscoverable: Bool { false }
    static var openAppWhenRun: Bool { false }

    @Parameter(title: "Light") var id: String
    @Parameter(title: "Turn on") var turnOn: Bool

    init() {}
    init(_ id: String, on turnOn: Bool) { self.id = id; self.turnOn = turnOn }

    func perform() async throws -> some IntentResult {
        try await WidgetChange.perform(kind: LightsPageStore.widgetKind) { try await change() }
    }

    private func change() async throws -> some IntentResult {
        guard let config = HaConfigStore.load() else { return .result() }
        guard id.hasPrefix("light.") else { return .result() }
        // A second tap while this light is still "Turning on…" the same way does nothing (F-105
        // Q16, QA-98): the first tap's call is the one that counts.
        guard !lightTapIsRepeat(LightsPendingStore.load()[id], turnOn: turnOn, now: .now) else {
            #if DEBUG
            // The tap tests' only proof that this tap arrived: it changes nothing else. No light is named.
            Logger(subsystem: "com.rohit.hearth", category: "LightTap").notice("light tap sends nothing: a repeat")
            #endif
            return .result()
        }
        // Pending (never flipped) until a reload shows HA agreeing or the entry expires. Claimed
        // before the read, so a tap landing during it is a repeat too.
        let pending = LightPending(turnOn: turnOn, at: .now)
        LightsPendingStore.set(id, pending)
        let client = HaClient(config)
        let current: Fav
        do {
            current = try favouriteFromState(await client.stateJson(id), id: id)
        } catch {
            LightsPendingStore.drop([id], evaluated: [id: pending])
            throw error
        }
        guard current.available else {
            LightsPendingStore.drop([id], evaluated: [id: pending])
            return .result()
        }
        do {
            try await client.callService(domain: "light", service: turnOn ? "turn_on" : "turn_off", entityId: id)
        } catch {
            LightsPendingStore.drop([id], evaluated: [id: pending])
            throw error
        }
        // iOS reloads once after the intent; wait briefly so that reload sees HA's new state.
        await waitForHomeAssistant(client, pending: pending)
        WidgetReloads.changed(kind: LightsPageStore.widgetKind)
        return .result()
    }

    /// Re-reads the light every `lightTogglePollInterval` until it shows the requested state (the
    /// pending tap is then cleared) or `lightTogglePollLimit` passes (the tile's pending rules and
    /// TTL take over). A failed re-read is no answer yet; the wait goes on. Each re-read gets only
    /// the time left, so a slow Home Assistant can't stretch the wait.
    private func waitForHomeAssistant(_ client: HaClient, pending: LightPending) async {
        let started = Date.now
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(lightTogglePollInterval)) } catch { return }
            let id = id
            let left = lightTogglePollTimeLeft(elapsed: Date.now.timeIntervalSince(started))
            let reading = await withinTimeLimit(left) { try? favouriteFromState(await client.stateJson(id), id: id) }
            switch lightTogglePollStep(on: reading?.on, available: reading?.available ?? false, turnOn: turnOn,
                                       elapsed: Date.now.timeIntervalSince(started)) {
            case .reached:
                LightsPendingStore.drop([id], evaluated: [id: pending])
                return
            case .giveUp:
                return
            case .wait:
                continue
            }
        }
    }
}
