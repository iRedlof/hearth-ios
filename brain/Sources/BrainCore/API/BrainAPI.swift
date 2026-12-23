import Foundation
import HearthCore
import Hummingbird

/// Limits of the internal API.
public enum BrainAPIPolicy {
    /// The largest request body accepted (credentials, commands and settings); larger is 413.
    public static let maxBodyBytes = 4096
    /// `GET /v1/requests?limit=`: the accepted range and the default.
    public static let requestsLimit = 1...500
    public static let defaultRequestsLimit = ReadPolicy.snapshotRequests
    /// `GET /v1/requests?filter=` values (the dashboard's log filters).
    public static let requestFilters: Set<String> = ["all", "failed", "dropped"]
    /// The only route without the bearer.
    public static let healthPath = "/v1/health"
    /// The 409 refusals of `POST /v1/command`.
    public static let watchOnly = "watch-only"
    public static let noLocation = "no-location"
    public static let notSignedIn = "not-signed-in"
    /// A request id already used by another command (0.3.11): never "already received".
    public static let requestIdReused = CP_REQUEST_ID_REUSED
    /// Where a command may come from (an "auto" request is the brain's own, never the API's).
    public static let commandSources: Set<BrainRequestSource> = [.iphone, .dashboard]
    /// Any failed public stations read: no HTTP code or ChargePoint text is passed on.
    public static let chargePointUnavailable = "chargepoint unavailable"
    /// A settings change before boot has loaded the saved settings.
    public static let brainStarting = "brain starting"
}

