import AppIntents
import WidgetKit
import HearthKit
import os

/// Toggle a light straight from the widget tile (`light.turn_on` / `turn_off`). The tile shows its result, or waits if
/// that takes longer, and is redrawn from real HA state when the command has ended (never fakes success). Lights aren't gated.
struct LightToggleIntent: AppIntent {
    static var title: LocalizedStringResource { "Toggle light" }
    static var isDiscoverable: Bool { false }
    static var openAppWhenRun: Bool { false }

    @Parameter(title: "Light") var id: String
    @Parameter(title: "Turn on") var turnOn: Bool
    /// The drawing the tile belongs to (`LightsDrawn`); empty on a tile from before the update.
    @Parameter(title: "Drawn", default: "") var drawn: String

    init() {}
    init(_ id: String, on turnOn: Bool, drawn: String) { self.id = id; self.turnOn = turnOn; self.drawn = drawn }

    func perform() async throws -> some IntentResult {
        try await WidgetChange.perform(kind: LightsPageStore.widgetKind) { try await change() }
    }

    /// Records the tap, hands its command off (`runLightStep`) and waits a moment for the result (`LightTapWait`): iOS draws
    /// nothing while an intent runs. Without one the redraw after it says "Turning off…", and the step redraws at its end.
    private func change() async throws -> some IntentResult {
        let clock = WidgetDispatchClock()
        // Before anything is sent: the order and page stay as they were tapped, so a second tap here means the same light. A
        // double tap is one command, though the light may have answered in between. If another light got there all the same,
        // nothing is sent, and the redraw after this shows the held order (QA-367).
        if let refusal = LightsPageStore.refusal(id, on: turnOn, drawn: drawn, now: .now) {
            Self.logger.notice("light tap sends nothing: \(refusal, privacy: .public)")
            return .result()
        }
        guard let context = HaConfigStore.context(), let config = context.config else { return .result() }
        let id = id, turnOn = turnOn, scope = context.scope
        guard id.hasPrefix("light.") else { return .result() }
        let awake = CpProcessAwake(reason: "Light command"), wait = LightTapWait()
        let begun = widgetStepPerform(begin: { () -> LightPending? in
            // A second tap while this light is still "Turning on…" the same way does nothing (F-105
            // Q16, QA-98): the first tap's call is the one that counts.
            guard !lightTapIsRepeat(LightsPendingStore.load()[id], turnOn: turnOn, now: .now) else {
                #if DEBUG
                // The tap tests' only proof that this tap arrived: it changes nothing else. No light is named.
                Self.logger.notice("light tap sends nothing: a repeat")
                #endif
                return nil
            }
            // Pending (never flipped) until a reload shows HA agreeing or the entry expires. Claimed
            // before the read, so a tap landing during it is a repeat too.
            let pending = LightPending(turnOn: turnOn, at: .now)
            LightsPendingStore.set(id, pending)
            StepTiming.mark("pending.written", "light")
            return pending
        }, step: { pending in
            await Self.run(id, pending, client: HaClient(config), clock: clock, wait: wait, isCurrent: {
                guard let now = HaConfigStore.context() else { return false }
                return now.scope == scope && haSameConnection(now.config, config)
            })
            awake.end()
        }, handedOff: { task in awake.onExpiry { task.cancel() } })
        if let begun {
            // Counted from the tap, so a slow read or command can't stretch it, nor can a clock moved back.
            let ending = await wait.ending(within: min(lightTapWaitLimit, lightTapWaitLimit - Date.now.timeIntervalSince(begun.at)))
            if let ending, ending.redraws { WidgetReloads.changed(kind: LightsPageStore.widgetKind) }
        } else {
            awake.end()
        }
        StepTiming.mark("intent.return", "light")
        return .result()
    }

    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "LightTap")

    private static func run(_ id: String, _ pending: LightPending, client: HaClient, clock: WidgetDispatchClock,
                            wait: LightTapWait, isCurrent: @escaping @Sendable () -> Bool) async {
        let ending = await runLightStep(turnOn: pending.turnOn, tappedAt: pending.at, isReplaced: {
            lightTapIsReplaced(stored: LightsPendingStore.load()[id], tap: pending)
        }, read: {
            let light = try favouriteFromState(await client.stateJson(id), id: id)
            return LightReading(on: light.on, available: light.available)
        }, mayLeave: {
            // A command iOS held back is not sent late, nor to a home signed out of since (F-61).
            clock.inTime(id: "light") && isCurrent()
        }, send: { mayLeave in
            clock.preflight(ended: .now)
            StepTiming.mark("ha.call", "light")
            try await client.callService(domain: "light", service: pending.turnOn ? "turn_on" : "turn_off", entityId: id,
                                         isAuthorized: mayLeave)
            StepTiming.mark("ha.answered", "light")
        })
        logger.notice("light command \(ending.rawValue, privacy: .public)")
        // Only this tap's own mark: a newer tap keeps its own (#296 review).
        if ending.clearsMark { LightsPendingStore.drop([id], evaluated: [id: pending]) }
        if wait.end(ending), ending.redraws { WidgetReloads.changed(kind: LightsPageStore.widgetKind) }
    }
}
