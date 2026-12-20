import Foundation
import HearthCore

/// Excluded chargers (0.3.6 spike): chargers at the saved location the owner never wants. A join
/// leaves them out of its `deviceIds` (the map box is unchanged) and Auto never accepts an offer
/// for one: it alerts and lets the offer lapse. It never leaves the line for one.
enum ExcludedChargersPolicy {
    /// The most chargers one account may exclude.
    static let maxCount = 20

    /// Whether every id is one of `location`'s chargers (none to check with an empty list).
    static func allAt(_ ids: [Int64], _ location: CpLocation?) -> Bool {
        guard !ids.isEmpty else { return true }
        guard let location else { return false }
        return Set(ids).isSubset(of: Set(location.deviceIds))
    }

    /// The ids still at `location` (another site keeps none of the old one's), sorted.
    static func kept(_ ids: [Int64], at location: CpLocation?) -> [Int64] {
        guard let location else { return [] }
        let here = Set(location.deviceIds)
        return ids.filter(here.contains).sorted()
    }

    /// The location a join names: `location` without the excluded chargers, or nil when that
    /// leaves none (the join is refused, `ActionNotes.allExcluded`).
    static func joinLocation(_ location: CpLocation, excluding ids: [Int64]) -> CpLocation? {
        guard !ids.isEmpty else { return location }
        let excluded = Set(ids)
        let left = location.deviceIds.filter { !excluded.contains($0) }
        guard !left.isEmpty else { return nil }
        return CpLocation(name: location.name, address: location.address, deviceIds: left, bounds: location.bounds,
                          city: location.city, state: location.state, label: location.label)
    }
}

/// One excluded offer, as its note is told once (0.3.7): the offer (its start) and its charger
/// (device and port). Not the deadline, which ChargePoint may move for the same offer.
struct ExcludedOfferKey: Sendable, Equatable {
    let deviceID: Int64
    let port: Int?
    let startMs: Int64?

    init(_ deviceID: Int64, _ identity: CpObservedIdentity) {
        self.deviceID = deviceID
        port = identity.port
        startMs = identity.startMs
    }
}

/// What ChargePoint queued at the last reading: how many chargers, and how many of them are
/// excluded (the spike's question: does ChargePoint honor a subset join?).
public struct QueuedStations: Sendable, Equatable {
    public let queued: Int
    public let excludedQueued: Int

    static func from(_ identity: CpObservedIdentity?, excluded: [Int64]) -> QueuedStations? {
        guard let identity, identity.queued, !identity.stationIDs.isEmpty else { return nil }
        let set = Set(excluded)
        return QueuedStations(queued: identity.stationIDs.count,
                              excludedQueued: identity.stationIDs.filter(set.contains).count)
    }
}

/// A station's ports as the public map lists them, which HearthCore's `CpStation` does not keep:
/// how many, each one's power (kW, in outlet order; nil when the map names none) and the most.
struct StationPorts: Sendable, Equatable {
    let count: Int
    let powerKw: [Double?]
    let maxPowerKw: Double?

    /// From one raw `map_data.stations[]` entry (already through the strict gate).
    static func from(_ station: [String: Any]) -> StationPorts {
        let ports = (station["ports"] as? [[String: Any]] ?? [])
            .sorted { number($0["outlet_number"]) ?? 0 < number($1["outlet_number"]) ?? 0 }
        let count = (number(station["total_port_count"]).flatMap { Int(exactly: $0.rounded()) }) ?? ports.count
        let maxPower = (station["max_power"] as? [String: Any]).flatMap { number($0["max"]) }
        return StationPorts(count: count, powerKw: ports.map { number($0["available_power"]) }, maxPowerKw: maxPower)
    }

    /// A finite JSON number, or a decimal string ("6.6", as the map sends power); never a boolean.
    private static func number(_ value: Any?) -> Double? {
        if let text = value as? String { return Double(text).flatMap { $0.isFinite ? $0 : nil } }
        guard let number = value as? NSNumber, APIInput.jsonBoolean(number) == nil, number.doubleValue.isFinite else {
            return nil
        }
        return number.doubleValue
    }
}

