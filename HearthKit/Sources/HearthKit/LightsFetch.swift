import Foundation

/// The lights in Home Assistant's last good reply, and when they were asked for.
public struct LightsLastReading: Sendable, Equatable {
    public let lights: [Light]
    public let askedAt: Date

    public init(lights: [Light], askedAt: Date) { self.lights = lights; self.askedAt = askedAt }
}

/// The Lights widget's payload. `lights` is the list `summary` was built from (last known after a
/// failed read).
public struct LightsSnapshot: Sendable, Equatable {
    public let summary: LightsSummary; public let checkedAt: String
    public let state: TileSnapshotState; public let error: String?
    public let lights: [Light]
    /// The reading behind this snapshot, on/off and all; after a failed read, the last good one. Only for
    /// what may say "was on": `lights` never shows an old state as the state now.
    public let lastReading: LightsLastReading?
    public init(summary: LightsSummary, checkedAt: String, state: TileSnapshotState = .ready, error: String? = nil,
                lights: [Light] = [], lastReading: LightsLastReading? = nil) {
        self.summary = summary; self.checkedAt = checkedAt; self.state = state; self.error = error
        self.lights = lights; self.lastReading = lastReading
    }
    public static let loading = LightsSnapshot(summary: lightsSummary([], now: .now), checkedAt: "", state: .loading)

    private static let sampleLights = [
        Light(id: "light.kitchen", name: "Kitchen Ceiling", on: true, percent: 80, since: nil, rgb: 0xFFFF_D27F, area: "Kitchen"),
        Light(id: "light.pantry", name: "Pantry", on: false, percent: nil, since: nil, area: "Kitchen"),
        Light(id: "light.living", name: "Floor Lamp", on: true, percent: 45, since: nil, rgb: 0xFF7F_B0FF, area: "Living Room"),
        Light(id: "light.desk", name: "Desk Lamp", on: true, percent: 100, since: nil, area: "Office"),
        Light(id: "light.bedroom", name: "Bedside Lamp", on: false, percent: nil, since: nil, area: "Bedroom"),
        Light(id: "light.hall", name: "Hallway", on: false, percent: nil, since: nil, area: "Hallway"),
        Light(id: "light.porch", name: "Porch", on: false, percent: nil, since: nil, area: "Porch"),
    ]
    public static let sample = LightsSnapshot(summary: lightsSummary(sampleLights, now: Date(), pinned: ["light.porch"]),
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
        let rows = try lightsReadingRows(json)
        let lights = lightsFromTemplate(json)
        return LightsSnapshot(summary: lightsSummary(lights, now: now, pinned: config.lightPins),
                              checkedAt: widgetClock(now), state: rows.isEmpty ? .empty : .ready, lights: lights,
                              lastReading: LightsLastReading(lights: lights, askedAt: now))
    } catch {
        let lights = lightsLastKnown(previous)
        return LightsSnapshot(summary: lightsSummary(lights, now: now, pinned: config.lightPins),
                              checkedAt: "", state: .failed, error: tileReadError(error), lights: lights,
                              lastReading: previous?.lastReading)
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