/// The brain's internal JSON API (spec §5.4), reached only by the `hearth_brain` integration over
/// the add-on network. Every route except `GET /v1/health` requires the shared bearer.
///
/// - `GET /v1/snapshot`: the dashboard's `BrainSnapshot` (`SnapshotJSON`). `?client=iphone` or
///   `dashboard` names the reader (`clients` in the snapshot); any other value is 400.
/// - `GET /v1/requests?filter=all|failed|dropped&limit=1..500&before=<id>`: `{"requests": [BrainRequest]}`,
///   newest first; `before` pages back from that request ("Show earlier"; 400 for an id the log lacks).
/// - `POST /v1/command` `{"command", "source", "requestId", "minutes"?, "target"?, "via"?}` takes a
///   postable command (`StoreVocabulary.postable`; any other word is 400). `via` (0.3.2, `iphone`
///   only) names where on the phone it was sent (`BrainCommandVia`; any other value is dropped) for
///   the row's "Received from iPhone (Widget)". Each one run answers
///   202 `{"requestId"}` once its request row is in the store; an id the store already has is 202
///   again and never run twice, checked before the 409/429/503 gates (a retry after a lost 202).
///   Request ids are lowercase on the wire and accepted in any case.
///   - `signIn` and the acting commands (join, leave, accept, snooze, rejoin, still, done) are
///     queued and run one at a time. While watch-only is on (or not yet known, before boot) an
///     acting command is 409 `{"error":"watch-only"}`; `join` with no saved location is 409
///     `{"error":"no-location"}`. `snooze` needs `minutes` 10, 15, 30 or 60, and no other command
///     takes it (else 400). accept, snooze, rejoin, still and done must name the `target` the
///     owner was shown, `{phase, stationIds?, deviceId?, port?, startMs?}` (at most 50
///     whole-number ids; a key left out is not checked), else 400 (`APIInput.targetRequired`
///     when it is missing): when ChargePoint shows something else, nothing is sent. `leave` may
///     name it (0.3.42, `capabilities.leaveTarget`; checked by `CommandTarget.allowsLeave`). `stop`
///     names its own `{sessionId}`.
///   - `watchOnlyOn` / `watchOnlyOff` are applied at once, before the reply. Off needs the brain
///     booted (else 503 `{"error":"brain starting"}`) and signed in with saved credentials
///     (else 409 `{"error":"not-signed-in"}`); on before boot is remembered.
///   - `autoOn` / `autoOff` are queued with the acting commands and call no ChargePoint endpoint.
///     They are taken while watch-only is on too (Auto then takes no step). Before boot they are
///     503 `{"error":"brain starting"}`; `autoOn` with no saved location is 409
///     `{"error":"no-location"}`. autoOn arms the run, or starts one when the last reading shows a
///     place in line at the saved location; autoOff disarms it, and ends it with no place in line.
/// - `POST /v1/credentials` saves the ChargePoint email and password and answers 204 at once; the
///   runtime's loop then signs in with them. `DELETE /v1/credentials` forgets them (204). Each is
///   logged as a `saveCredentials` / `forgetCredentials` request row. Neither ever echoes or logs
///   a value.
/// - `GET /v1/locations?lat=&lon=`: the ChargePoint sites near a point, from the public station
///   map with no session (ruling P3): `{"locations":[{id, name, address, chargers, deviceIds,
///   bounds}]}`, `[]` in an empty area. `lat` -90...90 and `lon` -180...180, plain decimals, else
///   400; any ChargePoint failure is 502 `{"error":"chargepoint unavailable"}`; one search at a
///   time and at most `LocationPolicy.maxSearches` a minute, else 429. The call is a map-host
///   call event.
/// - `GET /v1/location/stations` (0.3.6): the saved site's chargers from the last map read
///   (an owner's checkPlugs or a run's), `{location{id, name}, checkedAt, stations}`: each
///   `{deviceId, name, level, ports, portPowerKw, maxPowerKw, twoPort, excluded}`, `stations` and
///   `checkedAt` null before a read. It makes no ChargePoint call. No saved location is 409
///   `{"error":"no-location"}`.
/// - `PUT /v1/settings` with any of `{location, acceptMode, alerts, excludedChargers}` answers 200
///   with the settings now in force. `excludedChargers` (0.3.6) is the whole list of the location's
///   chargers a join leaves out and Auto never accepts (at most 20 ids; an id not at the location
///   in force is 409 `{"error":"unknown-charger"}`); a location change keeps only the ones the new
///   one has. `location` is null (none) or `{"id"}` of a site offered by a search
///   in the last hour (else 409 `{"error":"unknown-location"}`); during a run the location may
///   not change or be cleared (409 `{"error":"run-active"}`). A body naming `watchOnly` is 400:
///   that is changed only by its logged commands. Before boot, 503 `{"error":"brain starting"}`.
///   Each change, and each refused body, is a `saveSettings` request row.
/// - `POST /v1/push/register` `{deviceId, environment, scope, alertToken?, pushToStartToken?,
///   activityTokens?, activityStartedAt?}`: the phone's whole push state (Phase 3b; the start, 0.3.2), 204. Ids and tokens are taken in
///   any case and kept in lowercase; no tokens at all forgets the phone. A bad field is 400 naming
///   the rule only. A phone linked to an account is registered there; under `/v1/accounts/{id}`, another
///   account's phone is 409.
/// - `PUT /v1/push/key` `{keyId, teamId, key}` keeps the owner's APNs key and answers 200
///   `{"configured":true,"keyId","teamId"}`, never the key; `DELETE /v1/push/key` forgets it (204).
/// - `POST /v1/phone/diagnostics` (0.3.26, phone scope only): the phone's own record into its
///   account's event journal (`BrainAPI+PhoneDiagnostics.swift`).
/// - `GET /v1/health`: `{"ok":true,"version":...}`.
///
/// Reads go through the `EventStore` actor and the runtime; the API opens no database
/// connection of its own (carry-forward item 9).
public struct BrainAPI: Sendable {
    let host: AccountHost
    let auth: BearerAuth
    let log: BrainLog
    let timeZone: TimeZone
    /// Each phone's diagnostics uploads (`POST /v1/phone/diagnostics`), shared by every copy.
    let diagnosticsLimiter = PhoneDiagnosticsLimiter()
    /// The diagnostics entries each account's journal already has today (a re-sent batch).
    let diagnosticsSeen = PhoneDiagnosticsSeen()

    /// `log` must use the brain's `SecretRegistry` (carry-forward item 2).
    public init(host: AccountHost, secret: String, log: BrainLog, timeZone: TimeZone) {
        self.host = host
        auth = BearerAuth(secret: secret)
        self.log = log
        self.timeZone = timeZone
    }

