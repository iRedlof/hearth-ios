import Foundation

/// The lights Goodnight switches and lists under "Keep on", read from `GET /api/states`: single lights
/// only, by the Lights widget's rule (`lightIsSingle`). A Hue room, a zone, a light group or an LED
/// strip's segment is left out: switching it would switch a kept light with it (QA-202).
public struct GoodnightLights: Sendable, Equatable {
    /// The single lights, in Home Assistant's order.
    public let ids: [String]
    /// False before the first read, or after a failed one: nothing is known about any light.
    public let isLoaded: Bool
    /// What each group and segment holds.
    private let held: [String: Held]
    /// Lights Home Assistant only remembers (`restored`), by name: their integration hasn't loaded, so
    /// a group among them has lost what marks it as one.
    private let restored: [String: String]

    /// The entities a group holds, and whether that is all of them.
    private struct Held: Sendable, Equatable {
        let name: String
        let ids: [String]
        let complete: Bool
    }

    /// Not read.
    public init() {
        ids = []
        isLoaded = false
        held = [:]
        restored = [:]
    }

    /// Throws when the reply isn't a list of states: the lights weren't read, which is not "no lights".
    public init(statesJson: String) throws {
        guard let states = try JSONSerialization.jsonObject(with: Data(statesJson.utf8)) as? [[String: Any]] else {
            throw HaError("Couldn't read the lights")
        }
        let rows = states.compactMap(Row.init)
        let live = rows.filter { !$0.isRestored }
        let single = live.filter(\.isSingle)
        let singleIDs = Set(single.map(\.id))
        let idsByName = Dictionary(grouping: single, by: \.name).mapValues { $0.map(\.id) }
        ids = single.map(\.id)
        isLoaded = true
        held = Dictionary(live.filter { !$0.isSingle }.map { ($0.id, $0.held(idsByName: idsByName, singleIDs: singleIDs)) },
                          uniquingKeysWith: { first, _ in first })
        restored = Dictionary(rows.filter(\.isRestored).map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    }

    /// The lights the saved "Keep on" choices keep on, each once. A group chosen before QA-202 stands
    /// for the lights it holds, a segment for its strip. `unknown`: the choices whose lights Hearth
    /// can't tell, so no light may be switched. Before a read the choices stand as saved.
    public func keptOn(_ config: GoodnightConfig) -> (lights: [String], unknown: [String]) {
        guard isLoaded else { return (config.keepOnLights, []) }
        var seen = Set<String>()
        let resolved = config.keepOnLights.map { (id: $0, kept: resolve($0, in: config)) }
        return (resolved.flatMap(\.kept.lights).filter { seen.insert($0).inserted },
                resolved.filter { !$0.kept.complete }.map(\.id))
    }

    /// What the "Keep on" sheet says for each saved choice whose lights Hearth can't tell.
    public func unknownLines(_ config: GoodnightConfig) -> [String] {
        keptOn(config).unknown.map {
            "Hearth can't tell which lights are in \(held[$0]?.name ?? restored[$0] ?? Self.name($0)). Choose them here."
        }
    }

    /// The settings Save stores for the lights ticked, `chosen`: exactly those, marked as single lights.
    /// A choice Hearth couldn't tell goes, as its line asked the person to choose. With no list to
    /// choose from, the settings stand.
    public func saving(_ chosen: [String], over config: GoodnightConfig) -> GoodnightConfig {
        guard isLoaded else { return config }
        return config.keepingOn(chosen.filter { resolve($0, in: config) == ([$0], true) }, single: true)
    }

    /// A light's name from its id, as the page lists it.
    public static func name(_ id: String) -> String {
        id.split(separator: ".").last.map { String($0).replacingOccurrences(of: "_", with: " ").capitalized } ?? id
    }

    private func resolve(_ id: String, in config: GoodnightConfig,
                         within parents: Set<String> = []) -> (lights: [String], complete: Bool) {
        if let held = held[id] {
            guard !parents.contains(id) else { return ([], true) }   // a group inside itself adds nothing
            let parts = held.ids.map { resolve($0, in: config, within: parents.union([id])) }
            return (parts.flatMap(\.lights), held.complete && parts.allSatisfy(\.complete))
        }
        if ids.contains(id) { return ([id], true) }
        if restored[id] != nil { return ([], false) }
        guard id.hasPrefix("light.") else { return ([], true) }      // Goodnight switches only lights
        // Gone from Home Assistant. Chosen as a single light it is a removed bulb; an older choice, or
        // a group's member, may have been a group whose lights are still there.
        return parents.isEmpty && config.keepOnAreSingle == true ? ([id], true) : ([], false)
    }

    /// One `light.*` state.
    private struct Row {
        let id: String
        let name: String
        let isSingle: Bool
        let isRestored: Bool
        private let isSegmentOnly: Bool
        private let memberIDs: [String]?
        private let memberNames: [String]?

        init?(_ state: [String: Any]) {
            guard let id = state["entity_id"] as? String, id.hasPrefix("light.") else { return nil }
            let attributes = (state["attributes"] as? [String: Any]) ?? [:]
            self.id = id
            name = (attributes["friendly_name"] as? String) ?? id
            // The keys `LIGHTS_TEMPLATE` makes from the same attributes.
            let row: [String: Any] = [
                "entity_id": id, "name": name,
                "group": attributes["entity_id"] != nil,
                "hue_group": attributes["is_hue_group"] as? Bool ?? false,
                "members": attributes["lights"].map { !($0 is String) } ?? false,
            ]
            isSingle = lightIsSingle(row)
            isSegmentOnly = !isSingle && !lightIsGroup(row)
            isRestored = attributes["restored"] as? Bool ?? false
            memberIDs = attributes["entity_id"] as? [String]
            memberNames = attributes["lights"] as? [String]
        }

        /// A segment's strip, or the entities this group holds: its member list, else its Hue lights,
        /// which Home Assistant lists by name only.
        func held(idsByName: [String: [String]], singleIDs: Set<String>) -> Held {
            if let memberIDs { return Held(name: name, ids: memberIDs, complete: !memberIDs.isEmpty) }
            if isSegmentOnly { return strip(singleIDs) }
            // A name too few lights have leaves the group incomplete.
            let counts = Dictionary(grouping: memberNames ?? [], by: { $0 }).mapValues(\.count)
            return Held(name: name, ids: (memberNames ?? []).flatMap { idsByName[$0] ?? [] },
                        complete: !counts.isEmpty && counts.allSatisfy { (idsByName[$0.key]?.count ?? 0) >= $0.value })
        }

        /// The strip by the segment's id, with WLED's own main light. Not found (renamed, or named
        /// another way), Hearth can't tell which light switches the segment.
        private func strip(_ singleIDs: Set<String>) -> Held {
            let strip = id.replacingOccurrences(of: "_segment_?[0-9]+.*$", with: "", options: .regularExpression)
            return Held(name: name, ids: [strip, strip + "_main", strip + "_master"].filter(singleIDs.contains),
                        complete: singleIDs.contains(strip))
        }
    }
}
