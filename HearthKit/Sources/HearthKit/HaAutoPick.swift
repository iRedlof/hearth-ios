import Foundation

/// The devices Hearth picks for itself after sign-in (Android picks the only alarm panel the same
/// way): each is filled only while it is empty, so a choice the person made is never replaced.
public enum HaPickSlot: String, CaseIterable, Sendable, Codable {
    case alarm, frontDoor, garage, thermostat, roomSensors

    public var title: String {
        switch self {
        case .alarm: "Alarm panel"
        case .frontDoor: "Front door lock"
        case .garage: "Garage door"
        case .thermostat: "Thermostat"
        case .roomSensors: "Room sensors"
        }
    }

    /// The widget page where it can be changed later.
    public var widgetName: String {
        switch self {
        case .alarm, .frontDoor, .garage: "Alarm"
        case .thermostat, .roomSensors: "Thermostat"
        }
    }

    /// The front door and garage are optional on the Alarm card: None is a real choice.
    public var allowsNone: Bool { self == .frontDoor || self == .garage }

    /// Room sensors are several (the Thermostat card shows up to `HaAutoPick.sensorLimit`).
    public var isMultiple: Bool { self == .roomSensors }
}

/// What Hearth found for one empty slot: every candidate, and its best guess.
public struct HaPickProposal: Equatable, Sendable, Identifiable {
    public let slot: HaPickSlot
    public let candidates: [HaEntity]
    /// The ids pre-selected (one, or up to three room sensors).
    public let guess: [String]

    public var id: HaPickSlot { slot }

    /// Nothing to choose between: one candidate (or no more room sensors than the card shows).
    /// Saved straight away; the rest wait for a short confirm with the guess pre-selected.
    public var isSure: Bool {
        slot.isMultiple ? candidates.count <= HaAutoPick.sensorLimit : candidates.count == 1
    }

    /// The picked names, for "Picked for you" ("Hallway, Bedroom and Outside").
    public func names(of ids: [String]) -> String {
        let named = ids.compactMap { id in candidates.first { $0.id == id }?.name }
        guard named.count > 1 else { return named.first ?? "None" }
        return named.dropLast().joined(separator: ", ") + " and " + named[named.count - 1]
    }
}

public enum HaAutoPick {
    /// The Thermostat card's room rows.
    public static let sensorLimit = 3

    /// The empty slots Home Assistant has something for. The garage and the room sensors are
    /// proposed only alongside what they belong to (the Alarm card's garage, a thermostat).
    public static func proposals(config: HaConfig, statesJSON: String) -> [HaPickProposal] {
        let rows = stateRows(statesJSON)
        var out: [HaPickProposal] = []
        func add(_ slot: HaPickSlot, _ candidates: [Row], guess: (([Row]) -> [Row])? = nil) {
            guard !candidates.isEmpty, !isFilled(slot, config) else { return }
            let sorted = candidates.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            let picked = guess?(sorted) ?? [sorted.first { $0.available } ?? sorted[0]]
            out.append(HaPickProposal(slot: slot, candidates: sorted.map(\.entity), guess: picked.map(\.id)))
        }
        add(.alarm, rows.filter { $0.domain == "alarm_control_panel" })
        add(.frontDoor, rows.filter { $0.domain == "lock" }) { best($0, words: ["front", "door", "entry"]) }
        // The Garage door picker's eligibility (garage or gate covers).
        let garageIDs = Set(garageDoorEntities(statesJSON).map(\.id))
        add(.garage, rows.filter { garageIDs.contains($0.id) }) { rows in
            let garages = rows.filter { $0.deviceClass == "garage" }
            return best(garages.isEmpty ? rows : garages, words: ["garage"])
        }
        let climates = rows.filter { $0.domain == "climate" }
        add(.thermostat, climates) { rows in [rows.first { $0.available && $0.state != "off" } ?? rows.first { $0.available } ?? rows[0]] }
        if !climates.isEmpty || config.climateId.hasPrefix("climate.") {
            add(.roomSensors, rows.filter(\.isRoomTemperature)) { rows in
                Array(rows.filter(\.available).prefix(sensorLimit))
            }
        }
        return out
    }

