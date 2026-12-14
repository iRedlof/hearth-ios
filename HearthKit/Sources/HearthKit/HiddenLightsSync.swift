import Foundation

// Settings › Widgets › Lights › Hidden lights: the suggester's pass recorded into the stored
// decisions, and the page's rows. The app does the reads (`HiddenLightsRefresher`); these rules
// decide what may be saved and how the list reads.

/// The decisions to save after one suggestion pass, or nil to save nothing. Nothing is recorded
/// when the registry read failed or no lights were read: recording `autoShown` for every light
/// then would freeze "no suggestions" forever, so the next pass must retry instead. Otherwise every
/// old "Always show" pin (`pinned`) without a decision is first recorded as `manualShown` (it was
/// the user's explicit choice; ruling P23), then every light without a decision gets one
/// (`mergingLightVisibility`); existing ones are kept.
public func syncedLightVisibility(existing: [String: LightVisibility], lights: [Light],
                                  registry: Result<HaLightRegistry, HaError>,
                                  pinned: Set<String> = []) -> [String: LightVisibility]? {
    guard !lights.isEmpty, case .success(let registry) = registry else { return nil }
    let seeded = pinned.reduce(into: existing) { merged, id in
        if merged[id] == nil { merged[id] = .manualShown }
    }
    let suggested = Set(suggestHiddenLights(lights, registry: registry).keys)
    return mergingLightVisibility(seeded, lightIds: lights.map(\.id), suggested: suggested)
}

/// One row of the Hidden lights page: a light, its switch (on = shown) and, for a light the
/// suggester hid, the reason under its name beside the "Suggested" tag.
public struct HiddenLightsRow: Equatable, Sendable {
    public let id: String
    public let name: String
    /// The light's area, or `lightsRoomFallback` when it has none.
    public let room: String
    public let shown: Bool
    /// The suggestion's reason text, only while the light is `autoHidden` (a manual choice drops it).
    public let suggestion: String?

    public init(id: String, name: String, room: String, shown: Bool, suggestion: String?) {
        self.id = id; self.name = name; self.room = room; self.shown = shown; self.suggestion = suggestion
    }
}

/// Every light as a row: hidden rows first (those with the "Suggested" tag leading them), then the
/// shown rows; inside each band room A–Z (no area last, as "Other"), then name, then `entity_id`.
/// Hidden rows lead even without this visit's reasons (a failed registry read), so they never
/// scatter. A light with no decision yet reads as shown.
public func hiddenLightsRows(_ lights: [Light], visibility: [String: LightVisibility],
                             suggestions: [String: HiddenLightSuggestion]) -> [HiddenLightsRow] {
    lights.map { light in
        let decision = visibility[light.id]
        return (light, HiddenLightsRow(
            id: light.id, name: light.name, room: roomName(light) ?? lightsRoomFallback,
            shown: !(decision?.isHidden ?? false),
            suggestion: decision == .autoHidden ? suggestions[light.id]?.text : nil))
    }
    .sorted { a, b in hiddenLightsRowPrecedes(a.0, a.1, b.0, b.1) }
    .map(\.1)
}

private func hiddenLightsRowPrecedes(_ a: Light, _ rowA: HiddenLightsRow, _ b: Light, _ rowB: HiddenLightsRow) -> Bool {
    if rowA.shown != rowB.shown { return !rowA.shown }
    let suggestedA = rowA.suggestion != nil, suggestedB = rowB.suggestion != nil
    if suggestedA != suggestedB { return suggestedA }
    let room = roomCompare(roomName(a), roomName(b))
    if room != 0 { return room < 0 }
    let name = lightsNameCompare(a.name, b.name)
    if name != 0 { return name < 0 }
    return scalarOrder(a.id, b.id)
}

/// The App Group key of the last successful suggestion pass (seconds since 1970).
public let hiddenLightsLastRunKey = "hiddenLights.lastRun"

/// How long after a successful pass app-active skips the next one.
public let hiddenLightsSyncInterval: TimeInterval = 6 * 60 * 60

/// Whether app-active runs a suggestion pass: never run, `hiddenLightsSyncInterval` since the last
/// successful one, or a clock that moved back past it. The stamp is written only after a
/// successful pass, so a failed one retries on the next app-active.
public func hiddenLightsSyncDue(lastRun: Date?, now: Date) -> Bool {
    guard let lastRun else { return true }
    let elapsed = now.timeIntervalSince(lastRun)
    return elapsed < 0 || elapsed >= hiddenLightsSyncInterval
}

/// How many entries of the stored `hiddenLightsJson` its decode dropped (values Hearth doesn't
/// know), or nil when the store isn't a JSON object at all (then every decision it held is lost).
/// A blank store holds nothing, so it loses nothing. For a count-only diagnostic log.
public func lightVisibilityDroppedEntries(_ json: String) -> Int? {
    guard !json.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return 0 }
    guard let data = json.data(using: .utf8),
          let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
    let kept = object.values.filter { ($0 as? String).flatMap(LightVisibility.init(rawValue:)) != nil }.count
    return object.count - kept
}

/// What stopped a suggestion pass, and the Hidden lights page's line for it. Nothing was recorded;
/// the pass runs again next time.
public enum HiddenLightsFailure: Equatable, Sendable {
    /// The entity or device registry could not be read.
    case registryRead
    /// The lights could not be read (the page then lists the last-known lights).
    case lightsRead
    /// The pass's decisions could not be saved.
    case save

    public var message: String {
        switch self {
        case .registryRead: "Couldn't read Home Assistant's entity list. Suggestions will run next time."
        case .lightsRead: "Couldn't read your lights from Home Assistant."
        case .save: "Couldn't save. Try again."
        }
    }
}
