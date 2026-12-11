import Foundation
import HearthCore

/// The limits of location discovery (`GET /v1/locations`) and of the locations it offers.
///
/// A location is only ever saved from the brain's own copy of one it offered (by `id`), never
/// from what a caller describes. ChargePoint's reply is checked as well (`problem`): a site whose
/// stations spread wider than the searched area is never offered, so a join can never name an
/// area larger than `cpBounds` gives.
public enum LocationPolicy {
    /// The area searched around a point: HearthCore's `cpBounds` default span (Android's AREA_SPAN).
    static let searchSpan = 0.022
    /// `cpLocations` pads each site's stations by this much on every side.
    static let locationPad = 0.0004
    /// The widest a site's bounds may be: the searched area plus the pad on both sides (and a
    /// rounding allowance far below a metre).
    static let maxBoundsSpan = searchSpan + 2 * locationPad + 1e-9
    /// A site with more chargers than this is not offered (the largest real garages have tens).
    static let maxChargers = 250
    /// At most this many sites are offered per search, the biggest first.
    static let maxLocations = 50
    /// The longest name, address, city or state offered.
    static let maxTextLength = 200
    /// How long an offered site can be saved by its id, and how many are remembered.
    static let offerLifetime: TimeInterval = 3600
    static let maxRemembered = 256
    /// At most `maxSearches` searches per `searchWindow`, and one at a time: the public map is
    /// ChargePoint's, and DataDome watches it.
    /// Below the hourly budget the searches share with checkPlugs (`PublicMapPolicy.hourlyCalls`),
    /// so a burst is still stopped here first.
    static let maxSearches = 4
    static let searchWindow: TimeInterval = 60
    /// The call's secret-free name in events.
    static let callName = StoreVocabulary.publicStations
    static let idPrefix = "loc-"
    static let idHexDigits = 16

    private static let latitudes = (-90 - locationPad)...(90 + locationPad)
    private static let longitudes = (-180 - locationPad)...(180 + locationPad)

    /// Why `location` may not be offered or saved; nil when it may. Names no contents.
    static func problem(_ location: CpLocation) -> String? {
        if location.name.isEmpty { return "no name" }
        let texts = [location.name, location.address, location.city, location.state, location.label]
        if texts.contains(where: { $0.count > maxTextLength }) { return "a text is too long" }
        let ids = location.deviceIds
        guard (1...maxChargers).contains(ids.count) else { return "\(ids.count) chargers" }
        guard ids.allSatisfy({ $0 > 0 }), zip(ids, ids.dropFirst()).allSatisfy({ $0 < $1 }) else {
            return "charger ids not positive, unique and sorted"
        }
        return boundsProblem(location.bounds)
    }

    private static func boundsProblem(_ b: CpBounds) -> String? {
        guard [b.swLat, b.swLon, b.neLat, b.neLon].allSatisfy(\.isFinite) else { return "bounds not finite" }
        guard latitudes.contains(b.swLat), latitudes.contains(b.neLat),
              longitudes.contains(b.swLon), longitudes.contains(b.neLon) else { return "bounds off the map" }
        guard b.swLat < b.neLat, b.swLon < b.neLon else { return "bounds inverted" }
        guard b.neLat - b.swLat <= maxBoundsSpan, b.neLon - b.swLon <= maxBoundsSpan else {
            return "bounds wider than a search"
        }
        return nil
    }

    /// `loc-` and 16 lowercase hex digits: a hash of everything the site is (FNV-1a, 64 bits), so
    /// the same site has the same id on every search. Not a secret and not a check: an id only
    /// finds the brain's own copy among the offers it remembers.
    static func id(for location: CpLocation) -> String {
        let b = location.bounds
        let parts = [location.deviceIds.map(String.init).joined(separator: ","),
                     "\(b.swLat)", "\(b.swLon)", "\(b.neLat)", "\(b.neLon)",
                     location.name, location.address, location.city, location.state, location.label]
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in parts.joined(separator: "\u{1F}").utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        let hex = String(hash, radix: 16)
        return idPrefix + String(repeating: "0", count: idHexDigits - hex.count) + hex
    }

    /// Whether `text` has the shape of an id this brain hands out.
    static func isID(_ text: String) -> Bool {
        guard text.hasPrefix(idPrefix) else { return false }
        let digits = text.dropFirst(idPrefix.count)
        return digits.count == idHexDigits && digits.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }
}

/// A site a search offered, with the id it can be saved by.
public struct OfferedLocation: Sendable, Equatable {
    public let id: String
    public let location: CpLocation

    init(location: CpLocation) {
        id = LocationPolicy.id(for: location)
        self.location = location
    }
}

/// The sites recent searches offered: each for `offerLifetime`, at most `maxRemembered` (the
/// oldest go first). A value: every change returns a new one.
struct OfferedLocations: Sendable {
    private struct Entry: Sendable {
        let location: CpLocation
        let offeredAt: Date
    }

    private let entries: [String: Entry]

    init() { entries = [:] }

    private init(entries: [String: Entry]) { self.entries = entries }

    var count: Int { entries.count }

    /// These offers added (an id offered again is refreshed), the expired ones gone.
    func remembering(_ offers: [OfferedLocation], at now: Date) -> OfferedLocations {
        var kept = entries.filter { Self.isFresh($0.value, at: now) }
        for offer in offers { kept[offer.id] = Entry(location: offer.location, offeredAt: now) }
        guard kept.count > LocationPolicy.maxRemembered else { return OfferedLocations(entries: kept) }
        let newest = kept.sorted { ($0.value.offeredAt, $0.key) > ($1.value.offeredAt, $1.key) }
            .prefix(LocationPolicy.maxRemembered)
        return OfferedLocations(entries: Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) }))
    }

    /// The site offered as `id`, while its offer lasts.
    func location(id: String, at now: Date) -> CpLocation? {
        guard let entry = entries[id], Self.isFresh(entry, at: now) else { return nil }
        return entry.location
    }

    /// Within `offerLifetime` either way, so a clock stepped back cannot keep an offer forever.
    private static func isFresh(_ entry: Entry, at now: Date) -> Bool {
        abs(now.timeIntervalSince(entry.offeredAt)) <= LocationPolicy.offerLifetime
    }
}

/// The location searches: one at a time, at most `maxSearches` per `searchWindow`. A value.
struct SearchLimiter: Sendable {
    enum Refusal: Error, Sendable { case busy, tooMany }

    private let started: [Date]
    private let running: Bool

    init() { self.init(started: [], running: false) }

    private init(started: [Date], running: Bool) {
        self.started = started
        self.running = running
    }

    /// The limiter with a search started at `now`, or why none may start. A start "in the
    /// future" (the clock stepped back) no longer counts.
    func admitting(at now: Date) -> Result<SearchLimiter, Refusal> {
        guard !running else { return .failure(.busy) }
        let recent = started.filter { $0 <= now && now.timeIntervalSince($0) < LocationPolicy.searchWindow }
        guard recent.count < LocationPolicy.maxSearches else { return .failure(.tooMany) }
        return .success(SearchLimiter(started: recent + [now], running: true))
    }

    func finished() -> SearchLimiter { SearchLimiter(started: started, running: false) }
}