    /// The routes behind the bearer: what the server (and the tests) serve.
    public func responder() -> BearerResponder<RouterResponder<BasicRequestContext>> {
        BearerResponder(wrapped: router().buildResponder(), auth: auth, openPath: BrainAPIPolicy.healthPath)
    }

    /// The bare routes, without the bearer; only `responder()` may be served.
    func router() -> Router<BasicRequestContext> {
        let router = Router()
        router.get("/v1/health") { _, _ in
            await self.json(.ok, HealthJSON(ok: true, version: BrainVersion.current))
        }
        // Today's routes on the account bound first, the same on any account
        // by id (admin), and on the phone's own account (`X-Hearth-Install`).
        // TODO(brain 0.3.1, plan Task 9 step 7: legacy routes): remove this line once the phone uses
        // /v1/phone/*. Until then they follow "the account bound first" (the oldest boundAt): an
        // unlink or a removal moves them to the next bound account, or to 409 not-bound.
        mountAccountRoutes(router, prefix: "/v1", scope: .legacy)
        mountAccountRoutes(router, prefix: "/v1/accounts/:id", scope: .account)
        mountAccountRoutes(router, prefix: "/v1/phone", scope: .phone)
        // The phone's own diagnostics (0.3.26): on the phone's account only, never legacy or admin.
        router.post("/v1/phone/diagnostics") { request, context in
            await self.onAccount(.phone, request, context) { await self.phoneDiagnostics(request, $0) }
        }
        mountAdminRoutes(router)
        mountPhoneLinkRoutes(router)
        router.put("/v1/push/key") { request, _ in await self.savePushKey(request) }
        router.delete("/v1/push/key") { _, _ in await self.forgetPushKey() }
        return router
    }

    /// `/snapshot`, `/requests`, `/command`, `/credentials`, `/locations`, `/location/stations`,
    /// `/settings` and `/push/register` under `prefix`, each on the one account `scope` resolves (`onAccount`).
    private func mountAccountRoutes(_ router: Router<BasicRequestContext>, prefix: String, scope: RouteScope) {
        router.get("\(prefix)/snapshot") { request, context in
            await self.onAccount(scope, request, context) { await self.snapshot(request, $0) }
        }
        router.get("\(prefix)/requests") { request, context in
            await self.onAccount(scope, request, context) { await self.requests(request, $0) }
        }
        router.post("\(prefix)/command") { request, context in
            await self.onAccount(scope, request, context) { await self.command(request, $0, scope: scope) }
        }
        router.post("\(prefix)/credentials") { request, context in
            await self.onAccount(scope, request, context) { await self.saveCredentials(request, $0) }
        }
        router.delete("\(prefix)/credentials") { request, context in
            await self.onAccount(scope, request, context) { await self.forgetCredentials($0) }
        }
        router.get("\(prefix)/locations") { request, context in
            await self.onAccount(scope, request, context) { await self.locations(request, $0) }
        }
        router.get("\(prefix)/location/stations") { request, context in
            await self.onAccount(scope, request, context) { await self.locationStations($0, scope: scope) }
        }
        router.put("\(prefix)/settings") { request, context in
            await self.onAccount(scope, request, context) { await self.changeSettings(request, $0) }
        }
        router.post("\(prefix)/push/register") { request, context in
            await self.onAccount(scope, request, context) { await self.registerPush(request, $0, scope: scope) }
        }
    }

    // MARK: - Routes

    private func snapshot(_ request: Request, _ unit: AccountUnit) async -> Response {
        var client: SnapshotClient?
        if let text = request.uri.queryParameters["client"] {
            guard let named = SnapshotClient(rawValue: String(text)) else {
                return await refusal(.badRequest, "client must be iphone or dashboard")
            }
            client = named
        }
        return await json(.ok, SnapshotJSON(dto: await unit.runtime.snapshot(client: client)))
    }

