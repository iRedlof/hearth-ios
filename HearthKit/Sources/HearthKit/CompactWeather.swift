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
