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
    /// The screen's load: the lights and the hidden ids, read once per load.
    public let load: @MainActor @Sendable () async -> (read: AllLightsRead, hidden: Set<String>)
    /// The lights again after an action.
    public let reread: @MainActor @Sendable () async -> AllLightsRead
    /// One `light.<service>` call on `ids`, `data` merged into the body.
    public let call: @Sendable (_ service: String, _ ids: [String], _ data: [String: Int]) async throws -> Void
    /// Draws the Lights widget again from the stored reading.
    public let reloadWidget: @MainActor @Sendable () -> Void

    public init(load: @escaping @MainActor @Sendable () async -> (read: AllLightsRead, hidden: Set<String>),
                reread: @escaping @MainActor @Sendable () async -> AllLightsRead,
                call: @escaping @Sendable (_ service: String, _ ids: [String], _ data: [String: Int]) async throws -> Void,
                reloadWidget: @escaping @MainActor @Sendable () -> Void) {
        self.load = load; self.reread = reread; self.call = call; self.reloadWidget = reloadWidget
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
/// keep their real values until the call returns and a re-read says what Home Assistant has.
@MainActor @Observable
public final class AllLightsModel {
    public private(set) var lights: [Light] = []
    public private(set) var hidden: Set<String> = []
    /// The first load has returned.
    public private(set) var loaded = false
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

    public func load() async {
        let result = await service.load()
        apply(result.read)
        hidden = result.hidden
        loaded = true
    }

    /// The switch: `turn_on` for a light that is off, `turn_off` for one that is on.
    public func toggle(_ id: String) async {
        guard let light = lights.first(where: { $0.id == id }), light.available else { return }
        await run(light.on ? AllLightsServiceName.turnOff : AllLightsServiceName.turnOn, ids: [id])
    }

    /// The bar on release: `turn_on` with `brightness_pct` (1…100).
    public func setBrightness(_ id: String, value: Double) async {
        guard let light = lights.first(where: { $0.id == id }), showsBrightness(light),
              !pending.contains(id) else { return }
        let percent = brightnessPercent(value)
        pendingBrightness[id] = percent
        defer { pendingBrightness[id] = nil }
        await run(AllLightsServiceName.turnOn, ids: [id], data: [AllLightsServiceName.brightnessKey: percent])
    }

    /// One `turn_off` on every visible light that is on; hidden lights are never touched.
    public func allOff() async {
        await run(AllLightsServiceName.turnOff, ids: allOffIds)
    }

    /// The call, then a re-read and a widget reload whether the call worked or not, so a failed call
    /// leaves the rows showing what Home Assistant has. Ids already waiting are not sent again.
    private func run(_ name: String, ids: [String], data: [String: Int] = [:]) async {
        guard !ids.isEmpty, pending.isDisjoint(with: ids) else { return }
        pending.formUnion(ids)
        defer { pending.subtract(ids) }
        do {
            try await service.call(name, ids, data)
        } catch {
            actionError = friendlyError(error)
        }
        apply(await service.reread())
        service.reloadWidget()
    }

    private func apply(_ read: AllLightsRead) {
        lights = read.lights
        readError = read.error
    }
}