    private func requests(_ request: Request, _ unit: AccountUnit) async -> Response {
        let query = request.uri.queryParameters
        let filter = query["filter"].map(String.init) ?? "all"
        guard BrainAPIPolicy.requestFilters.contains(filter) else {
            return await refusal(.badRequest, "filter must be all, failed or dropped")
        }
        let limit: Int
        if let text = query["limit"] {
            guard let value = Int(text), BrainAPIPolicy.requestsLimit.contains(value) else {
                return await refusal(.badRequest, "limit must be a whole number from 1 to 500")
            }
            limit = value
        } else {
            limit = BrainAPIPolicy.defaultRequestsLimit
        }
        var before: UUID?
        if let text = query["before"] {
            guard let id = UUID(uuidString: String(text)) else {
                return await refusal(.badRequest, "before must be a request id")
            }
            before = id
        }
        do {
            let rows = try await unit.runtime.store.requests(filter: filter, limit: limit, before: before)
            return await json(.ok, RequestsJSON(requests: rows.map(RequestJSON.init)))
        } catch EventStoreError.unknownRequest {
            return await refusal(.badRequest, "before names no request in the log")
        } catch {
            await log.error("The request log could not be read: \(error)")
            return await refusal(.internalServerError, "The request log could not be read")
        }
    }

    private func command(_ request: Request, _ unit: AccountUnit, scope: RouteScope) async -> Response {
        let parsed: CommandInput
        let body: Data
        switch await APIInput.commandAndBody(from: request) {
        case .failure(let refused): return await refusal(refused.status, refused.message)
        case .success(let input): (parsed, body) = input
        }
        let kind = parsed.kind
        // A retry of an id already received (its 202 was lost) is 202 again before any gate that
        // may have closed since: a full queue, watch-only turned on, the brain restarting.
        if let command = parsed.command, await alreadyReceived(command, unit) {
            // The same id with another command is never that request (0.3.11): refused, so a phone
            // never takes it for "already received".
            if let earlier = try? await unit.runtime.store.requestCommand(command.requestId),
               earlier != command.kind.rawValue {
                await log.warning("Refused \(command.kind.rawValue) \(wire(command.requestId)): its id is already \(earlier)'s")
                return await refusal(.conflict, BrainAPIPolicy.requestIdReused)
            }
            return await json(.accepted, AcceptedJSON(requestId: command.requestId))
        }
        // A paused account makes no ChargePoint call and takes no acting command.
        if BrainCommandKind.refusedWhilePaused.contains(kind), unit.pause.isOn {
            await log.info("Refused \(kind.rawValue) on \(unit.id.rawValue): the account is paused")
            return await refusal(.locked, .paused)
        }
        // A phone names only itself: a deviceId (where a run's pushes go) must be its install.
        if scope == .phone, let device = parsed.command?.deviceId, let install = PhoneHeaders.install(request),
           UUID(uuidString: device) != install {
            await log.info("Refused \(kind.rawValue) from a phone: its deviceId is not its install id")
            return await refusal(.badRequest, APIInput.phoneDeviceRule)
        }
        // Ruling M7: from a phone, turning watch-only off must say it was confirmed.
        if scope == .phone, kind == .watchOnlyOff, let install = PhoneHeaders.install(request),
           let rule = APIInput.phoneWatchOnlyOffRefusal(body, install: install) {
            await log.info("Refused watchOnlyOff from a phone: \(rule)")
            return await refusal(.badRequest, rule)
        }
        if kind.action != nil, await !unit.runtime.actsAllowed {
            await log.info("Refused \(kind.rawValue) from the API: the brain is watch-only")
            return await refusal(.conflict, BrainAPIPolicy.watchOnly)
        }
        guard let command = parsed.command else {
            return await refusal(.badRequest, parsed.problem ?? "Invalid command")
        }
        if BrainCommandKind.watchOnly.contains(kind) { return await watchOnly(command, unit) }
        if BrainCommandKind.auto.contains(kind) || kind == .joinAuto, await !unit.runtime.keptFilesLoaded {
            await log.info("Refused \(kind.rawValue) \(wire(command.requestId)): the brain is starting")
            return await refusal(.serviceUnavailable, BrainAPIPolicy.brainStarting)
        }
        if kind == .autoOn, await unit.runtime.runRecord == nil, await unit.runtime.settings.location == nil {
            await log.info("Refused autoOn \(wire(command.requestId)): no location is saved")
            return await refusal(.conflict, BrainAPIPolicy.noLocation)
        }
        if kind == .join || kind == .joinAuto, await unit.runtime.settings.location == nil {
            await log.info("Refused join \(wire(command.requestId)): no location is saved")
            return await refusal(.conflict, BrainAPIPolicy.noLocation)
        }
        // A plug check asked for while one waits or runs joins it: one read answers both.
        if kind == .checkPlugs, let waiting = await unit.runtime.joinPlugCheck(command.requestId) {
            await log.info("checkPlugs \(wire(command.requestId)) joins \(wire(waiting))")
            return await json(.accepted, AcceptedJSON(requestId: waiting))
        }
        return await receiveAndQueue(command, unit)
    }

