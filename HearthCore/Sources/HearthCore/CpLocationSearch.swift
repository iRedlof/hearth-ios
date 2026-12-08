import Foundation

/// A bounding box around a point (± half a span), for the map `stations` query. Android's AREA_SPAN
/// is ≈ 0.022°.
public func cpBounds(lat: Double, lon: Double, span: Double = 0.022) -> CpBounds {
    CpBounds(swLat: lat - span / 2, swLon: lon - span / 2, neLat: lat + span / 2, neLon: lon + span / 2)
}

/// The `waitlist/join` body for a chosen location — joins every charger there, as the CP app does.
/// Ported from Android `cpJoinBody`.
public func cpJoinBody(_ loc: CpLocation, screenWidth: Int = 1080, screenHeight: Int = 2048) -> [String: Any] {
    ["neLat": loc.bounds.neLat, "neLon": loc.bounds.neLon, "swLat": loc.bounds.swLat, "swLon": loc.bounds.swLon,
     "screenWidth": screenWidth, "screenHeight": screenHeight,
     "deviceLocationLat": NSNull(), "deviceLocationLon": NSNull(),
     "deviceIds": loc.deviceIds, "deviceData": [:], "mobileFilter": [:]]
}

/// A place Home Assistant already knows (`zone.*`: Home, Work…), offered on "Pick your place" so the
/// charger's place needs no typing.
public struct HaZone: Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let latitude: Double
    public let longitude: Double

    public init(id: String, name: String, latitude: Double, longitude: Double) {
        self.id = id; self.name = name; self.latitude = latitude; self.longitude = longitude
    }

    public var isHome: Bool { id == "zone.home" }
}

/// The zones in a Home Assistant state list that have a position: any other place (Work first)
/// before Home, since a work charger is the usual one. An error body offers none.
public func haZones(_ statesJSON: String) -> [HaZone] {
    guard let data = statesJSON.data(using: .utf8),
          let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }
    let zones: [HaZone] = rows.compactMap { row in
        guard let id = row["entity_id"] as? String, id.hasPrefix("zone."),
              let attributes = row["attributes"] as? [String: Any],
              let lat = (attributes["latitude"] as? NSNumber)?.doubleValue,
              let lon = (attributes["longitude"] as? NSNumber)?.doubleValue,
              attributes["passive"] as? Bool != true else { return nil }
        let name = (attributes["friendly_name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Place"
        return HaZone(id: id, name: name, latitude: lat, longitude: lon)
    }
    func rank(_ zone: HaZone) -> Int { zone.isHome ? 2 : (zone.name.lowercased().contains("work") ? 0 : 1) }
    return zones.sorted { (rank($0), $0.name) < (rank($1), $1.name) }
}

/// "Pick your place" words for the suggestions that need no typing.
public enum CpPlaceText {
    public static let nearMe = "Near me"
    public static let nearMeDetail = "Uses this phone's location once"
    public static func zone(_ zone: HaZone) -> String { "Near \(zone.name)" }
    public static let zoneDetail = "A place in your Home Assistant"
    public static let suggestions = "No typing needed"
    public static let locationOff = "Location is off for Hearth. Allow it in Settings, or type the place."
    public static let locationFailed = "Couldn't find where you are. Try again, or type the place."
}
