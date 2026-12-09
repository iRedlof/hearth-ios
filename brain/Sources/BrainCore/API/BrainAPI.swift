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
/// - `POST /v1/command` `{"command", "source", "requestId", "minutes"?, "target"?}` takes a
///   postable command (`StoreVocabulary.postable`; any other word is 400). Each one run answers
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
///     when it is missing): when ChargePoint shows something else, nothing is sent. `stop` names
///     its own `{sessionId}`.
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
/// - `PUT /v1/settings` with any of `{location, acceptMode, alerts}` answers 200 with the
///   settings now in force. `location` is null (none) or `{"id"}` of a site offered by a search
///   in the last hour (else 409 `{"error":"unknown-location"}`); during a run the location may
///   not change or be cleared (409 `{"error":"run-active"}`). A body naming `watchOnly` is 400:
///   that is changed only by its logged commands. Before boot, 503 `{"error":"brain starting"}`.
///   Each change, and each refused body, is a `saveSettings` request row.
/// - `POST /v1/push/register` `{deviceId, environment, scope, alertToken?, pushToStartToken?,
///   activityTokens?}`: the phone's whole push state (Phase 3b), 204. Ids and tokens are taken in
///   any case and kept in lowercase; no tokens at all forgets the phone. A bad field is 400 naming
///   the rule only.
/// - `PUT /v1/push/key` `{keyId, teamId, key}` keeps the owner's APNs key and answers 200
///   `{"configured":true,"keyId","teamId"}`, never the key; `DELETE /v1/push/key` forgets it (204).
/// - `GET /v1/health`: `{"ok":true,"version":...}`.
///
/// Reads go through the `EventStore` actor and the runtime; the API opens no database
/// connection of its own (carry-forward item 9).
public struct BrainAPI: Sendable {
    let runtime: BrainRuntime
    let store: EventStore
    let auth: BearerAuth
    let commands: CommandQueue
    let log: BrainLog
    let timeZone: TimeZone

    /// `log` must use the runtime's `SecretRegistry` (carry-forward item 2).
    public init(runtime: BrainRuntime, store: EventStore, secret: String, commands: CommandQueue, log: BrainLog,
                timeZone: TimeZone) {
        self.runtime = runtime
        self.store = store
        auth = BearerAuth(secret: secret)
        self.commands = commands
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
        router.get("/v1/snapshot") { request, _ in await self.snapshot(request) }
        router.get("/v1/requests") { request, _ in await self.requests(request) }
        router.post("/v1/command") { request, _ in await self.command(request) }
        router.post("/v1/credentials") { request, _ in await self.saveCredentials(request) }
        router.delete("/v1/credentials") { _, _ in await self.forgetCredentials() }
        router.get("/v1/locations") { request, _ in await self.locations(request) }
        router.put("/v1/settings") { request, _ in await self.changeSettings(request) }
        router.post("/v1/push/register") { request, _ in await self.registerPush(request) }
        router.put("/v1/push/key") { request, _ in await self.savePushKey(request) }
        router.delete("/v1/push/key") { _, _ in await self.forgetPushKey() }
        return router
    }

    // MARK: - Routes

    private func snapshot(_ request: Request) async -> Response {
        var client: SnapshotClient?
        if let text = request.uri.queryParameters["client"] {
            guard let named = SnapshotClient(rawValue: String(text)) else {
                return await refusal(.badRequest, "client must be iphone or dashboard")
            }
            client = named
        }
        return await json(.ok, SnapshotJSON(dto: await runtime.snapshot(client: client)))
    }

