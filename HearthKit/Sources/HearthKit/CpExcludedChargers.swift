import Foundation

// Settings → ChargePoint → Excluded chargers (brain 0.3.6), as the Sandbox Brain page has it: the
// saved site's chargers by level with a switch each (on: a join includes it; off: excluded, and
// Auto never accepts it), "Joining N of M chargers", and Save, which sends the whole excluded list.

/// What the brain has saved for the page, as the snapshot says it: the manual excluded list, and
/// (brain 0.3.9) "Avoid shared chargers" and the shared chargers switched back on.
public struct CpExcludedChargersSaved: Sendable, Equatable {
    public let excluded: [Int64]
    public let avoidShared: Bool
    public let includeShared: [Int64]

    public init(excluded: [Int64], avoidShared: Bool = false, includeShared: [Int64] = []) {
        self.excluded = excluded; self.avoidShared = avoidShared; self.includeShared = includeShared
    }
}

/// The page's switches: the chargers as the brain last read them, and the excluded list as edited.
/// Each change makes a new draft; nothing is sent until Save (`patch`).
///
/// With "Avoid shared chargers" on (brain 0.3.9) a shared charger is off unless the owner switched
/// it back on (`include`): such a charger is auto-excluded, not in the manual list, so it never
/// counts toward the manual list's 20. A switch on a shared charger moves it in or out of `include`.
public struct CpExcludedChargersDraft: Sendable, Equatable {
    /// One garage level's chargers.
    public struct Level: Sendable, Equatable, Identifiable {
        public let level: String
        public let stations: [CpBrainStation]
        public var id: String { level }
    }

    public let stations: [CpBrainStation]
    /// The manual excluded list the brain has now.
    public let saved: Set<Int64>
    /// The manual excluded list as the switches stand.
    public let excluded: Set<Int64>
    /// Avoid shared chargers is on: shared chargers are left out unless in `include`.
    public let avoidShared: Bool
    /// The shared chargers switched back on, as the brain has them now.
    public let savedInclude: Set<Int64>
    /// The shared chargers switched back on, as the switches stand.
    public let include: Set<Int64>

    /// `savedExcluded`: the snapshot's excluded list. For a charger the read lists, the read's own
    /// flag is the truth (a stale snapshot never re-excludes it); an id the read doesn't list comes
    /// from the snapshot and is kept (`kept`): Save never drops one the owner did not switch on.
    public init(stations: [CpBrainStation], savedExcluded: [Int64] = []) {
        self.init(stations: stations, saved: CpExcludedChargersSaved(excluded: savedExcluded))
    }

    /// The same, with the snapshot's Avoid shared settings. The read's own flags win for the
    /// chargers it lists here too (`includedShared`, and `autoExcluded`, which means the switch is on).
    public init(stations: [CpBrainStation], saved snapshot: CpExcludedChargersSaved) {
        let listed = Set(stations.map(\.deviceId))
        let saved = Set(stations.filter(\.excluded).map(\.deviceId)).union(Set(snapshot.excluded).subtracting(listed))
        let include = Set(stations.filter(\.includedShared).map(\.deviceId))
            .union(Set(snapshot.includeShared).subtracting(listed))
        let avoidShared = snapshot.avoidShared || stations.contains(where: \.autoExcluded)
        self.init(stations: stations, saved: saved, excluded: saved, avoidShared: avoidShared,
                  savedInclude: include, include: include)
    }

    /// This draft as the brain now has it (after its Save went through).
    public func asSaved() -> CpExcludedChargersDraft {
        CpExcludedChargersDraft(stations: stations, saved: excluded, excluded: excluded, avoidShared: avoidShared,
                                savedInclude: include, include: include)
    }

    private init(stations: [CpBrainStation], saved: Set<Int64>, excluded: Set<Int64>, avoidShared: Bool,
                 savedInclude: Set<Int64>, include: Set<Int64>) {
        self.stations = stations; self.saved = saved; self.excluded = excluded
        self.avoidShared = avoidShared; self.savedInclude = savedInclude; self.include = include
    }