    /// Whether the store already has this command's id. A failed look is not a duplicate: the
    /// receive below decides (it refuses a duplicate itself).
    private func alreadyReceived(_ command: BrainCommand, _ unit: AccountUnit) async -> Bool {
        let name = "\(command.kind.rawValue) \(wire(command.requestId))"
        do {
            guard try await unit.runtime.store.hasRequest(command.requestId) else { return false }
        } catch {
            await log.error("Could not look up \(name): \(error)")
            return false
        }
        await log.info("\(name) was already received; not run again")
        return true
    }

    /// The durable receive before the 202 (the request row is in the store first), then the queue.
    /// An id the store already has is 202 again with the same id, and never run twice.
    private func receiveAndQueue(_ command: BrainCommand, _ unit: AccountUnit) async -> Response {
        let name = "\(command.kind.rawValue) \(wire(command.requestId))"
        guard await unit.commands.reserve() else {
            await unit.runtime.releasePlugCheck(command.requestId)
            await log.warning("Refused \(name): too many commands waiting")
            return await refusal(.tooManyRequests, "Too many commands waiting; try again shortly")
        }
        let fresh: Bool
        do {
            fresh = try await unit.runtime.acceptCommand(command)
        } catch {
            await unit.commands.release()
            await unit.runtime.releasePlugCheck(command.requestId)
            await log.error("Could not record \(name): \(error)")
            return await refusal(.internalServerError, "The request could not be recorded")
        }
        if fresh {
            await unit.commands.enqueue(command)
            await log.info("Accepted \(name) from \(command.source.rawValue)")
        } else if let earlier = try? await unit.runtime.store.requestCommand(command.requestId),
                  earlier != command.kind.rawValue {
            // The id is another command's: this one is refused, and nothing runs.
            await unit.commands.release()
            await unit.runtime.releasePlugCheck(command.requestId)
            await log.warning("Refused \(name): its id is already \(earlier)'s")
            return await refusal(.conflict, BrainAPIPolicy.requestIdReused)
        } else {
            await unit.commands.release()
            await unit.runtime.releasePlugCheck(command.requestId)
            await log.info("\(name) was already received; not run again")
        }
        return await json(.accepted, AcceptedJSON(requestId: command.requestId))
    }

    /// `watchOnlyOn` / `watchOnlyOff`: applied at once (not behind queued actions), so the
    /// request row is finished by the 202. Off is received durably first (it fails closed: a
    /// request that cannot be recorded changes nothing); on goes the other way (`watchOnlyOn`).
    private func watchOnly(_ command: BrainCommand, _ unit: AccountUnit) async -> Response {
        let name = "\(command.kind.rawValue) \(wire(command.requestId))"
        if command.kind == .watchOnlyOn { return await watchOnlyOn(command, name: name, unit) }
        switch await unit.runtime.watchOnlyRefusal(command.kind == .watchOnlyOn) {
        case .starting?:
            await log.info("Refused \(name): the brain is starting")
            return await refusal(.serviceUnavailable, BrainAPIPolicy.brainStarting)
        case .notSignedIn?:
            await log.info("Refused \(name): the brain is not signed in to ChargePoint")
            return await refusal(.conflict, BrainAPIPolicy.notSignedIn)
        case nil:
            break
        }
        let fresh: Bool
        do {
            fresh = try await unit.runtime.acceptCommand(command)
        } catch {
            await log.error("Could not record \(name): \(error)")
            return await refusal(.internalServerError, "The request could not be recorded")
        }
        if fresh {
            await unit.runtime.runWatchOnly(command)
        } else {
            await log.info("\(name) was already received; not run again")
        }
        return await json(.accepted, AcceptedJSON(requestId: command.requestId))
    }

