import Foundation

/// A light toggle tapped on the widget and not yet confirmed by Home Assistant: the requested state and
/// when it was tapped. Written by `LightToggleIntent`, stored in the App Group by `LightsPendingStore`.
public struct LightPending: Codable, Equatable, Sendable {
    public let turnOn: Bool
    public let at: Date
    public init(turnOn: Bool, at: Date) {
        self.turnOn = turnOn; self.at = at
    }
}

/// How long a tap stays pending without Home Assistant confirming it, in seconds.
public let lightPendingTTL: TimeInterval = 10

/// How often the All lights page re-reads Home Assistant while a tap is pending, in seconds.
let lightsPendingReloadDelay: TimeInterval = 2

/// How long after a tap has run out the widget reads by itself, in seconds. The light's own step redraws at its end
/// (`runLightStep`); this timed read is only for a step iOS ended first, and the step's redraw replaces it.
let lightStepLostDelay: TimeInterval = 5

/// The pending taps that are still live, beside the lights exactly as Home Assistant reports them.
/// A pending light is never flipped (ruling R5): `lights` is returned unchanged and the tile draws
/// its real state with a pending look. An entry stays live while its light is present and available,
/// Home Assistant still differs from `turnOn`, and its age is in `0..<lightPendingTTL`; every other
/// entry drops out of both `pendingIds` and `remaining`.
public func applyLightPending(_ lights: [Light], pending: [String: LightPending], now: Date)
    -> (lights: [Light], pendingIds: Set<String>, remaining: [String: LightPending]) {
    let byId = Dictionary(lights.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let remaining = pending.filter { id, entry in
        guard let light = byId[id], light.available else { return false }
        // A tap dated after `now` (the clock moved back) expires at once rather than lingering.
        let age = now.timeIntervalSince(entry.at)
        return light.on != entry.turnOn && age >= 0 && age < lightPendingTTL
    }
    return (lights, Set(remaining.keys), remaining)
}

/// A tap on a light already "Turning on…"/"Turning off…" the same way (F-105 Q16, QA-98): ignored,
/// never sent again. Repeated while its pending tap is still live (`0..<lightPendingTTL` old); a
/// tap the other way, an expired one, or one dated after `now` (the clock moved back) is a new tap.
public func lightTapIsRepeat(_ pending: LightPending?, turnOn: Bool, now: Date) -> Bool {
    guard let pending, pending.turnOn == turnOn else { return false }
    let age = now.timeIntervalSince(pending.at)
    return age >= 0 && age < lightPendingTTL
}

/// When a widget drawing `remaining` should next read by itself: once its oldest tap has surely ended, otherwise nil (the
/// normal policy). Not sooner: each tap's own step redraws with its result, and a timed refresh is not to be spent on it (QA-390).
public func lightsNextReload(remaining: [String: LightPending], now: Date) -> Date? {
    remaining.values.map(\.at).min().map { max(now, $0.addingTimeInterval(lightPendingTTL + lightStepLostDelay)) }
}

/// When a widget drawing `remaining` must redraw by itself, soonest first: as each tap runs out. Its tile takes no tap
/// while it waits, so with no answer and no reload it would stay dead. A little after the end, so the tap has run out for sure.
public func lightsRedrawDates(remaining: [String: LightPending], after now: Date) -> [Date] {
    Array(Set(remaining.values.map { $0.at.addingTimeInterval(lightPendingTTL + 0.01) }.filter { $0 > now })).sorted()
}

/// The pending record after a render drops `ids`, the taps it found confirmed or expired. `current`
/// is the record read again just before writing; an entry is dropped only while it is still the one
/// the render evaluated (`evaluated`), so a tap recorded while the widget was drawing (a light tapped
/// again, or tapped for the first time) is never lost.
public func lightsPendingAfterDrop(current: [String: LightPending], ids: Set<String>,
                                   evaluated: [String: LightPending]) -> [String: LightPending] {
    current.filter { id, entry in !(ids.contains(id) && evaluated[id] == entry) }
}

/// How long after a widget tap its step looks for the change, in seconds: as long as its tile waits.
public let lightTogglePollLimit: TimeInterval = lightPendingTTL

/// How often a widget tap re-reads its light while it waits, in seconds.
public let lightTogglePollInterval: TimeInterval = 0.5

/// The widget tap's next step after one re-read of its light.
public enum LightTogglePollStep: Equatable, Sendable {
    /// Home Assistant shows the requested state: clear the pending tap and redraw.
    case reached
    /// Not yet: read again after `lightTogglePollInterval`.
    case wait
    /// Out of time: redraw anyway; the tile's pending rules take it from there.
    case giveUp
}

/// One re-read's verdict (ruling P22). `on` is nil when the re-read failed. Reached when the light
/// is available and shows `turnOn`; out of time at `lightTogglePollLimit`, or at once when the
/// clock moved back (`elapsed` < 0); otherwise wait (a stale, unavailable or failed read is no
/// answer yet).
public func lightTogglePollStep(on: Bool?, available: Bool, turnOn: Bool, elapsed: TimeInterval) -> LightTogglePollStep {
    if available, on == turnOn { return .reached }
    guard elapsed >= 0, elapsed < lightTogglePollLimit else { return .giveUp }
    return .wait
}

/// What is left of the widget tap's wait `elapsed` seconds in, for one re-read (none once the
/// limit passed or the clock moved back).
public func lightTogglePollTimeLeft(elapsed: TimeInterval) -> TimeInterval {
    guard elapsed >= 0 else { return 0 }
    return max(0, lightTogglePollLimit - elapsed)
}

/// `work`'s answer if it comes within `seconds`, else nil (the work is cancelled). With no time
/// left the work never starts.
public func withinTimeLimit<T: Sendable>(_ seconds: TimeInterval,
                                         _ work: @escaping @Sendable () async -> T?) async -> T? {
    guard seconds > 0 else { return nil }
    return await withTaskGroup(of: T?.self) { group in
        group.addTask { await work() }
        group.addTask {
            try? await Task.sleep(for: .seconds(seconds))
            return nil
        }
        let first = await group.next() ?? nil
        group.cancelAll()
        return first
    }
}
