import Foundation

/// The lights (a `light.*` entity): on/off, brightness %, since when, colour, its Home Assistant area and
/// whether it dims (any colour mode besides `onoff`). Ported from Android
/// `LightsState.kt` (the Android grid-math is replaced by SwiftUI `LazyVGrid`).
public let LIGHTS_TEMPLATE = """
{%- set ns = namespace(out=[]) -%}
{%- for l in states.light -%}
  {%- set ns.out = ns.out + [{'entity_id': l.entity_id, 'state': l.state, 'name': l.name,
      'brightness': l.attributes.brightness | default(none), 'since': l.last_changed.isoformat(),
      'group': l.attributes.entity_id is defined, 'hue_group': l.attributes.is_hue_group | default(false) == true,
      'members': l.attributes.lights is defined and l.attributes.lights is not string,
      'rgb': l.attributes.rgb_color | default(none), 'area': area_name(l.entity_id),
      'dimmable': (l.attributes.supported_color_modes | default([], true) | reject('eq', 'onoff') | list | count) > 0}] -%}
{%- endfor -%}
{{ ns.out | tojson }}
"""

public struct Light: Sendable, Equatable {
    public let id: String; public let name: String; public let on: Bool
    public let percent: Int?; public let since: Date?; public let rgb: UInt32?; public let available: Bool
    /// The light's Home Assistant area name; nil when it has none (shown under "Other").
    public let area: String?
    public let dimmable: Bool
    public init(id: String, name: String, on: Bool, percent: Int?, since: Date?, rgb: UInt32? = nil, available: Bool = true,
                area: String? = nil, dimmable: Bool = false) {
        self.id = id; self.name = name; self.on = on; self.percent = percent; self.since = since; self.rgb = rgb
        self.available = available; self.area = area; self.dimmable = dimmable
    }
}

public struct LightView: Sendable, Equatable {
    public let id: String; public let name: String; public let status: String; public let on: Bool
    public let percent: Int?; public let tile: String; public let rgb: UInt32?; public let available: Bool
    public init(id: String, name: String, status: String, on: Bool, percent: Int?, tile: String, rgb: UInt32?, available: Bool = true) {
        self.id = id; self.name = name; self.status = status; self.on = on; self.percent = percent; self.tile = tile; self.rgb = rgb
        self.available = available
    }
}

public struct LightsSummary: Sendable, Equatable {
    public let headline: String; public let on: [LightView]; public let pinned: [LightView]
    public let onCount: Int; public let offCount: Int; public let off: [LightView]
    public init(headline: String, on: [LightView], pinned: [LightView], onCount: Int, offCount: Int, off: [LightView]) {
        self.headline = headline; self.on = on; self.pinned = pinned
        self.onCount = onCount; self.offCount = offCount; self.off = off
    }
}

public func lightView(_ l: Light, now: Date, zone: TimeZone = .current, locale: Locale = .current) -> LightView {
    if !l.available {
        return LightView(id: l.id, name: l.name, status: "Unavailable", on: false, percent: nil,
                         tile: "Unavailable", rgb: nil, available: false)
    }
    let since = sinceLabel(l.since, now: now, zone: zone, locale: locale)
    let status = l.on
        ? ["On", l.percent.map { "\($0)%" }, since].compactMap { $0 }.joined(separator: " · ")
        : ["Off", since].compactMap { $0 }.joined(separator: " · ")
    return LightView(id: l.id, name: l.name, status: status, on: l.on,
                     percent: l.on ? l.percent : nil, tile: l.on ? (since ?? "On") : "Off", rgb: l.rgb)
}

