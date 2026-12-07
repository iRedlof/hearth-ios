import Foundation

/// A Home Assistant entity as listed by `GET /api/states` — just the fields a settings
/// picker needs. Mirrors the Android settings entity list (`SettingsModel.kt`).
public struct HaEntity: Sendable, Equatable, Identifiable {
    public let id: String      // entity_id, e.g. "alarm_control_panel.home"
    public let name: String    // friendly_name, else the entity_id
    /// The entity's current state ("off", "closed", "locked"), when the list carried it.
    public let state: String?
    public init(id: String, name: String, state: String? = nil) { self.id = id; self.name = name; self.state = state }

    /// The domain is the part before the first dot (e.g. "alarm_control_panel").
    public var domain: String { String(id.prefix { $0 != "." }) }
}

/// Parse a `GET /api/states` array into entities. Non-array/garbage JSON yields `[]`
/// (HA error bodies like `{"message":...}` or an HTML 502 are not a state list).
public func parseEntities(_ statesJson: String) -> [HaEntity] {
    guard let data = statesJson.data(using: .utf8),
          let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]]
    else { return [] }
    return arr.compactMap { obj in
        guard let id = obj["entity_id"] as? String, !id.isEmpty else { return nil }
        let friendly = (obj["attributes"] as? [String: Any])?["friendly_name"] as? String
        let name = friendly.flatMap { $0.isEmpty ? nil : $0 } ?? id
        return HaEntity(id: id, name: name, state: obj["state"] as? String)
    }
}

/// Entities in one domain (e.g. "alarm_control_panel"), sorted by display name.
public func entitiesInDomain(_ entities: [HaEntity], _ domain: String) -> [HaEntity] {
    entities
        .filter { $0.domain == domain }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
}

/// Entities in any of several domains (e.g. ["sensor","binary_sensor"]), sorted by display name.
public func entitiesInDomains(_ entities: [HaEntity], _ domains: [String]) -> [HaEntity] {
    let set = Set(domains)
    return entities
        .filter { set.contains($0.domain) }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
}

/// `friendly_name` from a single `GET /api/states/<entity>` body (nil if absent/garbage).
func friendlyName(ofStateJson json: String) -> String? {
    guard let data = json.data(using: .utf8),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let attrs = obj["attributes"] as? [String: Any],
          let name = attrs["friendly_name"] as? String, !name.isEmpty else { return nil }
    return name
}

/// Filters a picker list by what the person typed. Every word must appear in the entity's name or
/// id, in any order; case and accents are ignored. A blank search keeps the whole list.
public func entitiesMatching(_ entities: [HaEntity], query: String) -> [HaEntity] {
    let words = query.split(whereSeparator: \.isWhitespace).map { searchFolded(String($0)) }
    guard !words.isEmpty else { return entities }
    return entities.filter { entity in
        let haystack = searchFolded(entity.name) + " " + searchFolded(entity.id)
        return words.allSatisfy { haystack.contains($0) }
    }
}

private func searchFolded(_ text: String) -> String {
    text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
}

/// The names more than one of `entities` carries, folded for comparison. Only these need their
/// entity id shown in a picker: the id is what tells two "Bedroom"s apart.
public func ambiguousEntityNames(_ entities: [HaEntity]) -> Set<String> {
    var seen = Set<String>()
    var repeated = Set<String>()
    for entity in entities {
        let key = pickerNameKey(entity.name)
        if !seen.insert(key).inserted { repeated.insert(key) }
    }
    return repeated
}

/// A picker row's second line: the entity id, only where it is needed. That is where it tells
/// entities with the same name apart, and where the search found the row by its id (so the person
/// can see what matched). An entity that is named by its id, and the None choice, never repeat it.
public func entityPickerSubtitle(_ entity: HaEntity, ambiguous: Set<String>, query: String = "") -> String? {
    guard !entity.id.isEmpty, entity.name != entity.id else { return nil }
    if ambiguous.contains(pickerNameKey(entity.name)) { return entity.id }
    let words = query.split(whereSeparator: \.isWhitespace).map { searchFolded(String($0)) }
    let name = searchFolded(entity.name)
    return words.allSatisfy { name.contains($0) } ? nil : entity.id
}

private func pickerNameKey(_ name: String) -> String {
    searchFolded(name.trimmingCharacters(in: .whitespaces)).lowercased()
}
