import AppIntents
import WidgetKit
import os.log
import HearthKit

/// Toggle a light straight from the widget tile (`light.turn_on` / `turn_off`), then reload so the
/// tile verifies against real HA state (never fakes success). Lights aren't gated.
struct LightToggleIntent: AppIntent {
    static var title: LocalizedStringResource { "Toggle light" }
    static var isDiscoverable: Bool { false }
    static var openAppWhenRun: Bool { false }
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "LightToggle")

    @Parameter(title: "Light") var id: String
    @Parameter(title: "Turn on") var turnOn: Bool
    /// The drawing the tile belongs to (`LightsDrawn`); empty on a tile from before the update.
    @Parameter(title: "Drawn", default: "") var drawn: String

    init() {}
    init(_ id: String, on turnOn: Bool, drawn: String) { self.id = id; self.turnOn = turnOn; self.drawn = drawn }

    func perform() async throws -> some IntentResult {
        // Before anything is sent: the order and page stay as they were tapped, so a second tap here means the same light. A
        // double tap is one command, though the light may have answered in between. If another light got there all the same,
        // nothing is sent, and the redraw after this shows the held order (QA-367).
        if let refusal = LightsPageStore.refusal(id, drawn: drawn, now: .now) {
            Self.logger.notice("light tap sends nothing: \(refusal, privacy: .public)")
            return .result()
        }
        guard let config = HaConfigStore.load() else { return .result() }
        guard id.hasPrefix("light.") else { return .result() }
        let client = HaClient(config)
        let current = try favouriteFromState(await client.stateJson(id), id: id)
        guard current.available else { return .result() }
        // Pending (never flipped) until a reload shows HA agreeing or the entry expires.
        let pending = LightPending(turnOn: turnOn, at: .now)
        LightsPendingStore.set(id, pending)
        do {
            try await client.callService(domain: "light", service: turnOn ? "turn_on" : "turn_off", entityId: id)
        } catch {
            LightsPendingStore.set(id, nil)
            throw error
        }
        // iOS reloads once after the intent; wait briefly so that reload sees HA's new state.
        await waitForHomeAssistant(client, pending: pending)
        WidgetCenter.shared.reloadTimelines(ofKind: LightsPageStore.widgetKind)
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
