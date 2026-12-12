import Foundation
import HearthCore

/// Reads the station list in a public map reply (`cpPublicStationsRequest`).
///
/// Each station is held to HearthCore's strict gate (`cpOwnedStations`: a positive integer
/// `device_id`, numeric finite `lat`/`lon` on the map), but on its own: a malformed station, or one
/// listed twice, is skipped instead of failing the whole reply, so one odd entry near the owner
/// never hides every site. The stations kept are then parsed by `cpOwnedStations` itself, so the
/// iPhone's parser stays the only one.
///
/// An empty `map_data` (ChargePoint's reply for an area with no stations) is an empty list. A reply
/// that is not a station list at all (no `map_data.stations` array, a provider error, not JSON) is
/// still refused, with HearthCore's structural description (`cpParseFaultDetail`: key
/// paths and type names only, never a value).
enum PublicStationList {
    struct Parsed: Sendable {
        let stations: [CpStation]
        /// Entries in the reply, and how many of them were skipped.
        let total: Int
        let skipped: Int
        /// The kept stations' ports, by charger (`StationPorts`: not in HearthCore's `CpStation`).
        var ports: [Int64: StationPorts] = [:]
    }

    enum Refusal: Error, Sendable, Equatable {
        /// Not a station list; `detail` names the shape only.
        case notAList(detail: String)
        /// A non-empty list in which no station passed the gate.
        case noUsableStation(total: Int)
    }

    static func parse(_ body: String) -> Result<Parsed, Refusal> {
        guard let entries = stationEntries(body) else {
            return .failure(.notAList(detail: cpParseFaultDetail(request: .stationList, body: body)))
        }
        var seen = Set<Int64>()
        var kept: [[String: Any]] = []
        var ports: [Int64: StationPorts] = [:]
        for entry in entries {
            guard let station = entry as? [String: Any], let id = validID(station), seen.insert(id).inserted else {
                continue
            }
            kept.append(station)
            ports[id] = StationPorts.from(station)
        }
        if !entries.isEmpty, kept.isEmpty { return .failure(.noUsableStation(total: entries.count)) }
        guard let stations = strictlyParsed(kept) else {
            return .failure(.notAList(detail: "station list: the kept stations did not re-parse"))
        }
        return .success(Parsed(stations: stations, total: entries.count, skipped: entries.count - kept.count,
                               ports: ports))
    }

    /// `map_data.stations` when the reply is an object with no provider error; nil otherwise.
    /// ChargePoint answers an area with no stations as `{"map_data":{}}`, with no `stations` key
    /// (captured live, 2026-12-09): an empty `map_data` is an empty list. Any other `map_data`
    /// without a `stations` array is still not a list, so a new shape is never read as "none here".
    private static func stationEntries(_ body: String) -> [Any]? {
        guard let root = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any],
              root["error"] == nil, root["error_message"] == nil,
              let map = root["map_data"] as? [String: Any], map["error"] == nil, map["error_message"] == nil else {
            return nil
        }
        if map.isEmpty { return [] }
        return map["stations"] as? [Any]
    }

    /// The station's id when HearthCore's gate accepts it alone (`try?`: a refusal only means
    /// "skip this one"; its reason is the gate's, already counted by the caller).
    private static func validID(_ station: [String: Any]) -> Int64? {
        guard let parsed = strictlyParsed([station]), parsed.count == 1 else { return nil }
        return parsed[0].deviceId
    }

    private static func strictlyParsed(_ stations: [[String: Any]]) -> [CpStation]? {
        guard let data = try? JSONSerialization.data(withJSONObject: ["map_data": ["stations": stations]]) else {
            return nil
        }
        return try? cpOwnedStations(String(decoding: data, as: UTF8.self))
    }
}
