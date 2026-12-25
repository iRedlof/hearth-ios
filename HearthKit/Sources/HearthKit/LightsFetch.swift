import Foundation

/// The Lights widget's payload. `lights` is the list `summary` was built from (last known after a
/// failed read).
public struct LightsSnapshot: Sendable, Equatable {
    public let summary: LightsSummary; public let checkedAt: String
    public let state: TileSnapshotState; public let error: String?
    public let lights: [Light]
    public init(summary: LightsSummary, checkedAt: String, state: TileSnapshotState = .ready, error: String? = nil,
                lights: [Light] = []) {
        self.summary = summary; self.checkedAt = checkedAt; self.state = state; self.error = error
        self.lights = lights
    }
    public static let loading = LightsSnapshot(summary: lightsSummary([], now: .now), checkedAt: "", state: .loading)

    private static let sampleLights = [
        Light(id: "light.sample-kitchen", name: "Kitchen", on: true, percent: 80, since: nil, rgb: 0xFFFF_D27F),
        Light(id: "light.sample-living", name: "Living Room", on: true, percent: 45, since: nil, rgb: 0xFF7F_B0FF),
        Light(id: "light.sample-desk", name: "Desk Lamp", on: true, percent: 100, since: nil, rgb: nil),
        Light(id: "light.sample-porch", name: "Porch", on: false, percent: nil, since: nil, rgb: nil),
        Light(id: "light.sample-hall", name: "Hallway", on: false, percent: nil, since: nil, rgb: nil),
    ]
    public static let sample = LightsSnapshot(summary: lightsSummary(sampleLights, now: Date(), pinned: ["light.sample-porch"]),
                                              checkedAt: "9:41 AM", lights: sampleLights)
}

/// Live lights via `LIGHTS_TEMPLATE`, with the "always show" pinned set from config. A failed read
/// keeps the lights of `previous` as last known.
public func fetchLightsSnapshot(_ config: HaConfig?, now: Date = Date(), previous: LightsSnapshot? = nil,
    read: (@Sendable () async throws -> String)? = nil) async -> LightsSnapshot {
    guard let config, config.carReady else { return mapLightsSnapshot(config, reply: .success("[]"), now: now) }
    let reply: Result<String, HaError>
    do {
        let json: String
        if let read { json = try await read() } else { json = try await HaClient(config).template(LIGHTS_TEMPLATE) }
        reply = .success(json)
    } catch { reply = .failure(HaError(tileReadError(error))) }
    return mapLightsSnapshot(config, reply: reply, previous: previous, now: now)
}

/// The rows of a lights reading: an array of `light.*` rows, each in a state Hearth knows.
private func lightsReadingRows(_ json: String) throws -> [[String: Any]] {
    let states = ["on", "off", "unknown", "unavailable"]
    guard let data = json.data(using: .utf8),
          let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]],
          rows.allSatisfy({ ($0["entity_id"] as? String)?.hasPrefix("light.") == true &&
              states.contains($0["state"] as? String ?? "") }) else {
        throw HaError("Unexpected lights reading")
    }
    return rows
}

/// Throws unless `json` is a well-formed lights reading. Only a reading that passes may be saved
/// as last known.
public func validateLightsReading(_ json: String) throws {
    _ = try lightsReadingRows(json)
}

/// A successful reply is the lights as they are now. A failed one keeps the lights `previous`
/// knew, by name, as last known: none of them reporting, so none can be toggled or read as on/off.
public func mapLightsSnapshot(_ config: HaConfig?, reply: Result<String, HaError>,
    previous: LightsSnapshot? = nil, now: Date = Date()) -> LightsSnapshot {
    guard let config, config.carReady else {
        return LightsSnapshot(summary: lightsSummary([], now: now), checkedAt: "", state: .setup)
    }
    do {
        let json = try reply.get()
        _ = try lightsReadingRows(json)   // a malformed reply fails the read
        let lights = lightsFromTemplate(json)
        return LightsSnapshot(summary: lightsSummary(lights, now: now, pinned: config.lightPins),
                              // Nothing left once groups and segments are dropped (a reply of only
                              // Hue rooms and zones, QA-119) is no lights, not a ready card of none.
                              checkedAt: widgetClock(now), state: lights.isEmpty ? .empty : .ready, lights: lights)
    } catch {
        let lights = lightsLastKnown(previous)
        return LightsSnapshot(summary: lightsSummary(lights, now: now, pinned: config.lightPins),
                              checkedAt: "", state: .failed, error: tileReadError(error), lights: lights)
    }
}

/// Every light a snapshot that was read (or was itself last known) names, none of them reporting.
/// Each keeps its area and dimmability. A snapshot that never held a reading (not set up, still
/// loading) knows no lights; one built without `lights` falls back to its summary's names.
func lightsLastKnown(_ previous: LightsSnapshot?) -> [Light] {
    guard let previous, [.ready, .empty, .failed].contains(previous.state) else { return [] }
    guard previous.lights.isEmpty else {
        return previous.lights.map {
            Light(id: $0.id, name: $0.name, on: false, percent: nil, since: nil, available: false,
                  area: $0.area, dimmable: $0.dimmable)
        }
    }
    let summary = previous.summary
    return (summary.on + summary.pinned + summary.off).map {
        Light(id: $0.id, name: $0.name, on: false, percent: nil, since: nil, available: false)
    }
}
