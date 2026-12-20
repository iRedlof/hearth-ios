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

    /// This account's own measurement of `id`, while it is younger than 90 days.
    func measurement(_ id: Int64, at now: Date) -> MeasuredShared? {
        guard let kept = measuredChargers[String(id)], now >= kept.at,
              now.timeIntervalSince(kept.at) < StationInfoPolicy.measuredLifetime else { return nil }
        return kept
    }

    /// The shared status of `id` (rule 1): ChargePoint's flags from the brain-wide book (this
    /// runtime's copy, `sharedKnown`), and only this account's own measurement.
    func sharedPower(_ id: Int64) -> SharedPower? {
        SharedStatus.of(info: sharedKnown[String(id)], measured: measurement(id, at: clock.now()),
                        mapPortKw: stationPorts[id]?.maxPowerKw)
    }

    /// True: shared; false: known not shared; nil: not known.
    func sharedKnownState(_ id: Int64) -> Bool? {
        if sharedPower(id) != nil { return true }
        return SharedStatus.knownNotShared(info: sharedKnown[String(id)], measured: measurement(id, at: clock.now()))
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
    /// or with every charger excluded (the join is refused, `ActionNotes.allExcluded`). The copy of
    /// the book is brought up to date first (a join right after a restart leaves them out too).
    func joinLocation() async -> CpLocation? {
        await refreshSharedKnown()
        return joinLocationNow()
    }

    /// The same from this runtime's copy as it is (no suspension).
    func joinLocationNow() -> CpLocation? {
        settings.location.flatMap { ExcludedChargersPolicy.joinLocation($0, excluding: effectiveExcluded()) }
    }

    /// The settings' view of the site's shared chargers (`SharedSiteView`).
    func sharedSiteView() -> SharedSiteView {
        let shared = sharedChargers()
        let here = Set((settings.location?.deviceIds ?? []).map(String.init))
        let read = sharedKnown.filter { here.contains($0.key) }
        return SharedSiteView(autoExcluded: SharedChargersPolicy.autoExcluded(settings, shared: shared),
                              read: read.count,
                              checkedAt: read.values.map(\.readAt).max(),
                              zeroIncluded: SharedChargersPolicy.zeroIncluded(settings, shared: shared))
    }

    /// The stations route asked for the badges: station details are read while the page is open.
    /// A window that opens is journaled once, with the kind of client that opened it (QA-87); a read
    /// within it only extends it. The window is checked and saved, and its lines journaled, with no
    /// suspension in between, so reads at the same time open one window (#279 review); the log
    /// lines come after.
    func wantStationInfo(by client: StationInfoClient, at now: Date) async {
        let until = now + StationInfoPolicy.pageWants
        let opens = stationInfoPageUntil.map { now >= $0 } ?? true
        // A window that lapsed unseen (the loop not yet past its end) ends before the new one.
        let ended = opens ? closeStationInfoPage(at: now) : nil
        stationInfoPageUntil = until
        if opens {
            journal.log(JournalEntry(t: now, kind: .stationInfo).with {
                $0.outcome = StationInfoPolicy.windowWanted
                $0.source = client.rawValue
                $0.deadline = until
            })
        }
        wakeEarly()
        if let ended { await logStationInfoPageEnded(ended) }
        if opens { await log.info("Station details wanted by \(client.title) until \(until.formatted(JournalTime.style))") }
    }

    /// The window's end, once it is past (QA-87): journaled once, then forgotten. Checked at each
    /// step, so it is told at the first step after it (its `deadline` is the end itself).
    func endStationInfoPageIfOver(at now: Date) async {
        if let ended = closeStationInfoPage(at: now) { await logStationInfoPageEnded(ended) }
    }

    /// Forgets a window past its end and journals its end, with no suspension; the end, or nil.
    private func closeStationInfoPage(at now: Date) -> Date? {
        guard let until = stationInfoPageUntil, now >= until else { return nil }
        stationInfoPageUntil = nil
        journal.log(JournalEntry(t: now, kind: .stationInfo).with {
            $0.outcome = StationInfoPolicy.windowEnded
            $0.deadline = until
        })
        return until
    }

    private func logStationInfoPageEnded(_ until: Date) async {
        await log.info("Station details no longer wanted (since \(until.formatted(JournalTime.style)))")
    }

    /// Whether station details are wanted at `now` (rule 2).
    func stationInfoWanted(at now: Date) -> Bool {
        guard settings.location != nil else { return false }
        return settings.avoidShared || (stationInfoPageUntil.map { now < $0 } ?? false)
    }

    /// This runtime's copy of the book for the saved site's chargers: from the saved cache at
    /// boot, at the start of every step (before Auto decides), and before a join.
    func refreshSharedKnown() async {
        guard let ids = settings.location?.deviceIds else {
            sharedKnown = [:]
            return
        }
        sharedKnown = await context.stationInfo.entries(ids, at: clock.now())
    }

    // MARK: - The read

    /// Reads one due charger of the saved site when wanted and allowed. Sets `stationInfoNextAt`
    /// for the loop's wake.
    func readStationInfoIfDue() async {
        guard let location = settings.location else {
            stationInfoNextAt = nil
            return
        }
        let book = context.stationInfo
        let now = clock.now()
        await endStationInfoPageIfOver(at: now)
        guard stationInfoWanted(at: now), !publicMap.backingOff(at: now) else {
            stationInfoNextAt = nil
            return
        }
        if let id = await book.claim(ids: location.deviceIds, at: now) {
            let result = await CpLane.working(.background) { await callStationInfo(id) }
            await book.finish(id: id, result, at: clock.now())
            await refreshSharedKnown()
            if let failure = await book.saveFailure, failure != stationInfoSaveLogged {
                stationInfoSaveLogged = failure
                await log.warning("station-info.json could not be saved (\(failure)); the cache is kept in memory")
            }
        }
        stationInfoNextAt = await book.nextCallAt(ids: location.deviceIds, at: clock.now())
    }

    // MARK: - The account's own files

    /// The account's measured chargers and its session's told alerts, at boot. A file that cannot
    /// be read is logged and starts empty (a measurement is only a hint; an alert told twice is
    /// the worst that follows, and the session's own state is read again).
    func loadSharedFiles() async {
        if let data = await readKept(paths.measuredChargers, "measured-chargers.json") {
            do {
                measuredChargers = try JSONDecoder().decode(MeasuredChargers.self, from: data).byCharger
            } catch {
                await log.warning("measured-chargers.json could not be read (\(type(of: error))); starting with none")
            }
        }
        if let data = await readKept(paths.power, "power.json") {
            do {
                let kept = try JSONDecoder().decode(PowerKept.self, from: data)
                power = PowerTrack(kept: kept)
                powerKeptOnDisk = kept
                siteMaxCharging = kept.siteMaxCharging
            } catch {
                await log.warning("power.json could not be read (\(type(of: error))); the session starts afresh")
            }
        }
        await loadStaleSignInMark()
        await refreshSharedKnown()
    }

    private func readKept(_ url: URL, _ name: String) async -> Data? {
        do {
            return try OwnerOnlyFile.read(url)
        } catch {
            await log.warning("\(name) could not be read (\(type(of: error)))")
            return nil
        }
    }

    /// Saves this account's measurements (90 days at most).
    func saveMeasured(at now: Date) async {
        measuredChargers = measuredChargers.filter {
            now >= $0.value.at && now.timeIntervalSince($0.value.at) < StationInfoPolicy.measuredLifetime
        }
        await writeKept(MeasuredChargers(byCharger: measuredChargers), to: paths.measuredChargers,
                        "measured-chargers.json")
    }

    /// Saves the session's told alerts (`PowerKept`); none kept with no session. Returns whether
    /// the file now says so.
    func savePower() async -> Bool {
        guard let kept = power.kept else {
            do {
                _ = try OwnerOnlyFile.remove(paths.power, directorySync: config.directorySync)
                return true
            } catch {
                await log.warning("power.json could not be removed (\(type(of: error)))")
                return false
            }
        }
        return await writeKept(kept, to: paths.power, "power.json")
    }

    @discardableResult
    private func writeKept<Value: Encodable>(_ value: Value, to url: URL, _ name: String) async -> Bool {
        do {
            _ = try OwnerOnlyFile.write(try JSONEncoder().encode(value), to: url, directorySync: config.directorySync)
            return true
        } catch {
            await log.warning("\(name) could not be saved (\(type(of: error))); kept in memory")
            return false
        }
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
