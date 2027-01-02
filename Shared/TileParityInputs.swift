import Foundation
import HearthKit

/// Explicit raw replies feed the same mappers as the live providers. The catalog blocks all input.
enum TileParityInputs {
    private static let now = Date(timeIntervalSince1970: 1_793_379_600)
    private static let base = HaConfig(baseUrl: "https://example.com", token: "inert", entityId: "")

    /// Entity ids spelled from the fixture names ("script.movie_time"), so an unreachable read,
    /// which only has the id to name an entity by, still shows the same names as the ready one.
    private static func fixtureIDs(domain: String, names: [String], count: Int) -> [String] {
        (0..<count).map { index in
            let slug = names[index % names.count].lowercased().replacingOccurrences(of: " ", with: "_")
            let round = index / names.count
            return "\(domain).\(slug)" + (round == 0 ? "" : "_\(round + 1)")
        }
    }

    private static func raw(_ id: String, name: String, state: String) -> String {
        let object: [String: Any] = ["entity_id": id, "state": state, "attributes": ["friendly_name": name]]
        return String(data: try! JSONSerialization.data(withJSONObject: object), encoding: .utf8)!
    }

    /// Favourites fixtures: two of four on (warm), all off (calm), twelve ("+8 more"), long names,
    /// not set up, and unreachable with every favourite kept as Unavailable. As Android's
    /// `TileFixtures`: every other favourite is on, and the twelve are `switch.fixture_1…12`
    /// (their names repeat, so the ids are what tells them apart), so both read "6 on of 12".
    static let favouriteStates = ["ready", "off", "overflow", "long_names", "setup", "failed", "many12"]
    private static let favouriteNames = ["Coffee maker", "Bedroom fan", "Corner lamp", "Guest mode"]
    private static let longFavouriteName = "Upstairs primary bedroom reading lamp"
    private static let overflowFavouriteCount = 12

    static func favourites(_ state: String) -> FavSnapshot {
        precondition(favouriteStates.contains(state))
        var config = base
        let ids = state == "overflow" || state == "many12"
            ? (1...overflowFavouriteCount).map { "switch.fixture_\($0)" }
            : fixtureIDs(domain: "switch", names: favouriteNames, count: favouriteNames.count)
        config.favouriteIdsJson = String(data: try! JSONEncoder().encode(ids), encoding: .utf8)!
        let replies = Dictionary(uniqueKeysWithValues: ids.enumerated().map { index, id in
            (id, state == "failed" ? Result<String, HaError>.failure(HaError(unreachable)) :
                .success(raw(id, name: state == "long_names" ? longFavouriteName
                    : state == "many12" ? manyLightNames(overflowFavouriteCount)[index]
                    : favouriteNames[index % favouriteNames.count],
                             state: state != "off" && index.isMultiple(of: 2) ? "on" : "off")))
        })
        return mapFavouritesSnapshot(state == "setup" ? nil : config, replies: replies, now: now)
    }

    /// Lights fixtures: three on (warm), all off (calm), ten on ("+6 more"), long names, not set
    /// up, and unreachable with the ready lights kept as last known.
    static let lightStates = ["ready", "off", "overflow", "long_names", "setup", "failed", "many41", "many112"]
    /// The memory guard's houses (`ParityBudgetScreen`): a full house of lights, with
    /// names of usual lengths, half of them on.
    private static func manyLightNames(_ count: Int) -> [String] {
        let rooms = ["Upper Corridor", "Library", "Veranda", "Winter Room", "Gallery", "Balcony", "Greenhouse",
                     "Loft", "Garden Shed Storage", "Studio", "Alcove", "Reading Nook", "Back Stairs", "Breakfast Table"]
        return (0..<count).map { "\(rooms[$0 % rooms.count]) Lights \($0 / rooms.count + 1)" }
    }
    private static let unreachable = "Can't reach Home Assistant"
    private static let lightNames = ["Kitchen", "Living room", "Desk lamp"]
    private static let longLightName = "Upstairs primary bedroom reading lamp"
    private static let overflowLightCount = 10

    static func lights(_ state: String) -> LightsSnapshot {
        precondition(lightStates.contains(state))
        let many = state.hasPrefix("many") ? Int(state.dropFirst(4)) : nil
        let count = many ?? (state == "overflow" ? overflowLightCount : lightNames.count)
        let names = many.map(manyLightNames)
        let rows: [[String: Any]] = (0..<count).map { index in
            ["entity_id": "light.fixture_\(index + 1)",
             "name": names?[index] ?? (state == "long_names" ? longLightName : lightNames[index % lightNames.count]),
             "state": state == "off" || (many != nil && index % 2 == 1) ? "off" : "on", "brightness": 204, "group": false]
        }
        let json = String(data: try! JSONSerialization.data(withJSONObject: rows), encoding: .utf8)!
        let ready = mapLightsSnapshot(base, reply: .success(json), now: now)
        switch state {
        case "setup": return mapLightsSnapshot(nil, reply: .success(json), now: now)
        case "failed": return mapLightsSnapshot(base, reply: .failure(HaError(unreachable)), previous: ready, now: now)
        default: return ready
        }
    }

