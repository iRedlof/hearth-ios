import Foundation
import HearthCore
import Hummingbird

// The admin routes (spec §6), called only by the integration with the shared bearer:
// - `GET /v1/brain`: `BrainInfo` (version, role, accounts, the gate and the IP hold);
// - `PUT /v1/ip-hold {until, source}`: the other instance's hold (ruling M3), 204;
// - `GET /v1/accounts`: `{accounts:[AccountSummary]}` (never an email, password, token, site,
//   push token or install id);
// - `POST /v1/accounts {nickname}` (1–40 characters): 201 `AccountSummary`, or 409 `accounts-full`;
// - `PATCH /v1/accounts/{id} {nickname?, paused?}`: 200 `AccountSummary`;
// - `DELETE /v1/accounts/{id}`: 204 once its runtime has stopped and its files are gone;
// - `DELETE /v1/accounts/{id}/phones/{phoneId}`: 204 (the opaque `phones[].id`; an id the account
//   has no phone for is 409 `not-bound`);
// - `DELETE /v1/accounts/{id}/bindings/{installId}`: 204 (the brief's form, by install id);
// - `GET /v1/accounts/{id}/events?limit=&before=`: the account's event timeline (`BrainAPI+Journal`).
// An id that is not an account's is 404 `{"error":"unknown-account"}`.
extension BrainAPI {
    func mountAdminRoutes(_ router: Router<BasicRequestContext>) {
        router.get("/v1/brain") { _, _ in await self.json(.ok, await self.host.brainInfo()) }
        router.put("/v1/ip-hold") { request, _ in await self.relayHold(request) }
        router.get("/v1/accounts") { _, _ in await self.listAccounts() }
        router.post("/v1/accounts") { request, _ in await self.createAccount(request) }
        router.patch("/v1/accounts/:id") { request, context in
            await self.withId(context) { await self.updateAccount(request, $0) }
        }
        router.delete("/v1/accounts/:id") { _, context in
            await self.withId(context) { await self.removeAccount($0) }
        }
        router.delete("/v1/accounts/:id/phones/:phoneId") { _, context in
            await self.withId(context) { id in
                guard let phoneId = context.parameters.get("phoneId") else { return await self.refusal(.notBound) }
                do {
                    try await self.host.unlinkPhone(id, phoneId: phoneId)
                    return Response(status: .noContent)
                } catch {
                    return await self.failed(error, doing: "unlink a phone")
                }
            }
        }
        // The daily self-check of every account (read-only).
        router.get("/v1/health/daily") { request, _ in await self.dailyHealth(request) }
        // The account's event journal (read-only): admin only, never a phone or legacy route.
        router.get("/v1/accounts/:id/events") { request, context in
            await self.onAccount(.account, request, context) { await self.journalEvents(request, $0) }
        }
        router.delete("/v1/accounts/:id/bindings/:installId") { _, context in
            await self.withId(context) { id in
                guard let install = context.parameters.get("installId").flatMap(UUID.init(uuidString:)) else {
                    return await self.refusal(.badRequest, "installId must be a UUID")
                }
                return await self.unbind(id, install)
            }
        }
    }

    // MARK: - One account's routes

    /// Runs `body` on the one account `scope` resolves for `request`, holding it (`AccountHost.lease`)
    /// until `body` returns. An unknown id is 404 `unknown-account`; a phone with no binding, or
    /// no account bound at all for a legacy route, is 409 `not-bound`; a phone route with a
    /// missing or bad `X-Hearth-Install` is 400.
    func onAccount(_ scope: RouteScope, _ request: Request, _ context: BasicRequestContext,
                   _ body: @Sendable (AccountUnit) async -> Response) async -> Response {
        let lookup: AccountLookup
        switch scope {
        case .legacy:
            lookup = .firstBound
        case .account:
            guard let id = context.parameters.get("id").flatMap(AccountId.init(rawValue:)) else {
                return await refusal(.unknownAccount)
            }
            lookup = .account(id)
        case .phone:
            guard let install = PhoneHeaders.install(request) else {
                return await refusal(.badRequest, PhoneHeaders.installRule)
            }
            lookup = .install(install)
        }
        switch await host.lease(lookup) {
        case .failure(let refused):
            return await refusal(refused)
        case .success(let unit):
            let response = await body(unit)
            await host.release(unit.id)
            return response
        }
    }

    private func withId(_ context: BasicRequestContext, _ body: @Sendable (AccountId) async -> Response) async
        -> Response {
        guard let id = context.parameters.get("id").flatMap(AccountId.init(rawValue:)) else {
            return await refusal(.unknownAccount)
        }
        return await body(id)
    }

    // MARK: - Admin

    private func relayHold(_ request: Request) async -> Response {
        switch await AccountBodies.decode(IpHoldRelayRequest.self, from: request, rule: "until and source are required") {
        case .failure(let refused):
            return await refusal(refused.status, refused.message)
        case .success(let relay):
            guard relay.isRelayable(to: host.role) else {
                return await refusal(.badRequest, "source must be the other instance")
            }
            await host.relayHold(relay.hold)
            return Response(status: .noContent)
        }
    }

    private func listAccounts() async -> Response {
        do {
            return await json(.ok, AccountList(accounts: try await host.summaries()))
        } catch {
            await log.error("The accounts could not be listed: \(error)")
            return await refusal(.internalServerError, "The accounts could not be read")
        }
    }

    private func createAccount(_ request: Request) async -> Response {
        let body: AccountCreateRequest
        switch await AccountBodies.decode(AccountCreateRequest.self, from: request, rule: "nickname is required") {
        case .failure(let refused): return await refusal(refused.status, refused.message)
        case .success(let value): body = value
        }
        do {
            return await json(.created, try await host.create(nickname: body.nickname))
        } catch {
            return await failed(error, doing: "create an account")
        }
    }

    private func updateAccount(_ request: Request, _ id: AccountId) async -> Response {
        let body: AccountPatchRequest
        switch await AccountBodies.decode(AccountPatchRequest.self, from: request,
                                          rule: "nickname must be a string and paused a boolean") {
        case .failure(let refused): return await refusal(refused.status, refused.message)
        case .success(let value): body = value
        }
        do {
            return await json(.ok, try await host.update(id, nickname: body.nickname, paused: body.paused))
        } catch {
            return await failed(error, doing: "update an account")
        }
    }

    private func removeAccount(_ id: AccountId) async -> Response {
        do {
            try await host.remove(id)
            return Response(status: .noContent)
        } catch {
            return await failed(error, doing: "remove an account")
        }
    }

    private func unbind(_ id: AccountId, _ install: UUID) async -> Response {
        do {
            try await host.unbind(id, install: install)
            return Response(status: .noContent)
        } catch {
            return await failed(error, doing: "unlink a phone")
        }
    }

    // MARK: - Replies

    /// A host refusal as §6 answers it; anything else is a logged 500.
    func failed(_ error: any Error, doing what: String) async -> Response {
        if let refused = error as? HostRefusal { return await refusal(refused) }
        await log.error("Could not \(what): \(error)")
        return await refusal(.internalServerError, "Could not \(what)")
    }

    func refusal(_ refused: HostRefusal) async -> Response {
        let reply = refused.reply
        guard let code = reply.code else { return await refusal(reply.status, reply.message) }
        return await refusal(reply.status, code)
    }

    func refusal(_ status: HTTPResponse.Status, _ code: BrainErrorCode) async -> Response {
        await json(status, BrainErrorReply(code))
    }
}
