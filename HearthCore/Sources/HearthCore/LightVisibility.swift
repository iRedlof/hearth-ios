import Foundation

/// One light's hidden decision, stored in `HaConfig.hiddenLightsJson` as `{"light.x":"autoHidden"}`.
/// A manual choice (the user's switch) always wins. An auto decision is recorded once, from the
/// suggester's first look at that light, and is never re-evaluated. Android stores the same raw values.
public enum LightVisibility: String, Codable, Sendable {
    case manualShown, manualHidden, autoHidden, autoShown

    /// Left off the Lights widget (All lights still lists it, under Hidden).
    public var isHidden: Bool { self == .manualHidden || self == .autoHidden }
}

public extension HaConfig {
    /// Every recorded decision. An unparsable store reads as no decisions; unknown raw values are dropped.
    var lightVisibility: [String: LightVisibility] { decodeLightVisibility(hiddenLightsJson) }

    /// Lights left off the Lights widget: hidden by the user or by a suggestion.
    var hiddenLightIds: Set<String> { Set(lightVisibility.filter { $0.value.isHidden }.keys) }
}

/// Compact JSON with keys sorted by `<`, e.g. `{"light.a":"manualShown","light.b":"autoHidden"}`.
/// Android asserts the identical string.
public func encodeLightVisibility(_ v: [String: LightVisibility]) -> String {
    let pairs = v.keys.sorted().compactMap { id -> String? in
        guard let key = jsonString(id), let value = jsonString(v[id]?.rawValue ?? "") else { return nil }
        return key + ":" + value
    }
    return "{" + pairs.joined(separator: ",") + "}"
}

/// Adds a decision for each light that has none: `autoHidden` when suggested, else `autoShown`.
/// Existing decisions, manual or auto, are kept as they are (auto decisions are frozen).
/// Call only after a successful suggestion pass (HearthKit's `syncedLightVisibility` guards this):
/// merged after a failed registry read, every light would be frozen as `autoShown` and never
/// suggested again.
public func mergingLightVisibility(_ existing: [String: LightVisibility], lightIds: [String],
                                   suggested: Set<String>) -> [String: LightVisibility] {
    lightIds.reduce(into: existing) { merged, id in
        guard merged[id] == nil else { return }
        merged[id] = suggested.contains(id) ? .autoHidden : .autoShown
    }
}

/// A copy with the user's manual choice for `id`.
public func settingLight(_ existing: [String: LightVisibility], id: String, shown: Bool) -> [String: LightVisibility] {
    existing.merging([id: shown ? .manualShown : .manualHidden]) { _, manual in manual }
}

/// Counts over the lights Home Assistant has now; decisions for removed lights are ignored.
/// `hidden` is manual + auto hidden; `suggested` is the auto hidden share.
public func hiddenLightsCounts(_ v: [String: LightVisibility], lightIds: [String]) -> (hidden: Int, suggested: Int) {
    let current = Set(lightIds).compactMap { v[$0] }
    return (hidden: current.filter(\.isHidden).count, suggested: current.filter { $0 == .autoHidden }.count)
}

/// The Settings › Widgets › Lights row subtitle: "None", "5 hidden" or "5 hidden · 4 suggested".
public func hiddenLightsRowText(hidden: Int, suggested: Int) -> String {
    guard hidden > 0 else { return "None" }
    return suggested > 0 ? "\(hidden) hidden · \(suggested) suggested" : "\(hidden) hidden"
}

private func decodeLightVisibility(_ json: String) -> [String: LightVisibility] {
    guard let data = json.data(using: .utf8),
          let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [:] }
    return object.compactMapValues { ($0 as? String).flatMap(LightVisibility.init(rawValue:)) }
}

private func jsonString(_ text: String) -> String? {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .withoutEscapingSlashes
    return (try? encoder.encode(text)).flatMap { String(data: $0, encoding: .utf8) }
}
