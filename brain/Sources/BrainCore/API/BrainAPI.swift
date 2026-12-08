import Foundation
import HearthCore
import Hummingbird

/// Limits of the internal API.
public enum BrainAPIPolicy {
    /// The largest request body accepted (credentials and commands); larger is 413.
    public static let maxBodyBytes = 4096
    /// `GET /v1/requests?limit=`: the accepted range and the default.
    public static let requestsLimit = 1...500
    public static let defaultRequestsLimit = ReadPolicy.snapshotRequests
    /// `GET /v1/requests?filter=` values (the dashboard's log filters).
    public static let requestFilters: Set<String> = ["all", "failed", "dropped"]
    /// The only command phase 1 runs; every other known command is refused as watch-only.
    public static let signInCommand = "signIn"
    /// Where a command may come from (an "auto" request is the brain's own, never the API's).
    public static let commandSources: Set<BrainRequestSource> = [.iphone, .dashboard]
}

/// The brain's internal JSON API (spec §5.4), reached only by the `hearth_brain` integration over
/// the add-on network. Every route except `GET /v1/health` requires the shared bearer.
///
/// - `GET /v1/snapshot`: the dashboard's `BrainSnapshot` (`SnapshotJSON`).
/// - `GET /v1/requests?filter=all|failed|dropped&limit=1..500`: `{"requests": [BrainRequest]}`.
/// - `POST /v1/command`: only `signIn` is run (202 `{"requestId"}`); any other known command is
///   409 `{"error":"watch-only"}`; anything else is 400.
/// - `POST /v1/credentials` saves the ChargePoint email and password (204), which signs in;
///   `DELETE /v1/credentials` forgets them (204). Neither ever echoes or logs a value.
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

    public func router() -> Router<BasicRequestContext> {
        let router = Router()
        router.get("/v1/health") { _, _ in
            await self.json(.ok, HealthJSON(ok: true, version: BrainVersion.current))
        }
        let guarded = router.group("/v1").add(middleware: BearerMiddleware(auth: auth))
        guarded.get("snapshot") { _, _ in await self.snapshot() }
        guarded.get("requests") { request, _ in await self.requests(request) }
        guarded.post("command") { request, _ in await self.command(request) }
        guarded.post("credentials") { request, _ in await self.saveCredentials(request) }
        guarded.delete("credentials") { _, _ in await self.forgetCredentials() }
        return router
    }

    // MARK: - Routes

    private func snapshot() async -> Response {
        await json(.ok, SnapshotJSON(dto: await runtime.snapshot()))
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
        do {
            let rows = try await store.requests(filter: filter, limit: limit)
            return await json(.ok, RequestsJSON(requests: rows.map(RequestJSON.init)))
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
        guard parsed.command == BrainAPIPolicy.signInCommand else {
            await log.info("Refused \(parsed.command) from the API: the brain is watch-only")
            return await refusal(.conflict, "watch-only")
        }
        guard let source = parsed.source, let requestId = parsed.requestId else {
            return await refusal(.badRequest, parsed.problem ?? "Invalid command")
        }
        switch await commands.submit(BrainCommand(requestId: requestId, source: source)) {
        case .accepted:
            await log.info("Accepted signIn \(requestId.uuidString) from \(source.rawValue)")
        case .duplicate:
            await log.info("signIn \(requestId.uuidString) was already accepted; not run again")
        case .full:
            await log.warning("Refused signIn \(requestId.uuidString): too many commands waiting")
            return await refusal(.tooManyRequests, "Too many commands waiting; try again shortly")
        }
        return await json(.accepted, AcceptedJSON(requestId: requestId))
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

    // MARK: - Replies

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
