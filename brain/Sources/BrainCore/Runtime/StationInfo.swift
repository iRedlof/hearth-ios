import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore

/// ChargePoint's station detail (`GET map-prod/v3/station/info?deviceId=&use_cache=false`), read
/// anonymously (no session, no cookie) like the public map, for its `sharedPower` and
/// `reducedPower` flags (verified anonymous 2026-12-12; research doc "Test read").
///
/// The reply also names other drivers (`lastChargedVehicles`), the host and the address. None of it
/// is decoded: `StationInfoReply` names only the four fields the brain uses, so nothing else is
/// ever kept, stored or logged.
enum StationInfoPolicy {
    /// An entry is read again once it is this old (the flags are configuration, not live state).
    static let ttl: TimeInterval = 7 * 24 * 3600
    /// At least this long between two station-detail calls, brain-wide (every account).
    static let spacing: TimeInterval = 30
    /// The back-off after a 401, a 403 or a bot check: 1, 2, then 4 h (as the sign-in back-off).
    static func backoff(stops: Int) -> TimeInterval {
        [3600, 7200, 14400][min(max(stops, 1), 3) - 1]
    }
    /// A charger whose read failed otherwise (404, 5xx, a bad reply) waits 1, 2, 4 h … and at
    /// most a week before it is tried again: never at every restart.
    static func failedRetry(failures: Int) -> TimeInterval {
        min(3600 * pow(2, Double(max(failures, 1) - 1)), ttl)
    }
    /// A charger no account's place has named this long is dropped from the cache.
    static let forgetAfter: TimeInterval = 30 * 24 * 3600
    /// A session's measurement is kept this long.
    static let measuredLifetime: TimeInterval = 90 * 24 * 3600
    /// Opening the Excluded chargers page wants the badges for this long (reads while it is open).
    static let pageWants: TimeInterval = 30 * 60
    /// The journal's words for a page window opening and ending (QA-87, `JournalEntry.Kind.stationInfo`).
    static let windowWanted = "wanted"
    static let windowEnded = "ended"
    static let callName = StoreVocabulary.stationInfo

    /// The request, with the public map's headers (the transport adds its own defaults).
    static func request(deviceId: Int64) throws -> URLRequest {
        guard deviceId > 0, let url = URL(string: CpClient.MAP + "v3/station/info?deviceId=\(deviceId)&use_cache=false")
        else { throw URLError(.badURL) }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("NA-US", forHTTPHeaderField: "cp-region")
        return request
    }
}

/// Which kind of client asked for the station details (QA-87): a fixed word for the journal, from
/// the route it read (never an install id, a user or an address).
public enum StationInfoClient: String, Sendable, CaseIterable {
    /// `/v1/phone/location/stations`: the phone's Excluded chargers page.
    case phone
    /// `/v1/accounts/{id}/location/stations`: the Hearth Brain page (admin).
    case dashboard
    /// `/v1/location/stations`: the first account's legacy route.
    case legacy

    init(scope: RouteScope) {
        switch scope {
        case .phone: self = .phone
        case .account: self = .dashboard
        case .legacy: self = .legacy
        }
    }

    /// "the phone", "the dashboard", "the legacy route": for the log.
    var title: String { self == .legacy ? "the legacy route" : "the \(rawValue)" }
}

/// The only fields of a station-detail reply the brain decodes. Everything else in the reply
/// (other drivers in `lastChargedVehicles`, `hostName`, the address and coordinates) is never read.
struct StationInfoReply: Decodable, Equatable {
    struct PortsInfo: Decodable, Equatable {
        struct Port: Decodable, Equatable {
            struct PowerRange: Decodable, Equatable {
                let max: Double?
                private enum CodingKeys: String, CodingKey { case max }
                init(from decoder: any Decoder) throws {
                    let c = try decoder.container(keyedBy: CodingKeys.self)
                    max = StationInfoReply.number(c, .max)
                }
            }
            let powerRange: PowerRange?
        }
        let portCount: Int?
        let ports: [Port]?
    }

    let sharedPower: Bool
    let reducedPower: Bool
    let portsInfo: PortsInfo?

