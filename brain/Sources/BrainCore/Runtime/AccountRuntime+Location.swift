import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore

/// What a location search found.
public enum LocationSearch: Sendable, Equatable {
    /// The sites near the point, the biggest first (none in an empty area).
    case found([OfferedLocation])
    /// ChargePoint did not answer with a station list.
    case unavailable
    /// Another search is running.
    case busy
    /// `LocationPolicy.maxSearches` searches in the last minute.
    case tooMany
    /// The public map is held back: a DataDome back-off, or the hourly budget is spent.
    case limited
}

/// A settings change from `PUT /v1/settings`: any of the location, the accept mode and the
/// alerts. Never watch-only: that is a logged command.
struct SettingsChange: Sendable, Equatable {
    enum Location: Sendable, Equatable {
        case clear
        /// A site a search offered, by its id.
        case offered(id: String)
    }

    let location: Location?
    let acceptMode: CpAcceptMode?
    let alerts: AlertsChange?
    /// The whole list (an empty one clears it); nil leaves it as it is.
    var excludedChargers: [Int64]? = nil
    /// "Avoid shared chargers" (0.3.9); nil leaves it as it is.
    var avoidShared: Bool? = nil
    /// The whole list of shared chargers switched back on (0.3.9); nil leaves it as it is.
    var includeShared: [Int64]? = nil
    /// "Full speed only" (0.3.9); nil leaves it as it is.
    var fullSpeedOnly: Bool? = nil
}

/// The alerts a change names, each on or off; the others are left as they are.
struct AlertsChange: Sendable, Equatable {
    /// Every alert, in the order notes list them.
    static let names: [(name: String, path: WritableKeyPath<BrainAlertPrefs, Bool> & Sendable)] = [
        ("offer", \.offer), ("accepted", \.accepted), ("snoozed", \.snoozed), ("second", \.second), ("move", \.move),
    ]

    let values: [String: Bool]

    func applied(to prefs: BrainAlertPrefs) -> BrainAlertPrefs {
        Self.names.reduce(prefs) { result, alert in
            guard let on = values[alert.name] else { return result }
            var next = result
            next[keyPath: alert.path] = on
            return next
        }
    }
}

/// Why a settings change was refused before anything was saved.
enum SettingsChangeError: Error, Equatable {
    /// The id names no site a search offered within the last hour (or since the brain started).
    case unknownLocation
    /// A run is active: its location may not change or go away (ruling R24).
    case runActive
    /// An excluded charger is not one of the location's (or no location is saved).
    case unknownCharger
}

// Location discovery (ruling P3: from ChargePoint's public station map, with no session) and the
// owner's settings changes.
extension AccountRuntime {
    static let unknownLocationNote = "That location is no longer offered; search again"
    static let settingsNotSavedNote = "The settings could not be saved"
    static let runActiveNote = "The location can't change while a run is active"

    // MARK: - Discovery

    /// The ChargePoint sites near a point (`cpBounds(lat:lon:)`), from the public station map: no
    /// session, no cookie, no sign-in. The call is recorded as a map-host call event. Each site
    /// offered is remembered for `LocationPolicy.offerLifetime`, so it can be saved by its id.
    /// `lat` and `lon` must already be valid (the API checks them); they are never logged.
    public func discoverLocations(lat: Double, lon: Double) async -> LocationSearch {
        switch searches.admitting(at: clock.now()) {
        case .failure(.busy):
            await log.info("Refused a location search: another one is running")
            return .busy
        case .failure(.tooMany):
            await log.warning("Refused a location search: \(LocationPolicy.maxSearches) in the last minute")
            return .tooMany
        case .success(let admitted):
            searches = admitted
        }
        defer { searches = searches.finished() }
        let stations: [CpStation]
        switch await publicStations(cpBounds(lat: lat, lon: lon), owners: true) {
        case .stations(let found): stations = found
        case .heldBack: return .limited
        case .blocked, .failed: return .unavailable
        }
        let sites = cpLocations(stations)
        let usable = sites.filter { LocationPolicy.problem($0) == nil }
        if usable.count < sites.count {
            await log.warning("Location search: \(sites.count - usable.count) of \(sites.count) sites not offered "
                + "(wider than a search, or too many chargers)")
        }
        let offers = usable.prefix(LocationPolicy.maxLocations).map(OfferedLocation.init)
        offeredLocations = offeredLocations.remembering(offers, at: clock.now())
        await log.info("Location search offered \(offers.count) sites")
        return .found(offers)
    }

    /// Test seam (see `stationsCallHook`).
    func setStationsCallHook(_ hook: (@Sendable () async -> Void)?) {
        stationsCallHook = hook
    }

    /// How one public stations call went: its stations, a block (DataDome or a 429), nothing
    /// usable, or no call at all (`heldBack`: a block's back-off, or the owner's hourly budget).
    enum PublicStationsRead: Sendable { case stations([CpStation]), blocked, failed, heldBack }