    /// The saved excluded ids the last read did not list, each as its own row ("Charger 77 (not in
    /// the last read)"), in id order.
    public var kept: [CpBrainStation] {
        let listed = Set(stations.map(\.deviceId))
        return saved.subtracting(listed).sorted().map {
            CpBrainStation(deviceId: $0, name: CpExcludedChargersText.keptName($0), level: "", ports: 0,
                           maxPowerKw: nil, twoPort: false, excluded: true)
        }
    }

    /// Every row's charger: the listed ones and the kept ones. Its count is the page's "of M": the
    /// chargers the owner can switch. The Join step's M is the saved site's charger list (its
    /// `deviceIds`, what a join sends); the two agree whenever the last read is current, and the
    /// page can't count a charger it has neither read nor saved.
    private var all: [CpBrainStation] { stations + kept }

    /// The listed chargers that share power (a badge, and with Avoid shared on, off by default).
    private var shared: Set<Int64> {
        Set(stations.filter { $0.shared != nil || $0.autoExcluded || $0.includedShared }.map(\.deviceId))
    }

    /// Avoid shared leaves this charger out as the switches stand.
    private func isAutoExcluded(_ deviceId: Int64) -> Bool {
        avoidShared && shared.contains(deviceId) && !include.contains(deviceId) && !excluded.contains(deviceId)
    }

    /// The chargers a join would include as the switches stand.
    public var includedCount: Int { all.filter { isIncluded($0.deviceId) }.count }
    /// Every charger is off: a join would send none, so Save is refused.
    public var isNoneIncluded: Bool { !all.isEmpty && includedCount == 0 }
    /// What a join leaves out as the switches stand: the manual list and the auto-excluded ones.
    public var effectiveExcluded: [Int64] { all.map(\.deviceId).filter { !isIncluded($0) }.sorted() }

    /// The levels in natural order (P1, P2 … P10), each level's chargers by name the same way.
    public var levels: [Level] {
        Dictionary(grouping: stations, by: \.level)
            .map { Level(level: $0.key, stations: $0.value.sorted { Self.natural($0.name, $1.name) }) }
            .sorted { Self.natural($0.level, $1.level) }
    }

    public func isIncluded(_ deviceId: Int64) -> Bool { !excluded.contains(deviceId) && !isAutoExcluded(deviceId) }

    /// The draft with one charger switched. With Avoid shared on, a shared charger's switch is its
    /// override: on adds it to `include` (and takes it out of the manual list), off takes it out of
    /// `include` (auto-excluded again, never newly into the manual list; one the brain had there by
    /// hand goes back, so on then off again changes nothing).
    public func setting(_ deviceId: Int64, included: Bool) -> CpExcludedChargersDraft {
        let overrides = avoidShared && shared.contains(deviceId)
        let restoresManual = overrides && !included && saved.contains(deviceId)
        let nextExcluded = restoresManual || (!included && !overrides) ? excluded.union([deviceId])
            : excluded.subtracting([deviceId])
        let nextInclude = !overrides ? include : included ? include.union([deviceId]) : include.subtracting([deviceId])
        return CpExcludedChargersDraft(stations: stations, saved: saved, excluded: nextExcluded, avoidShared: avoidShared,
                                       savedInclude: savedInclude, include: nextInclude)
    }

    public var isDirty: Bool { excluded != saved || include != savedInclude }
    public var isTooMany: Bool { excluded.count > CpBrainSettingsPatch.maxExcludedChargers }

    /// What Save sends: the whole manual list and the whole override list, each only when it
    /// changed; nil with nothing to save or more than the brain keeps.
    public var patch: CpBrainSettingsPatch? {
        guard isDirty, !isTooMany, !isNoneIncluded else { return nil }
        return CpBrainSettingsPatch(excludedChargers: excluded != saved ? excluded.sorted() : nil,
                                    includeShared: include != savedInclude ? include.sorted() : nil)
    }

    public var joiningLine: String {
        let rows = all
        return "Joining \(includedCount) of \(rows.count) \(rows.count == 1 ? "charger" : "chargers")"
    }

    /// The line after a save of this draft.
    public var savedLine: String {
        let left = effectiveExcluded.count
        return left == 0 ? "Saved — every charger is joined" : "Saved — \(left) excluded"
    }

