import Foundation

/// What Hearth may send in the garage run in which it is stopped right after the Close. Everything not named here is a fault.
/// Only in a throwaway tree. Foundation alone, so it is tried on the Mac against a real log and broken copies of it.
enum GarageRunRule {
    static let garage = "cover.garage_door"
    /// Goodnight's own lights step, which can leave together with the Close.
    static let lights: Set<String> = ["light.kitchen", "light.living_room", "light.bedroom", "light.porch", "light.corner_lamp"]
    /// Not commands to the house: a read, Hearth's own diagnostics, its push registration.
    static let harmless: Set<String> = ["/api/template", "/api/hearth_brain/sandbox/phone/diagnostics", "/api/hearth_brain/sandbox/phone/push"]
    static let command = "/api/hearth_brain/sandbox/phone/command"
    private static let services = "/api/services/"

    /// `entries`: the stub's log of the whole run. `reopened`: the log's place when Hearth was opened again. Empty: as expected.
    static func faults(_ entries: [[String: Any]], reopened: Int) -> [String] {
        let stops = entries.indices.filter { (entries[$0]["event"] as? [String: Any])?["safetyStop"] as? String == "stopped-Close" }
        guard stops.count == 1, let stop = stops.first else { return ["Hearth was stopped \(stops.count) times, not once"] }
        var faults: [String] = [], closes = 0, lightsOff = 0, rechecks = 0
        for (i, entry) in entries.enumerated() {
            guard let method = entry["method"] as? String, method != "GET" else { continue }
            let path = entry["path"] as? String ?? "?", body = entry["body"] as? [String: Any] ?? [:], ids = entities(body)
            let what = "\(method) \(path) \(ids.joined(separator: ",")) \(i < stop ? "before" : "after") the stop"
            guard method == "POST" else { faults.append(what); continue }
            if harmless.contains(path) { continue }
            if path == command, body["command"] as? String == "checkPlugs", (entry["seq"] as? Int ?? -1) > reopened, i > stop {
                rechecks += 1; continue
            }
            guard i < stop else { faults.append(what); continue }
            switch path {
            case services + "cover/close_cover" where ids == [garage]: closes += 1
            case services + "light/turn_off" where !ids.isEmpty && lights.isSuperset(of: ids): lightsOff += 1
            default: faults.append(what)
            }
        }
        if closes != 1 { faults.append("\(closes) Closes for the garage, not one") }
        if lightsOff > 1 { faults.append("\(lightsOff) times lights off, not once at most") }
        if rechecks > 1 { faults.append("\(rechecks) plug checks after the reopening, not one at most") }
        return faults
    }

    /// The things a command names: one, several with commas, or a list. Anything else it could be aimed at (an area) counts as unknown.
    private static func entities(_ body: [String: Any]) -> [String] {
        let id = body["entity_id"], extra = body.keys.filter { ["area_id", "device_id", "floor_id", "label_id", "target"].contains($0) }
        let named = (id as? [String]) ?? (id as? String)?.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } ?? []
        return named + extra.sorted()
    }
}