    /// One public stations call through the brain's transport (never a cookie: the request sets
    /// none and the transport keeps none), under the public map's guard (`PublicMapGuard`): none
    /// is made during a block's back-off, and an owner's call (`owners`: checkPlugs, the location
    /// search) is made only within the hourly budget. A 401 here is not a lapse (there is no
    /// session to lapse), and the reply's cookies are not kept.
    func publicStations(_ bounds: CpBounds, owners: Bool = false) async -> PublicStationsRead {
        let what = "map host · \(LocationPolicy.callName)"
        let now = clock.now()
        if publicMap.backingOff(at: now) {
            await log.info("\(what): not called; ChargePoint's public map is backing off after a block")
            return .heldBack
        }
        if owners, publicMap.budgetSpent(at: now) {
            await log.info("\(what): not called; \(PublicMapPolicy.hourlyCalls) calls in the last hour")
            return .heldBack
        }
        if owners { publicMap = publicMap.spending(at: now) }
        let read = await callPublicStations(bounds, what: what)
        switch read {
        case .stations: publicMap = publicMap.after(.good, at: clock.now())
        case .blocked: publicMap = publicMap.after(.blocked, at: clock.now())
        case .failed, .heldBack: break
        }
        return read
    }

    private func callPublicStations(_ bounds: CpBounds, what: String) async -> PublicStationsRead {
        let request: URLRequest
        do {
            request = try cpPublicStationsRequest(bounds)
        } catch {
            await log.error("\(what): the request could not be built (\(type(of: error)))")
            return .failed
        }
        await stationsCallHook?()
        let started = ContinuousClock.now
        var reply: (data: Data, response: HTTPURLResponse)?
        var failure: Error?
        do {
            reply = try await CpLane.sending { try await transport(request) }
        } catch {
            failure = error
        }
        let ms = cpElapsedMs(since: started)
        let outcome = Self.publicMapOutcome(CpReadOutcome.classify(reply: reply, error: failure), reply: reply)
        if let event = outcome.event(host: .map, name: LocationPolicy.callName, ms: ms) {
            await record(event, at: clock.now())
        }
        let body: String
        switch outcome {
        case .ok(_, let text): body = text
        case .unauthorized: await log.warning("\(what): ChargePoint replied 401"); return .failed
        case .blocked: await log.warning("\(what): blocked by DataDome"); return .blocked
        case .refused(let code): await log.warning("\(what): ChargePoint replied \(code)"); return .failed
        case .unreachable(let reason): await log.warning("\(what): ChargePoint \(reason)"); return .failed
        case .cancelled: return .failed
        }
        switch PublicStationList.parse(body) {
        case .success(let parsed):
            if parsed.skipped > 0 {
                await log.warning("\(what): \(parsed.skipped) of \(parsed.total) stations in the reply were malformed "
                    + "or repeated; skipped")
            }
            keepStationPorts(parsed.ports)
            return .stations(parsed.stations)
        case .failure(.notAList(let detail)):
            await log.warning("\(what): the reply is not a station list (\(detail))")
            return .failed
        case .failure(.noUsableStation(let total)):
            await log.warning("\(what): none of the \(total) stations in the reply is usable")
            return .failed
        }
    }

    /// The public map's reading of a reply: a 429, and DataDome by any status (its body, or for a
    /// non-2xx reply its header or cookie), are blocks; the rest as `CpReadOutcome.classify` says.
    static func publicMapOutcome(_ outcome: CpReadOutcome, reply: (data: Data, response: HTTPURLResponse)?)
        -> CpReadOutcome {
        guard outcome != .blocked, let (data, response) = reply else { return outcome }
        if response.statusCode == 429 { return .blocked }
        if (200..<300).contains(response.statusCode) { return cpBodyNamesDataDome(data) ? .blocked : outcome }
        return cpIsDataDomeBlock(data: data, response: response) ? .blocked : outcome
    }

    // MARK: - Settings changes

    /// Applies the owner's change and saves it, logged as a `saveSettings` request (received →
    /// Saved, or Failed with the reason). Watch-only is never changed here, whatever `change`
    /// holds. Returns the settings now in force.
    /// - Throws `BrainStarting` before boot, `SettingsChangeError.unknownLocation` for an id no
    ///   recent search offered, `.runActive` for a location change during a run, and the file
    ///   error when the save failed.
    func changeSettings(_ change: SettingsChange, source: BrainRequestSource = .dashboard) async throws
        -> BrainSettings {
        let requestId = await receiveEntry(StoreVocabulary.saveSettings, source: source)
        guard keptFilesLoaded else {
            await finishEntry(requestId, ok: false, label: "Failed", note: BrainStarting().description)
            throw BrainStarting()
        }
        let location: CpLocation?
        switch change.location {
        case nil, .clear:
            location = nil
        case .offered(let id):
            guard let offered = offeredLocations.location(id: id, at: clock.now()),
                  LocationPolicy.problem(offered) == nil else {
                await finishEntry(requestId, ok: false, label: "Failed", note: Self.unknownLocationNote)
                throw SettingsChangeError.unknownLocation
            }
            location = offered
        }
        let saved: (old: BrainSettings, new: BrainSettings)
        do {
            saved = try await updateSettings { current in
                var next = current
                if change.location != nil { next.location = location }
                if let mode = change.acceptMode { next.acceptMode = mode }
                if let alerts = change.alerts { next.alerts = alerts.applied(to: current.alerts) }
                if let on = change.avoidShared { next.avoidShared = on }
                if let on = change.fullSpeedOnly { next.fullSpeedOnly = on }
                let excluded = try Self.applyingExcluded(change.excludedChargers, to: next, from: current)
                return try Self.applyingIncluded(change.includeShared, to: excluded, from: current)
            }
        } catch {
            await finishEntry(requestId, ok: false, label: "Failed", note: Self.refusalNote(error))
            throw error
        }
        if saved.old.location != saved.new.location, let site = sharedSiteKey {
            // A new place: its chargers' station details are read again (rule 2).
            await context.stationInfo.placeChanged(to: site, at: clock.now())
            await refreshSharedKnown(site)
        }
        if saved.new.avoidShared, !saved.old.avoidShared { wakeEarly() }
        let note = Self.settingsNote(old: saved.old, new: saved.new)
        await log.info("Settings from \(source.title): \(note)")
        await finishEntry(requestId, ok: true, label: "Saved", note: note)
        return saved.new
    }

