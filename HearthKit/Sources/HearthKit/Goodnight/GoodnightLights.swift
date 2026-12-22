import Foundation

/// The lights Goodnight switches and lists under "Keep on", read from `GET /api/states`: single lights
/// only, by the Lights widget's rule (`lightIsSingle`). A Hue room, a zone, a light group or an LED
/// strip's segment is left out: switching it would switch a kept light with it (QA-202).
public struct GoodnightLights: Sendable, Equatable {
    /// The single lights, in Home Assistant's order.
    public let ids: [String]
    /// What each light left out holds.
    private let held: [String: Held]

    /// The entities a group holds, and whether that is all of them.
    private struct Held: Sendable, Equatable {
        let name: String
        let ids: [String]
        let complete: Bool
    }

    /// No lights: before the first read, or after a failed one (the page's list).
    public init() {
        ids = []
        held = [:]
    }

    /// Throws when the reply isn't a list of states: the lights weren't read, which is not "no lights".
    public init(statesJson: String) throws {
        guard let states = try JSONSerialization.jsonObject(with: Data(statesJson.utf8)) as? [[String: Any]] else {
            throw HaError("Couldn't read the lights")
        }
        let rows = states.compactMap(Row.init)
        let single = rows.filter(\.isSingle)
        let idsByName = Dictionary(grouping: single, by: \.name).mapValues { $0.map(\.id) }
        ids = single.map(\.id)
        let singleIDs = Set(ids)
        held = Dictionary(rows.filter { !$0.isSingle }.map { ($0.id, $0.held(idsByName: idsByName, singleIDs: singleIDs)) },
                          uniquingKeysWith: { first, _ in first })
    }

    /// The lights a saved "Keep on" choice keeps on, each once. A group chosen before QA-202 stands for
    /// the lights it holds, a segment for its strip. `unknown`: the saved groups some of whose lights Hearth can't tell.
    public func keptOn(_ saved: [String]) -> (lights: [String], unknown: [String]) {
        var seen = Set<String>()
        let resolved = saved.map { (id: $0, kept: resolve($0, within: [])) }
        return (resolved.flatMap(\.kept.lights).filter { seen.insert($0).inserted },
                resolved.filter { !$0.kept.complete }.map(\.id))
    }

    /// What the "Keep on" sheet says for each saved group whose lights Hearth can't tell.
    public func unknownLines(_ saved: [String]) -> [String] {
        keptOn(saved).unknown.map {
            "Hearth can't tell which lights are in \(held[$0]?.name ?? $0). Choose them here."
        }
    }

    /// What Save stores for the lights ticked, `chosen`. Unchanged, the saved choice stands with its
    /// groups: dropping one would let the next Goodnight switch its lights off. Changed, `chosen` it is.
    public func saving(_ chosen: [String], over saved: [String]) -> [String] {
        Set(chosen) == Set(keptOn(saved).lights) ? saved : chosen
    }

    private func resolve(_ id: String, within parents: Set<String>) -> (lights: [String], complete: Bool) {
        guard let held = held[id] else { return ([id], true) }   // a single light, or one HA no longer lists
        guard !parents.contains(id) else { return ([], true) }      // a group inside itself adds nothing
        let parts = held.ids.map { resolve($0, within: parents.union([id])) }
        return (parts.flatMap(\.lights), held.complete && parts.allSatisfy(\.complete))
    }

    /// One `light.*` state.
    private struct Row {
        let id: String
        let name: String
        let isSingle: Bool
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
            memberIDs = attributes["entity_id"] as? [String]
            memberNames = attributes["lights"] as? [String]
        }

        /// A segment's strip, or the entities this group holds: its member list, else its Hue lights,
        /// which Home Assistant lists by name only. A name no light has leaves the group incomplete.
        func held(idsByName: [String: [String]], singleIDs: Set<String>) -> Held {
            if let memberIDs { return Held(name: name, ids: memberIDs, complete: true) }
            if isSegmentOnly {
                // A strip with no light of its own: nothing else switches the segment.
                let strip = id.replacingOccurrences(of: "_segment_?[0-9]+.*$", with: "", options: .regularExpression)
                return Held(name: name, ids: singleIDs.contains(strip) ? [strip] : [], complete: true)
            }
            guard let memberNames, !memberNames.isEmpty else { return Held(name: name, ids: [], complete: false) }
            return Held(name: name, ids: memberNames.flatMap { idsByName[$0] ?? [] },
                        complete: memberNames.allSatisfy { idsByName[$0] != nil })
        }
    }
}
