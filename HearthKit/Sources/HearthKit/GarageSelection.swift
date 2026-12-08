import Foundation

/// The garage the Alarm card shows and may command. A saved choice wins (empty is None). With
/// nothing saved, the one `cover.*` in the old Doors selection is used; two or more are not
/// guessed between.
public func garageSelectedID(_ config: HaConfig) -> String? {
    if let saved = config.garageId { return doorKindForID(saved) == .garage ? saved : nil }
    var seen = Set<String>()
    let covers = config.doorIds.filter { doorKindForID($0) == .garage && seen.insert($0).inserted }
    return covers.count == 1 ? covers.first : nil
}

/// Collection generations include their relevant selection, separate from account scope.
/// Lives beside the garage choice (not in HearthCore's HaConfig) because it reads door kinds.
public func haCollectionSelectionChanged(_ before: HaConfig?, _ after: HaConfig?) -> Bool {
    !haSameConnection(before, after) || before?.entityId != after?.entityId ||
        before?.lockId != after?.lockId || before?.doorIds != after?.doorIds ||
        before?.doorsChosen != after?.doorsChosen ||
        before.flatMap(garageSelectedID) != after.flatMap(garageSelectedID)
}

/// The Alarm card's garage button is the only door control a widget renders, so a widget door
/// command is accepted only for the garage selected right now, not for every door in `doorIds`.
public func garageCommandTarget(_ config: HaConfig?, entityID: String) -> Bool {
    !entityID.isEmpty && config.flatMap(garageSelectedID) == entityID
}

/// `config` with a new Doors selection. The garage in effect before the edit is saved first (None
/// when there was none), so editing Doors can never add or remove the Alarm card's garage row and
/// its one-tap Open button.
public func settingDoorSelection(_ config: HaConfig, doorIdsJson: String) -> HaConfig {
    var edited = config
    edited.garageId = config.garageId ?? garageSelectedID(config) ?? ""
    edited.doorIdsJson = doorIdsJson
    edited.doorsChosen = true
    return edited
}

/// Covers that can be the garage: `device_class` garage or gate, the eligibility the reader and
/// the command path apply. Sorted by name for the Settings picker. Like `parseEntities`, a body
/// that is not a state list (an HA error, an HTML 502) offers nothing.
public func garageDoorEntities(_ statesJSON: String) -> [HaEntity] {
    guard let data = statesJSON.data(using: .utf8),
          let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }
    return rows.compactMap { row -> HaEntity? in
        guard isDoorEligibleObject(row), let id = row["entity_id"] as? String,
              doorKindForID(id) == .garage else { return nil }
        let friendly = (row["attributes"] as? [String: Any])?["friendly_name"] as? String
        return HaEntity(id: id, name: friendly.flatMap { $0.isEmpty ? nil : $0 } ?? id)
    }
    .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
}

/// What is stored for the Alarm card's garage, before Home Assistant is asked what it offers.
public enum GarageStoredChoice: Sendable, Equatable {
    /// Nothing was ever saved, and the old Doors selection supplies no garage.
    case neverChosen
    /// None was chosen in the picker, or pinned by a Doors edit. It stays None.
    case none
    /// A saved garage, or the one cover migrated from the old Doors selection.
    case chosen(String)
}

/// `garageId` is nil until the garage is first saved, which is what tells "never chosen" from an
/// empty, chosen None.
public func garageStoredChoice(_ config: HaConfig) -> GarageStoredChoice {
    if let saved = config.garageId { return saved.isEmpty ? .none : .chosen(saved) }
    return garageSelectedID(config).map(GarageStoredChoice.chosen) ?? .neverChosen
}

public enum GarageAutoSelection: Sendable, Equatable {
    case unchanged
    case select(String)
}

/// The only garage or gate cover Home Assistant offers is selected when the garage was never
/// chosen. None stays None, several covers are not guessed between, and a chosen garage is kept
/// even when Home Assistant no longer offers it.
public func garageAutoSelection(stored: GarageStoredChoice, eligibleCoverIDs: [String]) -> GarageAutoSelection {
    guard stored == .neverChosen else { return .unchanged }
    let covers = Set(eligibleCoverIDs.filter { doorKindForID($0) == .garage })
    guard covers.count == 1, let only = covers.first else { return .unchanged }
    return .select(only)
}

/// `config` with the only garage in a Home Assistant state list saved (`garageAutoSelection`,
/// with the picker's eligibility); nil when nothing changes.
public func autoSelectingOnlyGarage(_ config: HaConfig, statesJSON: String) -> HaConfig? {
    let eligible = garageDoorEntities(statesJSON).map(\.id)
    guard case .select(let id) = garageAutoSelection(stored: garageStoredChoice(config),
                                                     eligibleCoverIDs: eligible) else { return nil }
    var edited = config
    edited.garageId = id
    return edited
}
