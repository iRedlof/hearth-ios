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
    /// A charger whose read failed otherwise (5xx, timeout) is tried again after this.
    static let failedRetry: TimeInterval = 3600
    /// Opening the Excluded chargers page wants the badges for this long (reads while it is open).
    static let pageWants: TimeInterval = 30 * 60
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

/// The station details of every saved site, shared by every account of this brain (it is public
/// data): one per charger, for `StationInfoPolicy.ttl`, plus the chargers a session measured as
/// shared. Kept in `station-info.json` at the data root (0600), with the back-off, so a restart
/// neither re-reads the site nor forgets a stop. A file that cannot be read starts empty: it is a
/// cache, and the reads that refill it are paced.
public actor StationInfoBook {
    struct Site: Codable, Sendable, Equatable {
        var entries: [String: StationInfoEntry] = [:]
        var measured: [String: MeasuredShared] = [:]
        /// The place changed to this site then: entries read before are due again.
        var staleBefore: Date?
    }

    struct Kept: Codable, Sendable, Equatable {
        static let currentVersion = 1
        var version = currentVersion
        var sites: [String: Site] = [:]
        /// 401/403/bot checks in a row, and the last one's time (the back-off).
        var stops = 0
        var stoppedAt: Date?
    }

    /// How one call went.
    enum Result: Sendable, Equatable {
        case read(StationInfoEntry)
        /// 401, 403 or a bot check: every read stops for the back-off.
        case stopped
        /// Any other failure: this charger waits `failedRetry`.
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
    private var failedAt: [String: Date] = [:]
    /// Why the last write of station-info.json failed (its errno only), until one succeeds; the
    /// cache keeps working from memory meanwhile, and the runtime logs it.
    private(set) var saveFailure: String?

    /// `url` nil: memory only (tests).
    public init(url: URL? = nil) {
        self.init(url: url, directorySync: OwnerOnlyFile.systemDirectorySync)
    }

    init(url: URL?, directorySync: @escaping OwnerOnlyFile.DirectorySync) {
        self.url = url
        self.directorySync = directorySync
        // `try?`: a missing or unreadable cache starts empty (see the type's note).
        let data = url.flatMap { try? OwnerOnlyFile.read($0) }
        let decoded = data.flatMap { try? JSONDecoder().decode(Kept.self, from: $0) }
        kept = decoded?.version == Kept.currentVersion ? decoded ?? Kept() : Kept()
    }

    // MARK: - Reads

    /// The next charger of `site` to read at `now`, claimed (the caller must `finish` it), or nil
    /// when none is due, the pace or the back-off holds, or another read is in flight.
    func claim(site: String, ids: [Int64], at now: Date) -> Int64? {
        guard !inFlight, mayCall(at: now), let id = due(site: site, ids: ids, at: now).first else { return nil }
        inFlight = true
        lastCallAt = now
        return id
    }

    /// When a read of `site` may next be made; nil when none of its chargers is due.
    func nextCallAt(site: String, ids: [Int64], at now: Date) -> Date? {
        guard !due(site: site, ids: ids, at: now).isEmpty else { return nil }
        var at = lastCallAt.map { $0 + StationInfoPolicy.spacing } ?? now
        if let until = backoffUntil { at = max(at, until) }
        return max(at, now)
    }

    func finish(site: String, id: Int64, _ result: Result, at now: Date) {
        inFlight = false
        let key = String(id)
        switch result {
        case .read(let entry):
            failedAt[key] = nil
            kept.sites[site, default: Site()].entries[key] = entry
            kept.stops = 0
            kept.stoppedAt = nil
        case .stopped:
            kept.stops += 1
            kept.stoppedAt = now
        case .failed:
            failedAt[key] = now
            return
        case .notSent:
            return
        }
        save()
    }

    /// The owner saved `site` as the place: its chargers are read again.
    func placeChanged(to site: String, at now: Date) {
        kept.sites[site, default: Site()].staleBefore = now
        save()
    }

    /// A session measured `id` at about half power (`SharedMeasure`).
    func measured(site: String, id: Int64, kw: Double, at now: Date) {
        kept.sites[site, default: Site()].measured[String(id)] = MeasuredShared(at: now, kw: kw)
        save()
    }

    /// What is known of `site`'s chargers.
    func site(_ site: String) -> Site { kept.sites[site] ?? Site() }

    /// Whether the back-off holds at `now`.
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

    private func due(site: String, ids: [Int64], at now: Date) -> [Int64] {
        let known = kept.sites[site] ?? Site()
        return ids.filter { id in
            let key = String(id)
            if let failed = failedAt[key], now >= failed, now.timeIntervalSince(failed) < StationInfoPolicy.failedRetry {
                return false
            }
            guard let entry = known.entries[key] else { return true }
            if let stale = known.staleBefore, entry.readAt < stale { return true }
            return now < entry.readAt || now.timeIntervalSince(entry.readAt) >= StationInfoPolicy.ttl
        }
    }

    private func save() {
        guard let url else { return }
        do {
            _ = try OwnerOnlyFile.write(try JSONEncoder().encode(kept), to: url, directorySync: directorySync)
            saveFailure = nil
        } catch {
            saveFailure = "\(type(of: error))"
        }
    }
}