    /// `watchOnlyOn` is in force first, then recorded: a store that cannot record it (disk full,
    /// I/O) still gets a 202, since watch-only is on; the failure is logged. A replayed id puts
    /// it on again (harmless) but is not logged twice.
    private func watchOnlyOn(_ command: BrainCommand, name: String, _ unit: AccountUnit) async -> Response {
        let outcome = await unit.runtime.watchOnlyOnFirst()
        do {
            if try await unit.runtime.acceptCommand(command) {
                await unit.runtime.finishWatchOnly(command, outcome)
            } else {
                await log.info("\(name) was already received; not logged again")
            }
        } catch {
            await log.error("Could not record \(name): \(error); watch-only is on all the same (\(outcome.note))")
        }
        return await json(.accepted, AcceptedJSON(requestId: command.requestId))
    }

    private func saveCredentials(_ request: Request, _ unit: AccountUnit) async -> Response {
        let credentials: CpCredentials
        switch await APIInput.credentials(from: request) {
        case .failure(let refused): return await refusal(refused.status, refused.message)
        case .success(let input): credentials = input
        }
        do {
            try await host.saveCredentials(credentials, on: unit)
            return Response(status: .noContent)
        } catch HostRefusal.duplicateEmail {
            return await refusal(.conflict, HostRefusal.duplicateEmailCode)
        } catch CredentialStoreError.invalid(let reason) {
            return await refusal(.badRequest, reason)
        } catch {
            await log.error("The credentials from the API could not be saved: \(error)")
            return await refusal(.internalServerError, "The credentials could not be saved")
        }
    }

    private func forgetCredentials(_ unit: AccountUnit) async -> Response {
        do {
            try await unit.runtime.forgetCredentials()
            return Response(status: .noContent)
        } catch {
            await log.error("The credentials could not be forgotten: \(error)")
            return await refusal(.internalServerError, "The credentials could not be removed")
        }
    }

    private func locations(_ request: Request, _ unit: AccountUnit) async -> Response {
        guard !unit.pause.isOn else { return await refusal(.locked, .paused) }
        let point: (lat: Double, lon: Double)
        switch APIInput.coordinates(request.uri.queryParameters) {
        case .failure(let refused): return await refusal(refused.status, refused.message)
        case .success(let value): point = value
        }
        switch await unit.runtime.discoverLocations(lat: point.lat, lon: point.lon) {
        case .found(let offers):
            return await json(.ok, LocationsJSON(locations: offers.map(OfferedLocationJSON.init)))
        case .unavailable:
            return await refusal(.badGateway, BrainAPIPolicy.chargePointUnavailable)
        case .busy:
            return await refusal(.tooManyRequests, "A search is already running; try again shortly")
        case .tooMany:
            return await refusal(.tooManyRequests, "Too many searches; try again in a minute")
        case .limited:
            return await refusal(.tooManyRequests, "ChargePoint is limiting reads; try again later")
        }
    }

    /// From the last map read only: this route never calls ChargePoint itself. It asks for the
    /// badges, so the loop reads station details for the site at its own pace (0.3.9).
    private func locationStations(_ unit: AccountUnit, scope: RouteScope) async -> Response {
        guard let view = await unit.runtime.locationStations(wantedBy: StationInfoClient(scope: scope)) else {
            return await refusal(.conflict, BrainAPIPolicy.noLocation)
        }
        return await json(.ok, LocationStationsJSON(view: view))
    }

