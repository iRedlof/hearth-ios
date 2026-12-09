import Foundation

/// The secrets the brain knows, for the event store's redactor. Registering a new session id or
/// password never drops the email, the old password or another live secret.
///
/// Three groups:
/// - **Credentials** (password, email, shared secret, push tokens): kept for the brain's
///   lifetime, never evicted.
/// - **Pinned**: the live session's values (its `sessionId`, `ssoSessionId` and current cookie
///   values), replaced as a whole by `pin(_:)` and never evicted while pinned. Values a new pin
///   leaves out move to the recent window, so they are not dropped at once.
/// - **Recent**: rolled cookie values and earlier sessions, the most recent
///   `recentSessionLimit` of them. Older ones are dead tokens, and the redactor's key-based rules
///   (`coulomb_sess=`, `"sessionId":`, ...) still mask them by name.
public actor SecretRegistry {
    /// About five hours of cookie rolls at one read every five minutes, or days of sign-ins.
    public static let recentSessionLimit = 64

    private var credentials: [String] = []
    private var pinned: [String] = []
    private var sessions: [String] = []

    public init() {}

    public func add(credentials new: [String]) {
        credentials = Self.appendingUnique(credentials, new)
    }

    /// Forgets credentials that are no longer anyone's (a push token APNs dropped or a phone
    /// replaced), so the list does not grow without end.
    public func remove(credentials gone: [String]) {
        credentials.removeAll { gone.contains($0) }
    }

    /// A rotating value (a rolled cookie, an older session) for the recent window.
    public func add(session: String) {
        guard !session.isEmpty else { return }
        let refreshed = sessions.filter { $0 != session } + [session]
        sessions = Array(refreshed.suffix(Self.recentSessionLimit))
    }

    /// Makes `values` the live session's pinned set. The previous pin's other values join the
    /// recent window.
    public func pin(_ values: [String]) {
        let next = Self.appendingUnique([], values)
        pinned.filter { !next.contains($0) }.forEach { add(session: $0) }
        pinned = next
    }

    public func all() -> [String] {
        Self.appendingUnique(Self.appendingUnique(credentials, pinned), sessions)
    }

    private static func appendingUnique(_ base: [String], _ new: [String]) -> [String] {
        new.reduce(base) { kept, secret in
            secret.isEmpty || kept.contains(secret) ? kept : kept + [secret]
        }
    }
}