    /// The paged Lights widget on the 41-light parity fixture (`LightsParityFixture`, Appendix A) with
    /// scenario A's six suggested lights hidden: page 1, page 2, and every light off (the three that
    /// stopped reporting stay unavailable). Android draws the same three states. `parity41-pending`
    /// is page 1 with two taps waiting on Home Assistant ("Turning on…", "Turning off…"; iOS only).
    /// Medium shows rooms (iOS only): `parity41-room` has the Kitchen open, `parity41-down` can't reach Home Assistant, and
    /// `parity41-room-down` is both.
    static let pagedLightStates = ["parity41", "parity41-p2", "parity41-alloff", "parity41-pending", "parity41-room", "parity41-down",
                                   "parity41-room-down"]
    /// `parity41-pending`'s taps: Bedroom Ceiling (off) being turned on, Desk Lamp (on) being turned off.
    static let parityPendingTaps: [String: LightPending] = [
        "light.bedroom_ceiling": LightPending(turnOn: true, at: parityNow),
        "light.desk_lamp": LightPending(turnOn: false, at: parityNow),
    ]
    /// Scenario A's first suggester pass (Appendix B.3).
    static let parityHiddenLights: Set<String> = Set([
        "coffee_plug_led", "living_tv_backlight", "office_printer_status",
        "bedroom_speaker_ring", "hall_thermostat_screen", "garage_router_status_led",
    ].map { "light.\($0)" })
    /// The fixture's `now` (2026-12-13T10:00:00-08:00).
    private static let parityNow = Date(timeIntervalSince1970: 1_797_184_800)

    static func pagedLights(_ state: String)
        -> (snap: LightsSnapshot, hidden: Set<String>, page: Int, pending: [String: LightPending], now: Date) {
        precondition(pagedLightStates.contains(state))
        let template = try! LightsParityFixture.templateJSON()
        let json = state == "parity41-alloff" ? allOff(template) : template
        let ready = mapLightsSnapshot(base, reply: .success(json), now: parityNow)
        let snap = state.hasSuffix("-down") ? mapLightsSnapshot(base, reply: .failure(HaError(unreachable)), previous: ready, now: parityNow) : ready
        let pending = state == "parity41-pending" ? parityPendingTaps : [:]
        return (snap, parityHiddenLights, state == "parity41-p2" ? 1 : 0, pending, parityNow)
    }

    /// The room `state` has open on medium.
    static func openRoom(_ state: String) -> LightsPlace? {
        guard state.hasPrefix("parity41-room") else { return nil }
        return LightsPlace(view: .room(.area("Kitchen")), page: 0, roomsPage: 0, roomOrder: [], touchedAt: parityNow)
    }

    /// The template rows with every light that is on turned off.
    private static func allOff(_ template: String) -> String {
        let rows = try! JSONSerialization.jsonObject(with: Data(template.utf8)) as! [[String: Any]]
        let off = rows.map { row -> [String: Any] in
            guard row["state"] as? String == "on" else { return row }
            return row.merging(["state": "off", "brightness": NSNull()]) { _, new in new }
        }
        return String(data: try! JSONSerialization.data(withJSONObject: off), encoding: .utf8)!
    }

    /// Quick actions fixtures: four actions (calm), every other one unavailable, six ("+2 more"),
    /// long names, not set up, and unreachable with every action kept as Unavailable.
    static let quickStates = ["ready", "unavailable", "overflow", "long_names", "setup", "failed"]
    private static let quickNames = ["Movie time", "Good night", "All lights off", "Clean floor"]
    private static let longQuickName = "Upstairs primary bedroom lighting routine"
    private static let overflowQuickCount = 6

    static func quick(_ state: String) -> QuickSnapshot {
        precondition(quickStates.contains(state))
        var config = base
        let ids = fixtureIDs(domain: "script", names: quickNames,
                             count: state == "overflow" ? overflowQuickCount : quickNames.count)
        config.scriptIdsJson = String(data: try! JSONEncoder().encode(ids), encoding: .utf8)!
        let replies = Dictionary(uniqueKeysWithValues: ids.enumerated().map { index, id in
            (id, state == "failed" ? Result<String, HaError>.failure(HaError(unreachable)) :
                .success(raw(id, name: state == "long_names" ? longQuickName : quickNames[index % quickNames.count],
                             state: state == "unavailable" && index % 2 == 1 ? "unavailable" : "off")))
        })
        return mapQuickSnapshot(state == "setup" ? nil : config, replies: replies, now: now)
    }
}