    private func requests(_ request: Request) async -> Response {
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
            let rows = try await store.requests(filter: filter, limit: limit, before: before)
            return await json(.ok, RequestsJSON(requests: rows.map(RequestJSON.init)))
        } catch EventStoreError.unknownRequest {
            return await refusal(.badRequest, "before names no request in the log")
        } catch {
            await log.error("The request log could not be read: \(error)")
            return await refusal(.internalServerError, "The request log could not be read")
        }
    }

    private func command(_ request: Request) async -> Response {
        let parsed: CommandInput
        switch await APIInput.command(from: request) {
        case .failure(let refused): return await refusal(refused.status, refused.message)
        case .success(let input): parsed = input
        }
        let kind = parsed.kind
        // A retry of an id already received (its 202 was lost) is 202 again before any gate that
        // may have closed since: a full queue, watch-only turned on, the brain restarting.
        if let command = parsed.command, await alreadyReceived(command) {
            return await json(.accepted, AcceptedJSON(requestId: command.requestId))
        }
        if kind.action != nil, await !runtime.actsAllowed {
            await log.info("Refused \(kind.rawValue) from the API: the brain is watch-only")
            return await refusal(.conflict, BrainAPIPolicy.watchOnly)
        }
        guard let command = parsed.command else {
            return await refusal(.badRequest, parsed.problem ?? "Invalid command")
        }
        if BrainCommandKind.watchOnly.contains(kind) { return await watchOnly(command) }
        if BrainCommandKind.auto.contains(kind), await !runtime.keptFilesLoaded {
            await log.info("Refused \(kind.rawValue) \(wire(command.requestId)): the brain is starting")
            return await refusal(.serviceUnavailable, BrainAPIPolicy.brainStarting)
        }
        if kind == .autoOn, await runtime.runRecord == nil, await runtime.settings.location == nil {
            await log.info("Refused autoOn \(wire(command.requestId)): no location is saved")
            return await refusal(.conflict, BrainAPIPolicy.noLocation)
        }
        if kind == .join, await runtime.settings.location == nil {
            await log.info("Refused join \(wire(command.requestId)): no location is saved")
            return await refusal(.conflict, BrainAPIPolicy.noLocation)
        }
        // A plug check asked for while one waits or runs joins it: one read answers both.
        if kind == .checkPlugs, let waiting = await runtime.joinPlugCheck(command.requestId) {
            await log.info("checkPlugs \(wire(command.requestId)) joins \(wire(waiting))")
            return await json(.accepted, AcceptedJSON(requestId: waiting))
        }
        return await receiveAndQueue(command)
    }

    /// Whether the store already has this command's id. A failed look is not a duplicate: the
    /// receive below decides (it refuses a duplicate itself).
    private func alreadyReceived(_ command: BrainCommand) async -> Bool {
        let name = "\(command.kind.rawValue) \(wire(command.requestId))"
        do {
            guard try await store.hasRequest(command.requestId) else { return false }
        } catch {
            await log.error("Could not look up \(name): \(error)")
            return false
        }
        await log.info("\(name) was already received; not run again")
        return true
    }

    /// The durable receive before the 202 (the request row is in the store first), then the queue.
    /// An id the store already has is 202 again with the same id, and never run twice.
    private func receiveAndQueue(_ command: BrainCommand) async -> Response {
        let name = "\(command.kind.rawValue) \(wire(command.requestId))"
        guard await commands.reserve() else {
            await runtime.releasePlugCheck(command.requestId)
            await log.warning("Refused \(name): too many commands waiting")
            return await refusal(.tooManyRequests, "Too many commands waiting; try again shortly")
        }
        let fresh: Bool
        do {
            fresh = try await runtime.acceptCommand(command)
        } catch {
            await commands.release()
            await runtime.releasePlugCheck(command.requestId)
            await log.error("Could not record \(name): \(error)")
            return await refusal(.internalServerError, "The request could not be recorded")
        }
        if fresh {
            await commands.enqueue(command)
            await log.info("Accepted \(name) from \(command.source.rawValue)")
        } else {
            await commands.release()
            await runtime.releasePlugCheck(command.requestId)
            await log.info("\(name) was already received; not run again")
        }
        return await json(.accepted, AcceptedJSON(requestId: command.requestId))
    }

    /// `watchOnlyOn` / `watchOnlyOff`: applied at once (not behind queued actions), so the
    /// request row is finished by the 202. Off is received durably first (it fails closed: a
    /// request that cannot be recorded changes nothing); on goes the other way (`watchOnlyOn`).
    private func watchOnly(_ command: BrainCommand) async -> Response {
        let name = "\(command.kind.rawValue) \(wire(command.requestId))"
        if command.kind == .watchOnlyOn { return await watchOnlyOn(command, name: name) }
        switch await runtime.watchOnlyRefusal(command.kind == .watchOnlyOn) {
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
            fresh = try await runtime.acceptCommand(command)
        } catch {
            await log.error("Could not record \(name): \(error)")
            return await refusal(.internalServerError, "The request could not be recorded")
        }
        if fresh {
            await runtime.runWatchOnly(command)
        } else {
            await log.info("\(name) was already received; not run again")
        }
        return await json(.accepted, AcceptedJSON(requestId: command.requestId))
    }

    /// `watchOnlyOn` is in force first, then recorded: a store that cannot record it (disk full,
    /// I/O) still gets a 202, since watch-only is on; the failure is logged. A replayed id puts
    /// it on again (harmless) but is not logged twice.
    private func watchOnlyOn(_ command: BrainCommand, name: String) async -> Response {
        let outcome = await runtime.watchOnlyOnFirst()
        do {
            if try await runtime.acceptCommand(command) {
                await runtime.finishWatchOnly(command, outcome)
            } else {
                await log.info("\(name) was already received; not logged again")
            }
        } catch {
            await log.error("Could not record \(name): \(error); watch-only is on all the same (\(outcome.note))")
        }
        return await json(.accepted, AcceptedJSON(requestId: command.requestId))
    }

    private func saveCredentials(_ request: Request) async -> Response {
        let credentials: CpCredentials
        switch await APIInput.credentials(from: request) {
        case .failure(let refused): return await refusal(refused.status, refused.message)
        case .success(let input): credentials = input
        }
        do {
            try await runtime.saveCredentials(credentials)
            return Response(status: .noContent)
        } catch CredentialStoreError.invalid(let reason) {
            return await refusal(.badRequest, reason)
        } catch {
            await log.error("The credentials from the API could not be saved: \(error)")
            return await refusal(.internalServerError, "The credentials could not be saved")
        }
    }

    private func forgetCredentials() async -> Response {
        do {
            try await runtime.forgetCredentials()
            return Response(status: .noContent)
        } catch {
            await log.error("The credentials could not be forgotten: \(error)")
            return await refusal(.internalServerError, "The credentials could not be removed")
        }
    }

    private func locations(_ request: Request) async -> Response {
        let point: (lat: Double, lon: Double)
        switch APIInput.coordinates(request.uri.queryParameters) {
        case .failure(let refused): return await refusal(refused.status, refused.message)
        case .success(let value): point = value
        }
        switch await runtime.discoverLocations(lat: point.lat, lon: point.lon) {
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

    private func changeSettings(_ request: Request) async -> Response {
        let change: SettingsChange
        switch await APIInput.settingsChange(from: request) {
        case .failure(let refused):
            // Logged for the audit trail; the note is the brain's rule, never the body.
            await runtime.recordRefusedSettings(note: refused.note ?? refused.message)
            return await refusal(refused.status, refused.message)
        case .success(let value): change = value
        }
        do {
            let settings = try await runtime.changeSettings(change)
            return await json(.ok, SettingsJSON(settings: settings))
        } catch is BrainStarting {
            return await refusal(.serviceUnavailable, BrainAPIPolicy.brainStarting)
        } catch SettingsChangeError.unknownLocation {
            return await refusal(.conflict, "unknown-location")
        } catch SettingsChangeError.runActive {
            return await refusal(.conflict, "run-active")
        } catch {
            await log.error("The settings from the API could not be saved: \(error)")
            return await refusal(.internalServerError, BrainRuntime.settingsNotSavedNote)
        }
    }

    // MARK: - Pushes

    private func registerPush(_ request: Request) async -> Response {
        let device: PushDevice
        switch await APIInput.pushRegistration(from: request, at: runtime.clock.now()) {
        case .failure(let refused): return await refusal(refused.status, refused.message)
        case .success(let value): device = value
        }
        do {
            try await runtime.pushes.register(device)
            return Response(status: .noContent)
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
            try await runtime.pushes.saveKey(key)
            return await json(.ok, PushKeyJSON(configured: true, keyId: key.keyId, teamId: key.teamId))
        } catch {
            await log.error("The APNs key could not be saved: \(error)")
            return await refusal(.internalServerError, "The APNs key could not be saved")
        }
    }

    private func forgetPushKey() async -> Response {
        do {
            try await runtime.pushes.forgetKey()
            return Response(status: .noContent)
        } catch {
            await log.error("The APNs key could not be removed: \(error)")
            return await refusal(.internalServerError, "The APNs key could not be removed")
        }
    }

    // MARK: - Replies

    /// A request id as it appears on the wire: lowercase (input of any case is accepted).
    private func wire(_ id: UUID) -> String { id.uuidString.lowercased() }

    private func json(_ status: HTTPResponse.Status, _ value: some Encodable) async -> Response {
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

    private func refusal(_ status: HTTPResponse.Status, _ message: String) async -> Response {
        await json(status, ErrorJSON(error: message))
    }
}
