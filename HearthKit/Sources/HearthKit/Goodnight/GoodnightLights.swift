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
    /// The single lights' own names.
    private let names: [String: String]
    /// Lights that look single but are unavailable now: Home Assistant drops what marks a group then.
    private let unavailable: Set<String>

    /// The entities a group holds, and whether that is all of them. `waiting`: some it lacks are lights
    /// Home Assistant only remembers for now.
    private struct Held: Sendable, Equatable {
        let name: String
        let ids: [String]
        let complete: Bool
        let waiting: Bool
    }

    /// What one choice keeps on. `waiting`: some of it isn't in Home Assistant now, and may come back.
    private struct Kept {
        var lights: [String] = []
        var complete = true
        var waiting = false
    }

    /// A saved choice the sheet has no light to show for: it isn't available now.
    public struct Unlisted: Sendable, Equatable, Identifiable {
        public let id: String
        public let name: String
    }

    /// Not read.
    public init() {
        ids = []
        isLoaded = false
        held = [:]
        restored = [:]
        names = [:]
        unavailable = []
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
        let waiting = rows.filter(\.isRestored)
        let waitingNames = Set(waiting.map(\.name)), waitingIDs = Set(waiting.map(\.id))
        held = Dictionary(live.filter { !$0.isSingle }.map {
            ($0.id, $0.held(idsByName: idsByName, singleIDs: singleIDs, waitingNames: waitingNames, waitingIDs: waitingIDs))
        }, uniquingKeysWith: { first, _ in first })
        restored = Dictionary(waiting.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        names = Dictionary(single.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        unavailable = Set(single.filter(\.isUnavailable).map(\.id))
    }

    /// Home Assistant has lights but has loaded none of them (a restart): what is on can't be told,
    /// which is not a home without lights. A single one is taken for what a removed light left behind.
    public var isStillLoading: Bool { ids.isEmpty && restored.count > 1 }

    /// The lights Home Assistant only remembers, but the kept ones: Hearth can't tell whether they are on.
    func untold(keeping kept: [String]) -> [String] { restored.keys.filter { !kept.contains($0) }.sorted() }

    /// The name Home Assistant gives a light, else one from its id.
    func shownName(_ id: String) -> String { names[id] ?? restored[id] ?? Self.name(id) }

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
        let listed = Set(unlisted(config).map(\.id))
        return keptOn(config).unknown.map {
            "Hearth can't tell which lights are in \(held[$0]?.name ?? restored[$0] ?? Self.name($0)). Choose them here."
                + (listed.contains($0) ? " If it was removed, untick it." : "")
        }
    }

    /// The saved choices the list of lights doesn't show, as they aren't available now. The sheet lists
    /// each one, ticked, so it goes only when the person unticks it (#322 review).
    public func unlisted(_ config: GoodnightConfig) -> [Unlisted] {
        guard isLoaded else { return [] }
        var seen = Set<String>()
        return config.keepOnLights.filter { resolve($0, in: config).waiting && seen.insert($0).inserted }
            .map { Unlisted(id: $0, name: held[$0]?.name ?? restored[$0] ?? Self.name($0)) }
    }

    /// The sheet's ticks: the lights kept on, and the choices not available now.
    public func ticked(_ config: GoodnightConfig) -> [String] {
        let lights = keptOn(config).lights
        return lights + unlisted(config).map(\.id).filter { !lights.contains($0) }
    }

    /// The settings Save stores for the rows ticked, `chosen`: exactly those. A listed group Hearth
    /// can't tell goes, as its line asked the person to choose. They are marked as single lights,
    /// unless an older choice that isn't available now stays: that may be a group, even one that looks
    /// single while it is unavailable. With no list to choose from, the settings stand.
    public func saving(_ chosen: [String], over config: GoodnightConfig) -> GoodnightConfig {
        guard isLoaded else { return config }
        let waiting = Set(unlisted(config).map(\.id))
        let kept = chosen.filter { ids.contains($0) || waiting.contains($0) }
        let mayBeGroup = kept.contains {
            unavailable.contains($0) || (waiting.contains($0) && !resolve($0, in: config).complete)
        }
        return config.keepingOn(kept, single: mayBeGroup ? nil : true)
    }

    /// A light's name from its id, as the page lists it.
    public static func name(_ id: String) -> String {
        id.split(separator: ".").last.map { String($0).replacingOccurrences(of: "_", with: " ").capitalized } ?? id
    }

    private func resolve(_ id: String, in config: GoodnightConfig, within parents: Set<String> = []) -> Kept {
        if let held = held[id] {
            guard !parents.contains(id) else { return Kept() }   // a group inside itself adds nothing
            let parts = held.ids.map { resolve($0, in: config, within: parents.union([id])) }
            return Kept(lights: parts.flatMap(\.lights), complete: held.complete && parts.allSatisfy(\.complete),
                        waiting: held.waiting || parts.contains(where: \.waiting))
        }
        if ids.contains(id) { return Kept(lights: [id]) }
        guard id.hasPrefix("light.") else { return Kept() }      // Goodnight switches only lights
        // Not loaded, or gone from Home Assistant. Chosen as a single light it is that light, back or
        // not; an older choice, or a group's member, may be a group whose lights are still there.
        return parents.isEmpty && config.keepOnAreSingle == true
            ? Kept(lights: [id], waiting: true) : Kept(complete: false, waiting: true)
    }

    /// One `light.*` state.
    private struct Row {
        let id: String
        let name: String
        let isSingle: Bool
        let isRestored: Bool
        let isUnavailable: Bool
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
            isUnavailable = state["state"] as? String == "unavailable"
            isRestored = attributes["restored"] as? Bool ?? false
            memberIDs = attributes["entity_id"] as? [String]
            memberNames = attributes["lights"] as? [String]
        }

        /// A segment's strip, or the entities this group holds: its member list, else its Hue lights,
        /// which Home Assistant lists by name only.
        func held(idsByName: [String: [String]], singleIDs: Set<String>,
                  waitingNames: Set<String>, waitingIDs: Set<String>) -> Held {
            if let memberIDs { return Held(name: name, ids: memberIDs, complete: !memberIDs.isEmpty, waiting: false) }
            if isSegmentOnly { return strip(singleIDs, waitingIDs) }
            // A name too few lights have leaves the group incomplete.
            let counts = Dictionary(grouping: memberNames ?? [], by: { $0 }).mapValues(\.count)
            let lacking = counts.filter { (idsByName[$0.key]?.count ?? 0) < $0.value }.keys
            return Held(name: name, ids: (memberNames ?? []).flatMap { idsByName[$0] ?? [] },
                        complete: !counts.isEmpty && lacking.isEmpty, waiting: lacking.contains(where: waitingNames.contains))
        }

        /// The strip by the segment's id, with WLED's own main light. Not found (renamed, or named
        /// another way), Hearth can't tell which light switches the segment.
        private func strip(_ singleIDs: Set<String>, _ waitingIDs: Set<String>) -> Held {
            let strip = id.replacingOccurrences(of: "_segment_?[0-9]+.*$", with: "", options: .regularExpression)
            return Held(name: name, ids: [strip, strip + "_main", strip + "_master"].filter(singleIDs.contains),
                        complete: singleIDs.contains(strip), waiting: waitingIDs.contains(strip))
        }
    }
}
