import Foundation
import Observation

/// One read of the lights: as Home Assistant reported them, and why the read failed (nil: it worked).
/// A failed read carries the last-known lights, none reporting.
public struct AllLightsRead: Sendable {
    public let lights: [Light]
    public let error: String?
    public init(lights: [Light], error: String?) {
        self.lights = lights; self.error = error
    }
}

/// The All lights screen's Home Assistant side. The app's live one reads the widget's template path
/// and posts `light.*` services; its DEBUG fixture never builds a client.
public struct AllLightsService: Sendable {
    /// The screen's first load: the lights and the stored hidden ids, without waiting on the
    /// registry.
    public let load: @MainActor @Sendable () async -> (read: AllLightsRead, hidden: Set<String>)
    /// The hidden-lights pass over the lights just shown: the hidden ids after it, or nil when
    /// it recorded nothing (the stored ids stand).
    public let hiddenPass: @MainActor @Sendable (_ read: AllLightsRead) async -> Set<String>?
    /// Whether any of these lights has no stored hidden decision yet: the pass may still hide it,
    /// so All off waits for the pass (ruling P27).
    public let undecided: @MainActor @Sendable (_ lights: [Light]) -> Bool
    /// The lights again after an action.
    public let reread: @MainActor @Sendable () async -> AllLightsRead
    /// One `light.<service>` call on `ids`, `data` merged into the body.
    public let call: @Sendable (_ service: String, _ ids: [String], _ data: [String: Int]) async throws -> Void
    /// Draws the Lights widget again from the stored reading.
    public let reloadWidget: @MainActor @Sendable () -> Void
    /// The time now, for the wait on Home Assistant.
    public let now: @Sendable () -> Date
    /// Waits between re-reads (cancellable).
    public let wait: @MainActor @Sendable (_ seconds: TimeInterval) async -> Void

    public init(load: @escaping @MainActor @Sendable () async -> (read: AllLightsRead, hidden: Set<String>),
                hiddenPass: @escaping @MainActor @Sendable (_ read: AllLightsRead) async -> Set<String>? = { _ in nil },
                undecided: @escaping @MainActor @Sendable (_ lights: [Light]) -> Bool = { _ in false },
                reread: @escaping @MainActor @Sendable () async -> AllLightsRead,
                call: @escaping @Sendable (_ service: String, _ ids: [String], _ data: [String: Int]) async throws -> Void,
                reloadWidget: @escaping @MainActor @Sendable () -> Void,
                now: @escaping @Sendable () -> Date = { .now },
                wait: @escaping @MainActor @Sendable (_ seconds: TimeInterval) async -> Void = AllLightsService.sleep) {
        self.load = load; self.hiddenPass = hiddenPass; self.undecided = undecided; self.reread = reread; self.call = call
        self.reloadWidget = reloadWidget; self.now = now; self.wait = wait
    }

    /// A real wait; cancelling the task that runs the action ends it early (the model then stops
    /// waiting). The screen starts actions in unstructured `Task`s, so closing the screen does not
    /// cancel them: a wait still ends at `lightPendingTTL` at the latest, and it only re-reads.
    @MainActor public static func sleep(_ seconds: TimeInterval) async {
        do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
    }
}

/// The `light.*` services and fields All lights sends.
public enum AllLightsServiceName {
    public static let domain = "light"
    public static let turnOn = "turn_on"
    public static let turnOff = "turn_off"
    public static let brightnessKey = "brightness_pct"
}

/// All lights' state: the lights as Home Assistant last reported them, the hidden ids, and the
/// rows waiting on a call. No action flips a light locally (ruling R5): its rows show pending and
/// keep their real values until a re-read shows the change Home Assistant was asked for (ruling P21).
@MainActor @Observable
public final class AllLightsModel {
    public private(set) var lights: [Light] = []
    public private(set) var hidden: Set<String> = []
    /// The first load has returned.
    public private(set) var loaded = false
    /// The hidden-lights pass is still running over lights that have no decision yet: it may hide
    /// some of them, so All off waits (ruling P27).
    public private(set) var awaitingHiddenPass = false
    /// The last read failed: the lights are last known (none reporting).
    public private(set) var readError: String?
    /// Rows waiting on a call: switch and bar disabled, progress shown.
    public private(set) var pending: Set<String> = []
    /// The level just released on a light's bar while its call is in flight (ruling P20): the bar
    /// echoes it, dimmed, instead of jumping back. The light's own `percent` stays HA's; a failed
    /// call drops the echo and the bar shows the re-read's real level.
    public private(set) var pendingBrightness: [String: Int] = [:]
    /// A call that failed, shown once in an alert; the alert clears it.
    public var actionError: String?