    private enum CodingKeys: String, CodingKey { case sharedPower, reducedPower, portsInfo }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Both flags must be there as booleans: a reply without them is not a station detail.
        sharedPower = try c.decode(Bool.self, forKey: .sharedPower)
        reducedPower = try c.decode(Bool.self, forKey: .reducedPower)
        // `try?`: the ports are a nicety (the port's power); an odd shape there leaves them out.
        portsInfo = try? c.decodeIfPresent(PortsInfo.self, forKey: .portsInfo)
    }

    /// A number, or a decimal string ("6.6", as ChargePoint sends power).
    fileprivate static func number<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> Double? {
        if let text = c.lenient(String.self, key) { return Double(text).flatMap { $0.isFinite && $0 > 0 ? $0 : nil } }
        return c.lenient(Double.self, key).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    }

    /// The reply's entry, read at `now`; nil when the body is not a station detail.
    static func entry(_ body: Data, at now: Date) -> StationInfoEntry? {
        // `try?`: any refusal means "not a station detail"; its text could quote the body.
        guard let reply = try? JSONDecoder().decode(StationInfoReply.self, from: body) else { return nil }
        let best = reply.portsInfo?.ports?.compactMap { $0.powerRange?.max }.max()
        return StationInfoEntry(readAt: now, sharedPower: reply.sharedPower, reducedPower: reply.reducedPower,
                                portKw: best, portCount: reply.portsInfo?.portCount)
    }
}

