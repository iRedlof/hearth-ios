import Foundation
import HearthCore
import Hummingbird

// The phone's own link (spec §6, ruling M1), resolved from `X-Hearth-Install`:
// - `GET /v1/phone/link`: `PhoneLink` (this install's account, or the unbound accounts and
//   whether one can be created);
// - `POST /v1/phone/link {accountId | create:{nickname}, deviceModel, appVersion}`: binds this
//   install, 200 `PhoneLink`. An account already bound (or an install already bound elsewhere) is
//   409 `account-bound`: an admin unlinks first. `create` past the role's limit is 409
//   `accounts-full`;
// - `DELETE /v1/phone/link`: 204, or 409 `not-bound`.
// The install id and the `X-Hearth-User` are never echoed or logged.
extension BrainAPI {
    func mountPhoneLinkRoutes(_ router: Router<BasicRequestContext>) {
        router.get("/v1/phone/link") { request, _ in
            await self.withInstall(request) { await self.phoneLink($0) }
        }
        router.post("/v1/phone/link") { request, _ in
            await self.withInstall(request) { await self.linkPhone(request, $0) }
        }
        router.delete("/v1/phone/link") { request, _ in
            await self.withInstall(request) { await self.unlinkPhone($0) }
        }
    }

    private func withInstall(_ request: Request, _ body: @Sendable (UUID) async -> Response) async -> Response {
        guard let install = PhoneHeaders.install(request) else {
            return await refusal(.badRequest, PhoneHeaders.installRule)
        }
        return await body(install)
    }

    private func phoneLink(_ install: UUID) async -> Response {
        do {
            return await json(.ok, try await host.link(for: install))
        } catch {
            return await failed(error, doing: "read the phone's link")
        }
    }

    private func linkPhone(_ request: Request, _ install: UUID) async -> Response {
        let body: PhoneLinkRequest
        switch await AccountBodies.decode(PhoneLinkRequest.self, from: request,
                                          rule: "name accountId or create, with deviceModel and appVersion") {
        case .failure(let refused): return await refusal(refused.status, refused.message)
        case .success(let value): body = value
        }
        do {
            return await json(.ok, try await host.link(install, body, haUserId: PhoneHeaders.user(request)))
        } catch {
            return await failed(error, doing: "link the phone")
        }
    }

    private func unlinkPhone(_ install: UUID) async -> Response {
        do {
            try await host.unlink(install)
            return Response(status: .noContent)
        } catch {
            return await failed(error, doing: "unlink the phone")
        }
    }
}
