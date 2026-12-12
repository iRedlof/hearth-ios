import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore

// "Avoid shared chargers" (0.3.9): the station-detail reads that find shared chargers, and the
// effective excluded list every join, Auto step and view uses (`SharedChargersPolicy`).
//
// Reads (plan rule 2):
// - only while the owner has Avoid-shared on, or while the Excluded chargers page is open
//   (`StationInfoPolicy.pageWants` after its last read of the stations route);
// - each charger of the saved site once, cached for 7 days in the brain-wide book (shared by every
//   account), and again when the place changes;
// - one call per 30 s brain-wide, on the background lane, through the gate (refused in a DataDome
//   hold) and never while the public map backs off; a 401, 403 or bot check stops every read for
//   1, 2, then 4 h. No other polling.
extension AccountRuntime {
    // MARK: - What is known

    /// The saved site's id in the book (`OfferedLocation.id`); nil with no location.
    var sharedSiteKey: String? { settings.location.map { OfferedLocation(location: $0).id } }

    /// The shared status of `id` at the saved site (rule 1), from this runtime's copy of the book.
    func sharedPower(_ id: Int64) -> SharedPower? {
        guard let known = sharedKnown, known.site == sharedSiteKey else { return nil }
        let key = String(id)
        return SharedStatus.of(info: known.data.entries[key], measured: known.data.measured[key],
                               mapPortKw: stationPorts[id]?.maxPowerKw)
    }

    /// True: shared; false: known not shared; nil: not known.
    func sharedKnownState(_ id: Int64) -> Bool? {
        if sharedPower(id) != nil { return true }
        guard let known = sharedKnown, known.site == sharedSiteKey else { return nil }
        let key = String(id)
        return SharedStatus.knownNotShared(info: known.data.entries[key], measured: known.data.measured[key])
            ? false : nil
    }

    /// The saved site's chargers known shared, any source.
    func sharedChargers() -> Set<Int64> {
        Set((settings.location?.deviceIds ?? []).filter { sharedPower($0) != nil })
    }

    /// Manual ∪ (Avoid-shared ? shared − includeShared : ∅): what joins leave out, Auto never
    /// accepts, and the views treat as excluded.
    func effectiveExcluded() -> [Int64] {
        SharedChargersPolicy.effective(settings, shared: sharedChargers())
    }

    /// The location a join names: the saved one less the effective excluded; nil with none saved,
    /// or with every charger excluded (the join is refused, `ActionNotes.allExcluded`).
    func joinLocation() -> CpLocation? {
        settings.location.flatMap { ExcludedChargersPolicy.joinLocation($0, excluding: effectiveExcluded()) }
    }

    /// The settings' view of the site's shared chargers (`SharedSiteView`).
    func sharedSiteView() -> SharedSiteView {
        let shared = sharedChargers()
        let here = Set(settings.location?.deviceIds ?? [])
        let entries = sharedKnown.flatMap { $0.site == sharedSiteKey ? $0.data.entries : nil } ?? [:]
        let read = entries.filter { Int64($0.key).map(here.contains) ?? false }
        return SharedSiteView(autoExcluded: SharedChargersPolicy.autoExcluded(settings, shared: shared),
                              read: read.count,
                              checkedAt: read.values.map(\.readAt).max(),
                              zeroIncluded: SharedChargersPolicy.zeroIncluded(settings, shared: shared))
    }

    /// The stations route asked for the badges: station details are read while the page is open.
    func wantStationInfo(at now: Date) {
        stationInfoPageUntil = now + StationInfoPolicy.pageWants
        wakeEarly()
    }

    /// Whether station details are wanted at `now` (rule 2).
    func stationInfoWanted(at now: Date) -> Bool {
        guard settings.location != nil else { return false }
        return settings.avoidShared || (stationInfoPageUntil.map { now < $0 } ?? false)
    }

    // MARK: - The read

    /// Brings this runtime's copy of the book up to date, then reads one due charger when wanted
    /// and allowed. Sets `stationInfoNextAt` for the loop's wake.
    func readStationInfoIfDue() async {
        guard let site = sharedSiteKey, let location = settings.location else {
            stationInfoNextAt = nil
            return
        }
        let book = context.stationInfo
        let now = clock.now()
        await refreshSharedKnown(site)
        guard stationInfoWanted(at: now), !publicMap.backingOff(at: now) else {
            stationInfoNextAt = nil
            return
        }
        if let id = await book.claim(site: site, ids: location.deviceIds, at: now) {
            let result = await CpLane.working(.background) { await callStationInfo(id) }
            await book.finish(site: site, id: id, result, at: clock.now())
            await refreshSharedKnown(site)
            if let failure = await book.saveFailure, failure != stationInfoSaveLogged {
                stationInfoSaveLogged = failure
                await log.warning("station-info.json could not be saved (\(failure)); the cache is kept in memory")
            }
        }
        stationInfoNextAt = await book.nextCallAt(site: site, ids: location.deviceIds, at: clock.now())
    }

    func refreshSharedKnown(_ site: String) async {
        sharedKnown = (site, await context.stationInfo.site(site))
    }

    /// One station-detail call (anonymous: the request sets no cookie, and the reply's are not
    /// kept). Only the flags and the port power are decoded (`StationInfoReply`); nothing of the
    /// body is logged.
    private func callStationInfo(_ id: Int64) async -> StationInfoBook.Result {
        let what = "map host · \(StationInfoPolicy.callName)"
        let request: URLRequest
        do {
            request = try StationInfoPolicy.request(deviceId: id)
        } catch {
            await log.error("\(what): the request could not be built (\(type(of: error)))")
            return .failed
        }
        let started = ContinuousClock.now
        var reply: (data: Data, response: HTTPURLResponse)?
        var failure: Error?
        do {
            reply = try await CpLane.sending { try await transport(request) }
        } catch {
            failure = error
        }
        let outcome = Self.publicMapOutcome(CpReadOutcome.classify(reply: reply, error: failure), reply: reply)
        if let event = outcome.event(host: .map, name: StationInfoPolicy.callName, ms: cpElapsedMs(since: started)) {
            await record(event, at: clock.now())
        }
        switch outcome {
        case .ok:
            guard let data = reply?.data, let entry = StationInfoReply.entry(data, at: clock.now()) else {
                await log.warning("\(what): charger \(id): the reply is not a station detail")
                return .failed
            }
            await log.debug("\(what): charger \(id) read (shared \(entry.sharedPower), reduced \(entry.reducedPower))")
            return .read(entry)
        case .unauthorized, .refused(code: 403):
            await log.warning("\(what): ChargePoint refused it; station details stop for the back-off")
            return .stopped
        case .blocked:
            await log.warning("\(what): blocked by a bot check; station details stop for the back-off")
            publicMap = publicMap.after(.blocked, at: clock.now())
            return .stopped
        case .refused(let code):
            await log.warning("\(what): ChargePoint replied \(code)")
            return .failed
        case .unreachable(let reason):
            await log.warning("\(what): ChargePoint \(reason)")
            return .failed
        case .cancelled:
            return .notSent
        }
    }
}