    private let service: AllLightsService

    public init(service: AllLightsService) { self.service = service }

    public var data: AllLightsModelData { allLightsModel(lights, hidden: hidden) }

    /// What All off would turn off now; empty: nothing to turn off.
    public var allOffIds: [String] { allOffTargets(lights, hidden: hidden) }

    /// All off can be pressed: loaded, no pass pending over undecided lights, something to turn
    /// off, and none of it already waiting on a call.
    public var allOffAvailable: Bool {
        let ids = allOffIds
        return loaded && !awaitingHiddenPass && !ids.isEmpty && pending.isDisjoint(with: ids)
    }

    /// The lights and the stored hidden ids at once, then the hidden-lights pass over those lights
    /// (it may read the registry, up to its timeout); its ids replace the stored ones when it
    /// records. A failed read skips the pass. While the pass runs over a light with no decision yet,
    /// All off waits (`awaitingHiddenPass`).
    public func load() async {
        let result = await service.load()
        apply(result.read)
        hidden = result.hidden
        guard result.read.error == nil else { loaded = true; return }
        awaitingHiddenPass = service.undecided(result.read.lights)
        loaded = true
        defer { awaitingHiddenPass = false }
        guard let passed = await service.hiddenPass(result.read) else { return }
        hidden = passed
    }

    /// The switch: `turn_on` for a light that is off, `turn_off` for one that is on.
    public func toggle(_ id: String) async {
        guard let light = lights.first(where: { $0.id == id }), light.available else { return }
        await run(light.on ? AllLightsServiceName.turnOff : AllLightsServiceName.turnOn, ids: [id],
                  target: AllLightsTarget(on: !light.on, percent: nil))
    }

    /// The bar on release: `turn_on` with `brightness_pct` (1…100).
    public func setBrightness(_ id: String, value: Double) async {
        guard let light = lights.first(where: { $0.id == id }), showsBrightness(light),
              !pending.contains(id) else { return }
        let percent = brightnessPercent(value)
        pendingBrightness[id] = percent
        defer { pendingBrightness[id] = nil }
        await run(AllLightsServiceName.turnOn, ids: [id], data: [AllLightsServiceName.brightnessKey: percent],
                  target: AllLightsTarget(on: true, percent: percent))
    }

    /// One `turn_off` on every visible light that is on; hidden lights are never touched.
    public func allOff() async {
        guard !awaitingHiddenPass else { return }
        await run(AllLightsServiceName.turnOff, ids: allOffIds, target: AllLightsTarget(on: false, percent: nil))
    }

    /// The call, then re-reads until Home Assistant shows `target` for every id, and one widget
    /// reload. A failed call re-reads once and shows the real state and the error at once. Ids
    /// already waiting are not sent again.
    private func run(_ name: String, ids: [String], data: [String: Int] = [:], target: AllLightsTarget) async {
        guard !ids.isEmpty, pending.isDisjoint(with: ids) else { return }
        let started = service.now()
        pending.formUnion(ids)
        var waiting = Set(ids)
        defer { pending.subtract(waiting) }
        do {
            try await service.call(name, ids, data)
        } catch {
            actionError = friendlyError(error)
            apply(await service.reread())
            service.reloadWidget()
            return
        }
        waiting = await waitForTarget(waiting, target: target, since: started)
        service.reloadWidget()
    }

    /// Re-reads at once, then every `lightsPendingReloadDelay`, releasing each id as its re-read
    /// reaches `target`, until none is left, `lightPendingTTL` has passed since `started` (or the
    /// clock moved back), or the action's task is cancelled (closing the screen does not cancel it;
    /// see `AllLightsService.sleep`). Returns the ids still waiting.
    private func waitForTarget(_ ids: Set<String>, target: AllLightsTarget, since started: Date) async -> Set<String> {
        var waiting = ids
        while true {
            apply(await service.reread())
            let byId = Dictionary(lights.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let settled = waiting.filter { allLightsTargetReached(byId[$0], target: target) }
            waiting.subtract(settled)
            pending.subtract(settled)
            let elapsed = service.now().timeIntervalSince(started)
            guard !waiting.isEmpty, elapsed >= 0, elapsed < lightPendingTTL, !Task.isCancelled else { return waiting }
            await service.wait(lightsPendingReloadDelay)
            guard !Task.isCancelled else { return waiting }
        }
    }

    private func apply(_ read: AllLightsRead) {
        lights = read.lights
        readError = read.error
    }
}