    /// The excluded chargers after a change: the list given (each must be at the location now in
    /// force, else `.unknownCharger`), or, with none given, the old list less any charger the
    /// location in force no longer has.
    static func applyingExcluded(_ excluded: [Int64]?, to next: BrainSettings, from current: BrainSettings) throws
        -> BrainSettings {
        var result = next
        if let excluded {
            guard ExcludedChargersPolicy.allAt(excluded, next.location) else {
                throw SettingsChangeError.unknownCharger
            }
            result.excludedChargers = excluded.sorted()
        } else if next.location != current.location {
            result.excludedChargers = ExcludedChargersPolicy.kept(current.excludedChargers, at: next.location)
        }
        return result
    }

    /// The shared chargers switched back on after a change (0.3.9), as `applyingExcluded` treats the
    /// excluded list: the list given (each at the location in force, else `.unknownCharger`), or,
    /// with none given, the old list less any charger the location in force no longer has.
    static func applyingIncluded(_ included: [Int64]?, to next: BrainSettings, from current: BrainSettings) throws
        -> BrainSettings {
        var result = next
        if let included {
            guard ExcludedChargersPolicy.allAt(included, next.location) else { throw SettingsChangeError.unknownCharger }
            result.includeShared = included.sorted()
        } else if next.location != current.location {
            result.includeShared = ExcludedChargersPolicy.kept(current.includeShared, at: next.location)
        }
        return result
    }

    /// A settings body the API refused (malformed, oversized, or naming watch-only), logged as a
    /// failed `saveSettings` row for the audit trail. `note` is the brain's own wording; it never
    /// quotes the body.
    func recordRefusedSettings(note: String, source: BrainRequestSource = .dashboard) async {
        let requestId = await receiveEntry(StoreVocabulary.saveSettings, source: source)
        await finishEntry(requestId, ok: false, label: "Failed", note: note)
    }

    private static func refusalNote(_ error: any Error) -> String {
        switch error {
        case is BrainStarting: BrainStarting().description
        case SettingsChangeError.runActive: runActiveNote
        case SettingsChangeError.unknownLocation: unknownLocationNote
        case SettingsChangeError.unknownCharger: unknownChargerNote
        default: settingsNotSavedNote
        }
    }

    /// "Saved: location MG1, accept mode Right away, alerts offer off", naming only what changed.
    static func settingsNote(old: BrainSettings, new: BrainSettings) -> String {
        var parts: [String] = []
        if old.location != new.location { parts.append(new.location.map { "location \($0.title)" } ?? "no location") }
        if old.acceptMode != new.acceptMode { parts.append("accept mode \(new.acceptMode.title)") }
        let alerts = AlertsChange.names.filter { old.alerts[keyPath: $0.path] != new.alerts[keyPath: $0.path] }
            .map { "\($0.name) \(new.alerts[keyPath: $0.path] ? "on" : "off")" }
        if !alerts.isEmpty { parts.append("alerts " + alerts.joined(separator: ", ")) }
        if old.excludedChargers != new.excludedChargers {
            parts.append(new.excludedChargers.isEmpty ? "no excluded chargers"
                : "excluded chargers " + new.excludedChargers.map(String.init).joined(separator: ", "))
        }
        if old.avoidShared != new.avoidShared { parts.append("avoid shared chargers \(new.avoidShared ? "on" : "off")") }
        if old.includeShared != new.includeShared {
            parts.append(new.includeShared.isEmpty ? "no shared chargers included"
                : "shared chargers included " + new.includeShared.map(String.init).joined(separator: ", "))
        }
        if old.fullSpeedOnly != new.fullSpeedOnly { parts.append("full speed only \(new.fullSpeedOnly ? "on" : "off")") }
        return parts.isEmpty ? "Saved; nothing changed" : "Saved: " + parts.joined(separator: ", ")
    }
}
