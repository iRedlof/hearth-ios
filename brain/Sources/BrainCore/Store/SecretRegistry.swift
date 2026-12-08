import Foundation

/// The secrets the brain knows, for the event store's redactor. It only ever adds: registering
/// a new session id or password never drops the email, the old password or another secret.
///
/// Credentials (password, email, shared secret, push tokens) are kept for the brain's lifetime.
/// Session ids and cookie values rotate on every sign-in, so only the most recent
/// `recentSessionLimit` are kept for literal matching; older ones are dead tokens, and the
/// redactor's key-based rules (`coulomb_sess=`, `"sessionId":`, ...) still mask them by name.
public actor SecretRegistry {
    /// About five days of sign-ins at the usual two-hour session.
    public static let recentSessionLimit = 64

    private var credentials: [String] = []
    private var sessions: [String] = []

    public init() {}

    public func add(credentials new: [String]) {
        credentials = Self.appendingUnique(credentials, new)
    }

    public func add(session: String) {
        let refreshed = sessions.filter { $0 != session } + [session]
        sessions = Array(refreshed.suffix(Self.recentSessionLimit))
    }

    public func all() -> [String] {
        Self.appendingUnique(credentials, sessions)
    }

    private static func appendingUnique(_ base: [String], _ new: [String]) -> [String] {
        new.reduce(base) { kept, secret in
            secret.isEmpty || kept.contains(secret) ? kept : kept + [secret]
        }
    }
}
