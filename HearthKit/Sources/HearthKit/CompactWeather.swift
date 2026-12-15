import Foundation

/// Home Assistant's weather conditions → SF Symbol and the word the compact widget shows.
private let compactWeatherTable: [String: (glyph: String, word: String)] = [
    "clear-night": ("moon.stars.fill", "Clear"),
    "cloudy": ("cloud.fill", "Cloudy"),
    "exceptional": ("exclamationmark.triangle.fill", "Exceptional"),
    "fog": ("cloud.fog.fill", "Fog"),
    "hail": ("cloud.hail.fill", "Hail"),
    "lightning": ("cloud.bolt.fill", "Lightning"),
    "lightning-rainy": ("cloud.bolt.rain.fill", "Storms"),
    "partlycloudy": ("cloud.sun.fill", "Partly cloudy"),
    "pouring": ("cloud.heavyrain.fill", "Pouring"),
    "rainy": ("cloud.rain.fill", "Rainy"),
    "snowy": ("cloud.snow.fill", "Snowy"),
    "snowy-rainy": ("cloud.sleet.fill", "Sleet"),
    "sunny": ("sun.max.fill", "Sunny"),
    "windy": ("wind", "Windy"),
    "windy-variant": ("wind", "Windy"),
]

/// The SF Symbol for an HA weather condition; an unknown condition draws a cloud.
public func compactWeatherGlyph(_ condition: String) -> String {
    compactWeatherTable[condition.lowercased()]?.glyph ?? "cloud.fill"
}

/// The plain word: "partlycloudy" → "Partly cloudy", "clear-night" → "Clear"; unknown → its own words.
public func compactWeatherWord(_ condition: String) -> String {
    if let known = compactWeatherTable[condition.lowercased()] { return known.word }
    return condition.replacingOccurrences(of: "-", with: " ")
        .replacingOccurrences(of: "_", with: " ").lowercased().capitalizedFirst
}

// MARK: - The outside weather reading (R5)

/// Which `weather.*` entity the compact Thermostat's header reads. Kept in the App Group, not in
/// `HaConfig`, and never part of the Thermostat's ticket evidence.
public enum CompactWeatherChoice: Codable, Sendable, Equatable {
    /// The first `weather.*` entity by entity id, found by `compactFirstWeatherTemplate` on each read.
    case auto
    /// No outside weather.
    case none
    /// This entity.
    case entity(String)
}

/// Why an outside reading was refused before any entity was asked for.
public enum CompactWeatherError: Error, Equatable {
    /// The template or the saved choice named something that isn't a `weather.*` entity id.
    case notAWeatherEntity(String)
}

/// The "Automatic" row's id in the entity picker: no dot, so it can't be a Home Assistant entity id.
public let compactWeatherAutomaticID = "automatic"

/// Renders the first `weather.*` entity id, sorted by entity id, or "" when the home has none.
public let compactFirstWeatherTemplate =
    "{{ (states.weather | sort(attribute='entity_id') | map(attribute='entity_id') | first) or '' }}"

/// A HA weather entity id: `weather.` then lowercase letters, digits and underscores.
public func compactIsWeatherEntityID(_ id: String) -> Bool {
    let prefix = "weather."
    guard id.hasPrefix(prefix), id.count > prefix.count else { return false }
    return id.dropFirst(prefix.count).allSatisfy { ($0.isASCII && ($0.isLowercase || $0.isNumber)) || $0 == "_" }
}

/// The picker's selection for a choice: the Automatic row, "" (None) or the entity id.
public func compactWeatherSelectionID(_ choice: CompactWeatherChoice) -> String {
    switch choice {
    case .auto: compactWeatherAutomaticID
    case .none: ""
    case .entity(let id): id
    }
}

/// The choice a picker row stands for.
public func compactWeatherChoice(selectionID id: String) -> CompactWeatherChoice {
    switch id {
    case compactWeatherAutomaticID: .auto
    case "": .none
    default: .entity(id)
    }
}

/// One weather entity's `GET /api/states/<id>` reply: the state is the condition, and
/// `attributes.temperature` must be a finite number. Unavailable, unknown or unreadable → nil.
public func compactOutside(stateJson: Data) -> CompactOutside? {
    guard let reply = try? JSONDecoder().decode(CompactWeatherReply.self, from: stateJson),
          !["", "unavailable", "unknown"].contains(reply.state.lowercased()),
          let temperature = climateNumber(reply.temperature) else { return nil }
    return CompactOutside(temperature: temperature, condition: reply.state)
}

/// Reads the outside weather for `choice`: nothing for `.none`, the entity's state for `.entity`,
/// and for `.auto` one template render, then that entity's state. Transport failures and a reply
/// that isn't a weather entity id are thrown so the caller can log them.
public func compactOutsideReading(_ choice: CompactWeatherChoice,
                                  template: @Sendable (String) async throws -> String,
                                  state: @Sendable (String) async throws -> String) async throws -> CompactOutside? {
    let id: String
    switch choice {
    case .none: return nil
    case .entity(let chosen): id = chosen
    case .auto:
        id = try await template(compactFirstWeatherTemplate).trimmingCharacters(in: .whitespacesAndNewlines)
        if id.isEmpty { return nil }
    }
    guard compactIsWeatherEntityID(id) else { throw CompactWeatherError.notAWeatherEntity(id) }
    return compactOutside(stateJson: Data(try await state(id).utf8))
}

private struct CompactWeatherReply: Decodable {
    let state: String
    let temperature: Double?
    private enum Keys: String, CodingKey { case state, attributes }
    private enum AttributeKeys: String, CodingKey { case temperature }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Keys.self)
        state = try values.decode(String.self, forKey: .state)
        let attributes = try? values.nestedContainer(keyedBy: AttributeKeys.self, forKey: .attributes)
        // "n/a" or any other non-number is no reading, not a failed decode.
        temperature = (try? attributes?.decodeIfPresent(Double.self, forKey: .temperature)) ?? nil
    }
}