/// `GET /v1/location/stations`: the saved site's chargers from the last good map read for it
/// (an owner's checkPlugs or a run's paced read), with no ChargePoint call of its own. Nil
/// `stations` until a read has answered for this site.
public struct LocationStations: Sendable, Equatable {
    public struct Station: Sendable, Equatable {
        public let deviceId: Int64
        public let name: String
        public let level: String
        public let ports: Int
        public let portPowerKw: [Double?]
        public let maxPowerKw: Double?
        public let excluded: Bool
        /// Shared power (0.3.9, `SharedStatus`); nil when not shared or not known.
        public var shared: SharedPower? = nil
        /// Left out by Avoid-shared (shared, not switched back on, not in the manual list).
        public var autoExcluded = false
        /// Shared and switched back on by the owner.
        public var includedShared = false
        /// A two-port unit: a hint that two offers may share one pedestal's power.
        public var twoPort: Bool { ports == 2 }
    }

    public let location: CpLocation
    public let checkedAt: Date?
    public var stations: [Station]?
    /// The newest station-detail answer for the site's chargers (0.3.9); nil before any.
    public var sharedCheckedAt: Date? = nil
    /// How many of the site's chargers the station detail has answered for.
    public var sharedRead = 0

    static func build(_ location: CpLocation, read: (value: [CpStation], at: Date)?, ports: [Int64: StationPorts],
                      excluded: [Int64]) -> LocationStations {
        guard let read else { return LocationStations(location: location, checkedAt: nil, stations: nil) }
        let here = Set(location.deviceIds), out = Set(excluded)
        let stations = read.value.filter { here.contains($0.deviceId) }.sorted { $0.deviceId < $1.deviceId }.map {
            let kept = ports[$0.deviceId]
            let count = kept?.count ?? ($0.free + $0.inUse + $0.offline)
            return Station(deviceId: $0.deviceId, name: $0.name, level: $0.level, ports: count,
                           portPowerKw: kept?.powerKw ?? [], maxPowerKw: kept?.maxPowerKw,
                           excluded: out.contains($0.deviceId))
        }
        return LocationStations(location: location, checkedAt: read.at, stations: stations)
    }
}

extension AccountRuntime {
    static let unknownChargerNote = "Those chargers aren't at the saved location"

    /// The saved site's stations from the last map read (`LocationStations`); nil with no location.
    /// `wantedBy`: the page is open on that client, so station details are read for its badges
    /// (0.3.9), and the window it opens is journaled with it (QA-87).
    public func locationStations(wantedBy client: StationInfoClient? = nil) async -> LocationStations? {
        guard let location = settings.location else { return nil }
        await refreshSharedKnown()
        if let client { await wantStationInfo(by: client, at: clock.now()) }
        var view = LocationStations.build(location, read: phone.stations.lastGood(location), ports: stationPorts,
                                          excluded: settings.excludedChargers)
        let auto = Set(SharedChargersPolicy.autoExcluded(settings, shared: sharedChargers()))
        let included = Set(settings.includeShared)
        view.stations = view.stations?.map { station in
            var next = station
            next.shared = sharedPower(station.deviceId)
            next.autoExcluded = auto.contains(station.deviceId)
            next.includedShared = next.shared != nil && included.contains(station.deviceId)
            return next
        }
        let site = sharedSiteView()
        view.sharedCheckedAt = site.checkedAt
        view.sharedRead = site.read
        return view
    }

    /// Keeps the ports of a good map read: this reply's, plus the saved site's from earlier ones
    /// (a search elsewhere never drops them), so the kept set stays bounded.
    func keepStationPorts(_ read: [Int64: StationPorts]) {
        let saved = Set(settings.location?.deviceIds ?? [])
        stationPorts = stationPorts.filter { saved.contains($0.key) }.merging(read) { _, new in new }
    }

    /// Tells the owner, once per offer, that Auto did not accept an excluded charger's offer: the
    /// snapshot's alert and the log always, a push when the offer alerts are on.
    func tellExcludedOffer(_ device: Int64, _ identity: CpObservedIdentity) async {
        let key = ExcludedOfferKey(device, identity)
        auto.excludedLapsing = key
        guard auto.excludedTold != key else { return }
        auto.excludedTold = key
        let charger = spot?.offerCharger ?? "charger \(device)"
        let text = "Offer for \(charger) (excluded): not accepted"
        actionAlert = text
        await log.info("Auto alert: \(text)")
        guard cpAlertAllowed(.offer, prefs: settings.alerts.cpPrefs) else { return }
        await pushAlert(.offer, CpAlertContent(title: "Offer for \(charger) (excluded)",
                                               body: "Not accepted; it will lapse.", id: "cp.offer"))
    }

    /// The excluded charger an offer names, while one is offered: Auto never accepts it.
    func excludedOffer(_ identity: CpObservedIdentity) -> Int64? {
        guard identity.phase == "ACCEPT_PENDING", let device = identity.deviceID,
              effectiveExcluded().contains(device) else { return nil }
        return device
    }
}