/// ChargePoint's station details, by charger, shared by every account of this brain (they are
/// public configuration: only the `sharedPower` / `reducedPower` flags and the port power). A
/// session's own measurement is never kept here: it is the account's (`MeasuredChargers`).
///
/// Kept in `station-info.json` at the data root (0600), with the back-offs, so a restart neither
/// re-reads a charger nor forgets a stop or a failing charger. Keyed by charger, so another
/// account's place, or a changed charger list, reads only the chargers missing or expired. A
/// charger no account's place has named for `StationInfoPolicy.forgetAfter` is dropped. A file
/// that cannot be read starts empty: it is a cache, and the reads that refill it are paced.
public actor StationInfoBook {
    struct Failure: Codable, Sendable, Equatable {
        /// Failed reads in a row, and the last one's time.
        let count: Int
        let at: Date
    }

    struct Kept: Codable, Sendable, Equatable {
        static let currentVersion = 2
        var version = currentVersion
        var entries: [String: StationInfoEntry] = [:]
        /// When an account's place last named the charger (for `forgetAfter`).
        var seen: [String: Date] = [:]
        var failures: [String: Failure] = [:]
        /// 401/403/bot checks in a row, and the last one's time (the brain-wide back-off).
        var stops = 0
        var stoppedAt: Date?
    }

    /// How one call went.
    enum Result: Sendable, Equatable {
        case read(StationInfoEntry)
        /// 401, 403 or a bot check: every read stops for the back-off.
        case stopped
        /// Any other failure (404, 5xx, a reply that is not a station detail): this charger
        /// waits its own back-off (`StationInfoPolicy.failedRetry`).
        case failed
        /// It never left (the gate's hold, a pause, a shutdown): no back-off; only the pace is spent,
        /// so a long hold is tried again every 30 s at most, never in a tight loop.
        case notSent
    }

    private let url: URL?
    private let directorySync: OwnerOnlyFile.DirectorySync
    private var kept: Kept
    private var lastCallAt: Date?
    private var inFlight = false
    /// Why the last write of station-info.json failed (its type only), until one succeeds; the
    /// cache keeps working from memory meanwhile, and the runtime logs it.
    private(set) var saveFailure: String?

    /// `url` nil: memory only.
    public init(url: URL? = nil) {
        self.init(url: url, directorySync: OwnerOnlyFile.systemDirectorySync)
    }

    init(url: URL?, directorySync: @escaping OwnerOnlyFile.DirectorySync) {
        self.url = url
        self.directorySync = directorySync
        // `try?`: a missing, unreadable or older cache starts empty (see the type's note).
        let data = url.flatMap { try? OwnerOnlyFile.read($0) }
        let decoded = data.flatMap { try? JSONDecoder().decode(Kept.self, from: $0) }
        kept = decoded?.version == Kept.currentVersion ? decoded ?? Kept() : Kept()
    }

    // MARK: - Reads

    /// The next of `ids` to read at `now`, claimed (the caller must `finish` it), or nil when none
    /// is due, the pace or the back-off holds, or another read is in flight.
    func claim(ids: [Int64], at now: Date) -> Int64? {
        noteSeen(ids, at: now)
        guard !inFlight, mayCall(at: now), let id = due(ids, at: now).first else { return nil }
        inFlight = true
        lastCallAt = now
        return id
    }

    /// When a read of one of `ids` may next be made; nil when none is due before its own time.
    func nextCallAt(ids: [Int64], at now: Date) -> Date? {
        var earliest: Date?
        for id in ids {
            let at = dueAt(String(id), at: now)
            earliest = min(earliest ?? at, at)
        }
        guard var at = earliest else { return nil }
        if let last = lastCallAt { at = max(at, last + StationInfoPolicy.spacing) }
        if let until = backoffUntil { at = max(at, until) }
        return max(at, now)
    }

    func finish(id: Int64, _ result: Result, at now: Date) {
        inFlight = false
        let key = String(id)
        switch result {
        case .read(let entry):
            kept.failures[key] = nil
            kept.entries[key] = entry
            kept.stops = 0
            kept.stoppedAt = nil
        case .stopped:
            kept.stops += 1
            kept.stoppedAt = now
        case .failed:
            kept.failures[key] = Failure(count: (kept.failures[key]?.count ?? 0) + 1, at: now)
        case .notSent:
            return
        }
        save(at: now)
    }

    /// The details known of `ids` (by charger id as text), marking them seen.
    func entries(_ ids: [Int64], at now: Date) -> [String: StationInfoEntry] {
        noteSeen(ids, at: now)
        var found: [String: StationInfoEntry] = [:]
        for id in ids { found[String(id)] = kept.entries[String(id)] }
        return found
    }

    /// Whether the brain-wide back-off holds at `now`.
    func stopped(at now: Date) -> Bool { backoffUntil.map { now < $0 } ?? false }

    // MARK: - Private

    private var backoffUntil: Date? {
        guard kept.stops > 0, let at = kept.stoppedAt else { return nil }
        return at + StationInfoPolicy.backoff(stops: kept.stops)
    }

    private func mayCall(at now: Date) -> Bool {
        // A clock stepped back before the stop holds too.
        if let until = backoffUntil, let at = kept.stoppedAt, now < at || now < until { return false }
        if let last = lastCallAt, now >= last, now.timeIntervalSince(last) < StationInfoPolicy.spacing { return false }
        return true
    }

    /// When `key` is next due: now when never read, else at its entry's expiry, or after its own
    /// failure back-off, whichever is later.
    private func dueAt(_ key: String, at now: Date) -> Date {
        var at = kept.entries[key].map { $0.readAt > now ? now : $0.readAt + StationInfoPolicy.ttl } ?? now
        if let failure = kept.failures[key] {
            at = max(at, failure.at > now ? now : failure.at + StationInfoPolicy.failedRetry(failures: failure.count))
        }
        return at
    }

    private func due(_ ids: [Int64], at now: Date) -> [Int64] {
        ids.filter { dueAt(String($0), at: now) <= now }
    }

    /// Marks `ids` as named by a place now (in memory; written with the next change, at most a
    /// day late, which `forgetAfter` allows for).
    private func noteSeen(_ ids: [Int64], at now: Date) {
        for id in ids {
            let key = String(id)
            if let last = kept.seen[key], now >= last, now.timeIntervalSince(last) < 86400 { continue }
            kept.seen[key] = now
        }
    }

    private func save(at now: Date) {
        prune(at: now)
        guard let url else { return }
        do {
            _ = try OwnerOnlyFile.write(try JSONEncoder().encode(kept), to: url, directorySync: directorySync)
            saveFailure = nil
        } catch {
            saveFailure = "\(type(of: error))"
        }
    }

    /// Drops every charger no place has named for `forgetAfter`.
    private func prune(at now: Date) {
        let cutoff = now - StationInfoPolicy.forgetAfter
        let stale = Set(kept.seen.filter { $0.value < cutoff }.map(\.key))
        let known = Set(kept.entries.keys).union(kept.failures.keys)
        let unseen = known.filter { kept.seen[$0] == nil }
        for key in stale.union(unseen) {
            kept.entries[key] = nil
            kept.failures[key] = nil
            kept.seen[key] = nil
        }
    }
}
