import Foundation
import HearthCore
import Hummingbird

// The 0.3 routes' shared pieces: how a route finds its account, the error replies of §6, and the
// decoder for the request bodies (`AccountRequests.swift`).

/// Which account a per-account route acts on.
enum RouteScope: Sendable, Equatable {
    /// `/v1/{snapshot, …}`: the account bound first.
    /// TODO(brain 0.3.1, plan Task 9 step 7: legacy routes): remove with those routes. They follow
    /// the first-bound account, so an unlink or removal moves them (final review minor 5).
    case legacy
    /// `/v1/accounts/{id}/…` (admin).
    case account
    /// `/v1/phone/…`: the account `X-Hearth-Install` is bound to.
    case phone
}

/// The headers the integration sets on a phone route (spec §6).
enum PhoneHeaders {
    /// The app's install id (a UUID): it selects the account, so it is a secret.
    static let install = "x-hearth-install"
    /// The HA user who called (kept on the binding, never echoed or logged).
    static let user = "x-hearth-user"
    static let installRule = "X-Hearth-Install must be the app's install id (a UUID)"
    /// The longest `X-Hearth-User` kept.
    static let maxUserLength = 128

    static func install(_ request: Request) -> UUID? {
        value(request, install).flatMap { UUID(uuidString: $0.trimmingCharacters(in: .whitespaces)) }
    }

    static func user(_ request: Request) -> String? {
        guard let value = value(request, user)?.trimmingCharacters(in: .whitespaces), !value.isEmpty,
              value.count <= maxUserLength else { return nil }
        return value
    }

    /// The header's value when it is given exactly once (two are refused as none).
    private static func value(_ request: Request, _ name: String) -> String? {
        let values = request.headers.filter { $0.name.canonicalName == name }.map(\.value)
        return values.count == 1 ? values[0] : nil
    }
}

extension BrainCommandKind {
    /// What a paused account refuses (423 `paused`): every command that calls ChargePoint, and
    /// `autoOn`, which would act. The watch-only switch and `autoOff` stay.
    static let refusedWhilePaused: Set<BrainCommandKind> = Set(acting + [.signIn, .checkPlugs, .autoOn])
}

extension HTTPResponse.Status {
    /// 423: the account is paused.
    static let locked = HTTPResponse.Status(code: 423, reasonPhrase: "Locked")
}

extension HostRefusal {
    /// `{"error":"duplicate-email"}`: another account of this instance has these credentials'
    /// email (spec §3); its own reply, beside Task 0's codes.
    static let duplicateEmailCode = "duplicate-email"

    /// The reply of §6 for this refusal.
    var reply: (status: HTTPResponse.Status, code: BrainErrorCode?, message: String) {
        switch self {
        case .unknownAccount: (.notFound, .unknownAccount, BrainErrorCode.unknownAccount.rawValue)
        case .notBound: (.conflict, .notBound, BrainErrorCode.notBound.rawValue)
        case .accountBound, .installBound: (.conflict, .accountBound, BrainErrorCode.accountBound.rawValue)
        case .accountsFull: (.conflict, .accountsFull, BrainErrorCode.accountsFull.rawValue)
        case .badNickname: (.badRequest, nil, AccountCreateRequest.nicknameRule)
        case .duplicateEmail: (.conflict, nil, HostRefusal.duplicateEmailCode)
        }
    }
}

/// Decodes the 0.3 request bodies (`WireBody`, Task 0's one validator).
enum AccountBodies {
    /// `request`'s body as `T`: a broken rule is 400 with that rule's message
    /// (`WireBodyRefusal`); any other failure is `rule`, never the decoder's text, which could
    /// quote the body.
    static func decode<T: WireBody>(_ type: T.Type, from request: Request, rule: String) async
        -> Result<T, InputRefusal> {
        switch await APIInput.body(request) {
        case .failure(let refused): return .failure(refused)
        case .success(let data):
            do {
                return .success(try T.decoded(from: data))
            } catch let refused as WireBodyRefusal {
                return .failure(.bad(refused.message, note: refused.note))
            } catch {
                return .failure(.bad(rule))
            }
        }
    }
}