    /// `config` with each picked slot filled (only slots still empty; nil ids leave a slot as it is,
    /// an empty list picks None for an optional one).
    public static func applying(_ picks: [HaPickSlot: [String]], to config: HaConfig,
                                names: [String: String] = [:]) -> HaConfig {
        var edited = config
        for (slot, ids) in picks where !isFilled(slot, config) {
            let first = ids.first ?? ""
            switch slot {
            case .alarm:
                if !first.isEmpty { edited.entityId = first }
            case .frontDoor:
                edited.lockId = first
                edited.lockName = first.isEmpty ? "" : names[first] ?? ""
            case .garage:
                edited.garageId = first
            case .thermostat:
                if !first.isEmpty { edited.climateId = first }
            case .roomSensors:
                if !ids.isEmpty { edited.sensorsJson = encodeIDs(Array(ids.prefix(sensorLimit))) }
            }
        }
        return edited
    }

    /// Whether any slot is still empty (so sign-in may have something new to pick). Room sensors
    /// count only once there is a thermostat to show them.
    public static func hasOpenSlot(_ config: HaConfig) -> Bool {
        HaPickSlot.allCases.contains { slot in
            slot == .roomSensors ? config.climateId.hasPrefix("climate.") && !isFilled(slot, config)
                : !isFilled(slot, config)
        }
    }

    /// Whether "Your home" opens after sign-in: only with an empty slot that Home Assistant has
    /// something for. Never when everything is already chosen (an existing account signing in
    /// again), and never just to say nothing was found.
    public static func offersPicks(config: HaConfig, statesJSON: String) -> Bool {
        hasOpenSlot(config) && !proposals(config: config, statesJSON: statesJSON).isEmpty
    }

    /// The sure proposals' picks, saved without asking.
    public static func surePicks(_ proposals: [HaPickProposal]) -> [HaPickSlot: [String]] {
        Dictionary(uniqueKeysWithValues: proposals.filter(\.isSure).map { ($0.slot, $0.guess) })
    }

    /// Whether the person (or an earlier pick) already decided this slot. A front door saved as
    /// None reads empty, so it is proposed again only while the garage is untouched too; the
    /// garage's None is kept (`garageStoredChoice`).
    public static func isFilled(_ slot: HaPickSlot, _ config: HaConfig) -> Bool {
        switch slot {
        case .alarm: !config.entityId.isEmpty
        case .frontDoor: !config.lockId.isEmpty
        case .garage: garageStoredChoice(config) != .neverChosen
        case .thermostat: !config.climateId.isEmpty
        case .roomSensors: !config.sensorIds.isEmpty
        }
    }

    // MARK: - Parsing

    struct Row {
        let entity: HaEntity
        let deviceClass: String?
        let unit: String?
        var id: String { entity.id }
        var name: String { entity.name }
        var domain: String { entity.domain }
        var state: String? { entity.state }
        var available: Bool { !["unavailable", "unknown"].contains(state ?? "") }
        var isRoomTemperature: Bool {
            domain == "sensor" && deviceClass == "temperature" && Double(state ?? "") != nil
                && ["°F", "°C"].contains(unit ?? "")
        }
    }

    static func stateRows(_ json: String) -> [Row] {
        guard let data = json.data(using: .utf8),
              let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            guard let id = row["entity_id"] as? String, !id.isEmpty else { return nil }
            let attributes = row["attributes"] as? [String: Any] ?? [:]
            let friendly = (attributes["friendly_name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return Row(entity: HaEntity(id: id, name: friendly ?? id, state: row["state"] as? String),
                       deviceClass: attributes["device_class"] as? String,
                       unit: attributes["unit_of_measurement"] as? String)
        }
    }

    /// The first (by name) whose name or id has one of `words`, in the words' order; else the
    /// first available one.
    private static func best(_ rows: [Row], words: [String]) -> [Row] {
        for word in words {
            if let hit = rows.first(where: { $0.available && ($0.name.lowercased().contains(word) || $0.id.contains(word)) }) {
                return [hit]
            }
        }
        return [rows.first { $0.available } ?? rows[0]]
    }

    private static func encodeIDs(_ ids: [String]) -> String {
        (try? JSONSerialization.data(withJSONObject: ids)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }
}
