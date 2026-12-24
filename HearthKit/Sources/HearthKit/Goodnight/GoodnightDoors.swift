import Foundation

/// All of Doors as read just before the Arm (QA-263): what Goodnight names that it doesn't close or lock
/// itself, or that was opened again after its step. It only changes the words: what is sent, and when, stays.
struct GoodnightDoors {
    let haConfig: HaConfig
    /// The covers Goodnight sees to itself.
    let covers: [String]
    /// The chosen lock, if its step ended locked. Otherwise that step's own line says how it is.
    let lockedID: String?
    let lockName: String
    /// Friendly names from the run's first reading, for a door that has none now.
    let names: [String: String]
    /// One line for each door that isn't shut or can't be read, the open ones first.
    private(set) var notes: [String] = []

    init(haConfig: HaConfig, covers: [String], lockedID: String?, lockName: String, names: [String: String]) {
        self.haConfig = haConfig; self.covers = covers; self.lockedID = lockedID; self.lockName = lockName; self.names = names
    }

    /// Nothing is chosen, so there is nothing to read.
    var isEmpty: Bool { haConfig.doorsChosen && haConfig.doorIds.isEmpty && covers.isEmpty && lockedID == nil }

    /// `closed`: the garages whose own step ended closed. The others have their own line, or may still be closing.
    /// nil `json`: the read failed.
    mutating func look(_ json: String?, closed: [String]) {
        guard !isEmpty else { return }
        guard let json, let rows = Self.rows(json), let selected = selected(json) else { notes = ["Couldn't read the doors."]; return }
        let own = Set(covers + [haConfig.lockId]), seen = Set(closed + [lockedID].compactMap { $0 })
        var ids = Set<String>(), open: [String] = [], unread: [String] = []
        for id in selected + closed + [lockedID].compactMap({ $0 }) where ids.insert(id).inserted {
            guard let kind = doorKindForID(id), !own.contains(id) || seen.contains(id) else { continue }
            let name = name(id, kind, rows[id]), state = rows[id]?["state"] as? String ?? ""
            switch (kind, state) {
            case (.garage, "closed"), (.sensor, "off"), (.lock, "locked"): break
            case (.garage, "open"), (.garage, "opening"), (.garage, "closing"), (.sensor, "on"): open.append("\(name) is open.")
            case (.lock, "unlocked"), (.lock, "unlocking"), (.lock, "open"), (.lock, "opening"): open.append("\(name) is unlocked.")
            case (.lock, "locking"), (.lock, "jammed"): open.append("\(name) isn't locked.")
            default: unread.append("Couldn't read \(name).")
            }
        }
        notes = open + unread
    }

    /// As the Doors page shows them: the chosen ones, or without a choice the house's own.
    private func selected(_ json: String) -> [String]? {
        guard haConfig.doorIds.isEmpty, !haConfig.doorsChosen else { return doorsSelectedIDs(haConfig) }
        return try? defaultDoorIDs(json, lockID: haConfig.lockId)
    }

    private func name(_ id: String, _ kind: DoorKind, _ row: [String: Any]?) -> String {
        if id == haConfig.lockId { return lockName.prefix(1).uppercased() + lockName.dropFirst() }
        let friendly = Self.friendlyName(row) ?? names[id]
        return friendly.map { doorName($0, kind) } ?? doorFallbackName(id)
    }

    private static func friendlyName(_ row: [String: Any]?) -> String? {
        let name = (row?["attributes"] as? [String: Any])?["friendly_name"] as? String
        return name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? name : nil
    }

    private static func rows(_ json: String) -> [String: [String: Any]]? {
        guard let rows = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [[String: Any]] else { return nil }
        return Dictionary(rows.compactMap { row in (row["entity_id"] as? String).map { ($0, row) } }, uniquingKeysWith: { $1 })
    }

    /// The doors' friendly names in a reading of the whole house.
    static func names(_ json: String) -> [String: String] {
        (rows(json) ?? [:]).filter { doorKindForID($0.key) != nil }.compactMapValues(friendlyName)
    }
}
