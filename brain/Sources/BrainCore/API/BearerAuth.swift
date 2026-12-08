import Foundation
import Hummingbird

/// The shared-secret check on every route but `/v1/health` (carry-forward item 10).
///
/// - The header must be exactly one `Authorization: Bearer <secret>` (the scheme is
///   case-insensitive, RFC 9110 §11.1; the token is not).
/// - The token is compared in constant time: the work depends only on the secret's length,
///   never on where the first differing byte is.
/// - A wrong or missing bearer gets a bare 401 (a `WWW-Authenticate` challenge, no body).
/// - The header is never logged.
public struct BearerAuth: Sendable {
    private static let scheme = "bearer "

    private let secret: [UInt8]

    public init(secret: String) {
        self.secret = Array(secret.utf8)
    }

    /// Whether `header` (the `Authorization` value) carries the secret.
    public func accepts(_ header: String?) -> Bool {
        guard !secret.isEmpty, let header else { return false }
        let bytes = Array(header.utf8)
        let prefix = Array(Self.scheme.utf8)
        guard bytes.count >= prefix.count,
              String(decoding: bytes[..<prefix.count], as: UTF8.self).lowercased() == Self.scheme else { return false }
        return Self.constantTimeEqual(Array(bytes[prefix.count...]), secret)
    }

    /// Equal bytes, in time that depends only on `expected.count`.
    static func constantTimeEqual(_ given: [UInt8], _ expected: [UInt8]) -> Bool {
        var difference: UInt8 = given.count == expected.count ? 0 : 1
        for index in expected.indices {
            let byte = index < given.count ? given[index] : 0
            difference |= byte ^ expected[index]
        }
        return difference == 0
    }
}

/// Puts the bearer in front of the whole router: every request, whatever its method or path
/// (HEAD, a trailing slash, a path no route matches), needs the bearer, except exactly
/// `openPath` (`/v1/health`, any query). Unmatched paths are 401 without it, so nothing about
/// the routes is learned without the secret.
public struct BearerResponder<Wrapped: HTTPResponder>: HTTPResponder {
    public typealias Context = Wrapped.Context

    let wrapped: Wrapped
    let auth: BearerAuth
    let openPath: String

    public func respond(to request: Request, context: Context) async throws -> Response {
        if request.method == .get, request.uri.path == openPath {
            return try await wrapped.respond(to: request, context: context)
        }
        let values = request.headers[values: .authorization]
        guard values.count == 1, auth.accepts(values.first) else {
            var headers = HTTPFields()
            headers[.wwwAuthenticate] = "Bearer"
            return Response(status: .unauthorized, headers: headers)
        }
        return try await wrapped.respond(to: request, context: context)
    }
}