    /// The row's badge: "Shared" for a charger that shares power (whenever the brain has read it),
    /// else "2-port" for a two-port one; nil for neither.
    public func badge(_ station: CpBrainStation) -> String? {
        if shared.contains(station.deviceId) { return CpAvoidSharedText.badge }
        return station.twoPort ? CpExcludedChargersText.twoPort : nil
    }

    /// A shared charger's caption in place of its ports line: "Included by you", the measured
    /// session, or "Auto-excluded · shared power"; nil for the ports line.
    public func caption(_ station: CpBrainStation, locale: Locale = .current,
                        timeZone: TimeZone = .current) -> String? {
        let id = station.deviceId
        guard shared.contains(id), !excluded.contains(id) else { return nil }
        if avoidShared && include.contains(id) { return CpAvoidSharedText.includedByYou }
        if let share = station.shared, share.source == .measured, let kw = share.kw, let at = share.measuredAt {
            return CpAvoidSharedText.measured(kw: kw, on: at, locale: locale, timeZone: timeZone)
        }
        return isAutoExcluded(id) ? CpAvoidSharedText.autoExcluded : nil
    }

    private static func natural(_ a: String, _ b: String) -> Bool {
        a.compare(b, options: [.numeric, .caseInsensitive]) == .orderedAscending
    }
}

/// The Join step's charger count: the site's chargers less the excluded ones (an id not at the
/// site excludes none).
public func cpIncludedChargerCount(deviceIds: [Int64], excluded: [Int64]?) -> Int {
    let left = Set(deviceIds).subtracting(excluded ?? [])
    return left.count
}

/// The site's chargers, each once: the Join step's "of M".
public func cpSiteChargerCount(deviceIds: [Int64]) -> Int { Set(deviceIds).count }

/// The row's and the page's words.
public enum CpExcludedChargersText {
    public static let rowTitle = "Excluded chargers"
    public static let noList = "Check plugs once to load the charger list"
    public static let checkPlugs = "Check plugs"
    public static let reading = "Reading the chargers…"
    public static let footnote = "Off: a join leaves the charger out, and Auto never accepts it."
    public static let twoPort = "2-port"
    public static let tooMany = HaBrainText.tooManyExcluded
    public static let noPlace = HaBrainText.noStationsLocation
    public static let noneIncluded = "Every charger is off. Join won’t work until you include at least one."
    /// A Save refused as out of date (409 `unknown-charger`): the list was read again.
    public static let listChanged = "The charger list changed. It’s been reloaded — make your changes again."
    /// The linked account (or brain) changed while the page was open: its list was read instead.
    public static let accountChanged = "This iPhone is linked to another account now. Its charger list has been loaded — nothing was saved."
    public static let saveFailedTitle = "Couldn’t save"

    /// A saved excluded charger the brain's last read did not list.
    public static func keptName(_ deviceId: Int64) -> String { "Charger \(deviceId) (not in the last read)" }

    /// "None", or how many the brain excludes now.
    public static func rowSubtitle(_ excluded: [Int64]) -> String {
        excluded.isEmpty ? "None" : "\(Set(excluded).count) excluded"
    }

    /// "1 port · 6.6 kW"; the power is left out where the map names none.
    public static func detail(_ station: CpBrainStation, locale: Locale = .current) -> String {
        let ports = "\(station.ports) \(station.ports == 1 ? "port" : "ports")"
        guard let kw = station.maxPowerKw else { return ports }
        let power = kw.formatted(.number.precision(.fractionLength(0...1)).locale(locale))
        return "\(ports) · \(power) kW"
    }

    /// While in line: whether ChargePoint honoured the list.
    public static func queued(_ stations: CpBrainQueuedStations) -> String {
        let queued = "ChargePoint queued \(stations.queued) \(stations.queued == 1 ? "charger" : "chargers")"
        switch stations.excludedQueued {
        case 0: return queued + " (no excluded ones)"
        case 1: return queued + " (1 excluded one still queued)"
        default: return queued + " (\(stations.excludedQueued) excluded ones still queued)"
        }
    }

    /// The page's subtitle: the site and when its chargers were read.
    public static func subtitle(site: String?, readAt: Date?, locale: Locale = .current,
                                timeZone: TimeZone = .current) -> String? {
        let read = readAt.map { "Read " + HearthTimeFormatter.shortTime($0, locale: locale, timeZone: timeZone) }
        let parts = [site, read].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
