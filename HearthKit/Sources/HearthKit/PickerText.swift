import Foundation

/// The words a settings picker shows a person: a door's state under its name, a plain reason when
/// the list cannot load, and a readable name for a saved pick it cannot look up. Never an HTTP code
/// or a raw entity id.
public enum PickerText {
    public static let cantReach = "Can't reach Home Assistant"
    public static let notFound = "Not found"
    public static let selectedSuffix = " selected"
    public static let addMore = "Add more"
    static let locked = "Locked"
    static let unlocked = "Unlocked"
    static let jammed = "Jammed"
    static let locking = "Locking…"
    static let unlocking = "Unlocking…"
}

/// A door's state under its name in the Doors picker: "Shut" / "Open" / "Locked", Android's words.
public func doorPickerStateWord(entityID: String, state: String?) -> String? {
    guard let state else { return nil }
    let domain = String(entityID.prefix { $0 != "." })
    switch (domain, state) {
    case (_, "unavailable"), (_, "unknown"): return AlarmHouseText.noSignal
    case ("lock", "locked"): return PickerText.locked
    case ("lock", "unlocked"), ("lock", "open"): return PickerText.unlocked
    case ("lock", "jammed"): return PickerText.jammed
    case ("lock", "locking"): return PickerText.locking
    case ("lock", "unlocking"): return PickerText.unlocking
    case ("cover", "closed"), ("binary_sensor", "off"): return AlarmHouseText.shut
    case ("cover", "open"), ("binary_sensor", "on"): return AlarmHouseText.open
    case ("cover", "opening"): return DoorAction.open.pending
    case ("cover", "closing"): return DoorAction.close.pending
    default: return nil
    }
}

/// Why a picker's list did not load, in plain words. A refused sign-in says so (there is something
/// to do); anything else, a server error included, is "Can't reach Home Assistant".
public func pickerFailureText(_ error: Error) -> String {
    guard let ha = error as? HaError else { return PickerText.cantReach }
    if ha.code == 401 || beaconNeedsSignIn(ha.message) { return ha.message }
    return ha.code == 0 ? ha.message : PickerText.cantReach
}

/// A readable name for an entity known only by its id: "binary_sensor.shed_door" → "Shed door".
public func readableEntityName(_ entityID: String) -> String {
    let object = entityID.split(separator: ".", maxSplits: 1).last.map(String.init) ?? entityID
    let words = object.split(whereSeparator: { $0 == "_" || $0 == "-" }).joined(separator: " ")
    guard let first = words.first else { return entityID }
    return first.uppercased() + words.dropFirst()
}

/// The last friendly names a picker saw, by entity id, so a saved pick still has its name when Home
/// Assistant cannot be reached or no longer lists it.
public enum PickerNameCache {
    private static let appGroup = "group.com.rohit.hearth"
    private static let key = "picker.lastKnownNames"
    /// Enough for a house's pickers; the oldest names beyond it are dropped.
    static let limit = 400

    private static var shared: UserDefaults { UserDefaults(suiteName: appGroup) ?? .standard }

    public static func names(defaults: UserDefaults? = nil) -> [String: String] {
        (defaults ?? shared).dictionary(forKey: key) as? [String: String] ?? [:]
    }

    /// Remembers `entities`' names (those named by more than their id).
    public static func remember(_ entities: [HaEntity], defaults: UserDefaults? = nil) {
        let store = defaults ?? shared
        let fresh = Dictionary(entities.filter { $0.name != $0.id }.map { ($0.id, $0.name) },
                               uniquingKeysWith: { first, _ in first })
        let merged = names(defaults: store).merging(fresh) { _, new in new }
        let kept = merged.count > limit ? Dictionary(uniqueKeysWithValues: fresh.prefix(limit).map { ($0.key, $0.value) }) : merged
        store.set(kept, forKey: key)
    }

    /// The name to show for a saved pick: its last-known name, else one read from its id.
    public static func displayName(_ entityID: String, defaults: UserDefaults? = nil) -> String {
        names(defaults: defaults)[entityID] ?? readableEntityName(entityID)
    }
}
