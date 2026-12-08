import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The saved site's plug counts read from ChargePoint's public station map, which answers with no
/// session (its own map web page shows availability to anyone). Used only while Hearth is signed
/// out of ChargePoint, so the card can still say how many plugs are free beside its "Sign in".
/// Android keeps the site's last floors there; the public map keeps them current instead.
public struct CpPublicAvailability: Codable, Sendable, Equatable {
    public let observedAt: Date
    /// The site selection the counts were read for; counts for another site are never shown.
    public let selectionRevision: String
    public let floors: [CpFloor]
    public let free, inUse, offline, stations: Int

    public init(observedAt: Date, selectionRevision: String, floors: [CpFloor],
                free: Int, inUse: Int, offline: Int, stations: Int) {
        self.observedAt = observedAt; self.selectionRevision = selectionRevision; self.floors = floors
        self.free = free; self.inUse = inUse; self.offline = offline; self.stations = stations
    }

    public var now: CpNow { CpNow(free: free, inUse: inUse, offline: offline, stations: stations) }
}

/// What the store did with a public-map read's counts (`CpStateStore.recordPublicAvailability`).
public enum CpPublicAvailabilityWrite: String, Sendable, Equatable {
    /// Kept: these are the counts the signed-out card may show.
    case kept
    /// Refused: the site was changed (or forgotten) while they were being read.
    case siteChanged
    /// Refused: the store keeps this site's counts from a read asked later (an older reply landed last).
    case newerKept
}

/// The station-map read with no session at all: no cookie, no session token, no account. It names
/// only the saved site's map area, which is what ChargePoint's public map is asked for anyway.
public func cpPublicStationsRequest(_ bounds: CpBounds) throws -> URLRequest {
    guard let url = URL(string: CpClient.MAP + "v2") else { throw URLError(.badURL) }
    var request = URLRequest(url: url, timeoutInterval: 20)
    request.httpMethod = "POST"
    request.httpShouldHandleCookies = false
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue("NA-US", forHTTPHeaderField: "cp-region")
    request.httpBody = try JSONSerialization.data(withJSONObject: ["map_data": [
        "sw_lon": bounds.swLon, "ne_lat": bounds.neLat, "ne_lon": bounds.neLon, "sw_lat": bounds.swLat,
        "screen_width": 1080, "screen_height": 2048, "filter": [String: Any](), "mfhs": [String: Any]()]])
    return request
}
