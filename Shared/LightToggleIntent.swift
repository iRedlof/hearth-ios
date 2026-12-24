import AppIntents
import WidgetKit
import HearthKit
import os

/// Toggle a light straight from the widget tile (`light.turn_on` / `turn_off`). The tile waits at once and is redrawn
/// from real HA state when the command has ended (never fakes success). Lights aren't gated.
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

    /// Records the tap and returns: iOS draws nothing while an intent runs, and the redraw after it says "Turning off…". The
    /// command and the wait for its result run on (`runLightStep`), as the garage's, the lock's and a script's do.
    private func change() async throws -> some IntentResult {
        let clock = WidgetDispatchClock()
        guard let context = HaConfigStore.context(), let config = context.config else { return .result() }
        let id = id, turnOn = turnOn, scope = context.scope
        guard id.hasPrefix("light.") else { return .result() }
        let awake = CpProcessAwake(reason: "Light command")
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
            await Self.run(id, pending, client: HaClient(config), clock: clock, isCurrent: {
                guard let now = HaConfigStore.context() else { return false }
                return now.scope == scope && haSameConnection(now.config, config)
            })
            awake.end()
        }, handedOff: { task in awake.onExpiry { task.cancel() } })
        if begun == nil { awake.end() }
        StepTiming.mark("intent.return", "light")
        return .result()
    }

    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "LightTap")

    private static func run(_ id: String, _ pending: LightPending, client: HaClient, clock: WidgetDispatchClock,
                            isCurrent: @escaping @Sendable () -> Bool) async {
        let ending = await runLightStep(turnOn: pending.turnOn, tappedAt: pending.at, isReplaced: {
            lightTapIsReplaced(stored: LightsPendingStore.load()[id], tap: pending)
        }, read: {
            let light = try favouriteFromState(await client.stateJson(id), id: id)
            return LightReading(on: light.on, available: light.available)
        }, send: {
            clock.preflight(ended: .now)
            StepTiming.mark("ha.call", "light")
            // A command iOS held back is not sent late, nor to a home signed out of since (F-61).
            try await client.callService(domain: "light", service: pending.turnOn ? "turn_on" : "turn_off", entityId: id,
                                         isAuthorized: { clock.inTime(id: "light") && isCurrent() })
            StepTiming.mark("ha.answered", "light")
        })
        logger.notice("light command \(ending.rawValue, privacy: .public)")
        // Only this tap's own mark: a newer tap keeps its own (#296 review).
        if ending.clearsMark { LightsPendingStore.drop([id], evaluated: [id: pending]) }
        if ending.redraws { WidgetReloads.changed(kind: LightsPageStore.widgetKind) }
    }
}