/// The card: headline, the on-lights (not pinned), the always-shown pinned set, counts, and the
/// hidden-off lights. Ported from Android `lightsSummary`.
public func lightsSummary(_ lights: [Light], now: Date, zone: TimeZone = .current, locale: Locale = .current,
                          pinned: Set<String> = []) -> LightsSummary {
    let on = lights.filter { $0.available && $0.on }.sorted { $0.name.lowercased() < $1.name.lowercased() }
    let unavailable = lights.filter { !$0.available }.sorted { $0.name.lowercased() < $1.name.lowercased() }
    let always = lights.filter { pinned.contains($0.id) }.sorted { $0.name.lowercased() < $1.name.lowercased() }
    let headline = on.isEmpty ? (lights.isEmpty ? "No lights found" :
        unavailable.isEmpty ? "All off" : "\(unavailable.count) unavailable")
        : (on.count == 1 ? "\(on[0].name) on" : "\(on.count) on")
    let offUnpinned = lights.filter { $0.available && !$0.on && !pinned.contains($0.id) }.sorted { $0.name.lowercased() < $1.name.lowercased() }
    return LightsSummary(
        headline: headline,
        on: (on + unavailable).filter { !pinned.contains($0.id) }.map { lightView($0, now: now, zone: zone, locale: locale) },
        pinned: always.map { lightView($0, now: now, zone: zone, locale: locale) },
        onCount: on.count,
        offCount: offUnpinned.count,
        off: offUnpinned.map { lightView($0, now: now, zone: zone, locale: locale) })
}

private let lightSegment = try! NSRegularExpression(pattern: "\\bsegment\\s*\\d+\\b", options: .caseInsensitive)
private func hasSegment(_ s: String) -> Bool {
    lightSegment.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
}

/// A group light, which turns its members off with it (Android's `lightIsGroup`): HA's light groups
/// (an `entity_id` member list), Hue rooms and zones (`is_hue_group`, QA-119), and groups that list
/// their member `lights`. A reply from an older template has no `hue_group`/`members`: not a group.
func lightIsGroup(_ o: [String: Any]) -> Bool {
    ["group", "hue_group", "members"].contains { o[$0] as? Bool ?? false }
}

/// A light to show or switch on its own: a `LIGHTS_TEMPLATE` row that isn't a group (`lightIsGroup`) or
/// an LED strip's segment. The one rule for the Lights widget, All lights and Goodnight (QA-202).
func lightIsSingle(_ o: [String: Any]) -> Bool {
    let id = (o["entity_id"] as? String) ?? ""
    return !id.isEmpty && !lightIsGroup(o) && !hasSegment((o["name"] as? String) ?? "")
        && !hasSegment(id.replacingOccurrences(of: "_", with: " "))
}

/// Parse `LIGHTS_TEMPLATE`'s reply: omit groups (`lightIsGroup`)/LED segments, retain unavailable
/// lights. A reply from the older template (no `area`/`dimmable`) still parses: no area, not dimmable.
public func lightsFromTemplate(_ json: String) -> [Light] {
    guard let data = json.data(using: .utf8),
          let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }
    return arr.compactMap { o in
        let state = (o["state"] as? String) ?? ""
        let id = (o["entity_id"] as? String) ?? ""
        let name = (o["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? id
        guard ["on", "off", "unavailable", "unknown"].contains(state), lightIsSingle(o) else { return nil }
        let brightness = (o["brightness"] as? Double) ?? (o["brightness"] as? Int).map(Double.init)
        var rgb: UInt32?
        if let c = o["rgb"] as? [Int], c.count == 3, c.allSatisfy({ (0...255).contains($0) }) {
            let r = UInt32(c[0]), g = UInt32(c[1]), b = UInt32(c[2])
            rgb = UInt32(0xFF00_0000) | (r << 16) | (g << 8) | b
        }
        return Light(id: id, name: name, on: state == "on",
                     percent: state == "on" ? brightness.flatMap {
                         $0.isFinite && (0...255).contains($0) ? Int(($0 / 255.0 * 100).rounded()) : nil
                     } : nil,
                     since: parseOffsetDateTime(o["since"] as? String), rgb: rgb,
                     available: ["on", "off"].contains(state),
                     area: (o["area"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                     dimmable: o["dimmable"] as? Bool ?? false)
    }
}