    private func changeSettings(_ request: Request, _ unit: AccountUnit) async -> Response {
        let change: SettingsChange
        switch await APIInput.settingsChange(from: request) {
        case .failure(let refused):
            // Logged for the audit trail; the note is the brain's rule, never the body.
            await unit.runtime.recordRefusedSettings(note: refused.note ?? refused.message)
            return await refusal(refused.status, refused.message)
        case .success(let value): change = value
        }
        do {
            let settings = try await unit.runtime.changeSettings(change)
            return await json(.ok, SettingsJSON(settings: settings,
                                                fullSpeedEnabled: await unit.runtime.fullSpeedEnabled))
        } catch is BrainStarting {
            return await refusal(.serviceUnavailable, BrainAPIPolicy.brainStarting)
        } catch SettingsChangeError.unknownLocation {
            return await refusal(.conflict, "unknown-location")
        } catch SettingsChangeError.runActive {
            return await refusal(.conflict, "run-active")
        } catch SettingsChangeError.unknownCharger {
            return await refusal(.conflict, "unknown-charger")
        } catch {
            await log.error("The settings from the API could not be saved: \(error)")
            return await refusal(.internalServerError, AccountRuntime.settingsNotSavedNote)
        }
    }

    // MARK: - Pushes

    private func registerPush(_ request: Request, _ unit: AccountUnit, scope: RouteScope) async -> Response {
        let device: PushDevice
        let merge: PushRegistrationMerge
        switch await APIInput.pushRegistration(from: request, at: unit.runtime.clock.now()) {
        case .failure(let refused): return await refusal(refused.status, refused.message)
        case .success(let value): (device, merge) = value
        }
        // A phone registers only itself: its deviceId must be its own install id.
        if scope == .phone, UUID(uuidString: device.deviceId) != PhoneHeaders.install(request) {
            await log.info("Refused a push registration from a phone: its deviceId is not its install id")
            return await refusal(.badRequest, APIInput.phoneDeviceRule)
        }
        do {
            try await host.registerPush(device, merge: merge, on: unit, named: scope != .legacy)
            return Response(status: .noContent)
        } catch let refused as HostRefusal {
            return await refusal(refused)
        } catch {
            await log.error("The push tokens of \(device.label) could not be saved: \(error)")
            return await refusal(.internalServerError, "The push tokens could not be saved")
        }
    }

    private func savePushKey(_ request: Request) async -> Response {
        let key: ApnsKey
        switch await APIInput.pushKey(from: request) {
        case .failure(let refused): return await refusal(refused.status, refused.message)
        case .success(let value): key = value
        }
        do {
            try await host.saveKey(key)
            return await json(.ok, PushKeyJSON(configured: true, keyId: key.keyId, teamId: key.teamId))
        } catch {
            await log.error("The APNs key could not be saved: \(error)")
            return await refusal(.internalServerError, "The APNs key could not be saved")
        }
    }

    private func forgetPushKey() async -> Response {
        do {
            try await host.forgetKey()
            return Response(status: .noContent)
        } catch {
            await log.error("The APNs key could not be removed: \(error)")
            return await refusal(.internalServerError, "The APNs key could not be removed")
        }
    }

    // MARK: - Replies

    /// A request id as it appears on the wire: lowercase (input of any case is accepted).
    private func wire(_ id: UUID) -> String { id.uuidString.lowercased() }

    func json(_ status: HTTPResponse.Status, _ value: some Encodable) async -> Response {
        var headers = HTTPFields()
        headers[.contentType] = "application/json; charset=utf-8"
        headers[.cacheControl] = "no-store"
        do {
            let data = try BrainJSON.encoder(timeZone: timeZone).encode(value)
            return Response(status: status, headers: headers, body: .init(byteBuffer: ByteBuffer(bytes: data)))
        } catch {
            // Every value here is plain data; an encoding failure is a bug, answered as a 500.
            await log.error("A reply could not be encoded: \(error)")
            return Response(status: .internalServerError)
        }
    }

    func refusal(_ status: HTTPResponse.Status, _ message: String) async -> Response {
        await json(status, ErrorJSON(error: message))
    }
}
