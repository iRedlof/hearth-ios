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

/// How soon the widget re-reads Home Assistant while a tap is pending, in seconds.
let lightsPendingReloadDelay: TimeInterval = 2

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

/// When the widget should next reload: soon while any tap is pending, otherwise nil (the normal policy).
public func lightsNextReload(remaining: [String: LightPending], now: Date) -> Date? {
    remaining.isEmpty ? nil : now.addingTimeInterval(lightsPendingReloadDelay)
}

/// The pending record after a render drops `ids`, the taps it found confirmed or expired. `current`
/// is the record read again just before writing; an entry is dropped only while it is still the one
/// the render evaluated (`evaluated`), so a tap recorded while the widget was drawing (a light tapped
/// again, or tapped for the first time) is never lost.
public func lightsPendingAfterDrop(current: [String: LightPending], ids: Set<String>,
                                   evaluated: [String: LightPending]) -> [String: LightPending] {
    current.filter { id, entry in !(ids.contains(id) && evaluated[id] == entry) }
}
